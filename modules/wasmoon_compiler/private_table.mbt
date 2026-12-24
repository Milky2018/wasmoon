///|
/// Cheap cache-key eligibility test for the standalone runner. With no
/// preloads these imports resolve exclusively to its Preview 1 implementation.
pub fn standalone_table_candidate(module_ : @types.Module) -> Bool {
  !module_.tables.is_empty() &&
  module_.imports.all(i => {
    i.desc is Func(_) && i.mod_name == "wasi_snapshot_preview1"
  })
}

///|
/// Return the standalone runner's known local targets for table zero.
pub fn private_table_targets(module_ : @types.Module) -> Map[Int32, Int32] {
  guard standalone_table_candidate(module_) else { return Map([]) }
  private_tables(module_).get(0).unwrap_or(Map([]))
}

///|
/// The host must keep locally defined tables private for the lifetime of
/// the code. Prove immutability independently for each table index.
fn private_tables(
  module_ : @types.Module,
  mutated_tables? : ReadOnlyArray[Bool],
) -> Map[Int32, Map[Int32, Int32]] {
  let targets : Map[Int32, Map[Int32, Int32]] = Map([])
  let imported = module_.imports.iter().count_if(i => i.desc is Table(_))
  let functions = @types.count_func_imports(module_.imports)
  let initialized : Set[Int32] = Set([])
  for elem in module_.elems {
    guard elem.mode is Active(t, offset) && t >= imported else { continue }
    // Multiple initializers can overlap, including at a dynamic offset.
    if initialized.contains(t) {
      targets.remove(t)
      continue
    }
    initialized.insert(t)
    guard module_.tables.get(t - imported)
      is Some({ type_: table, init: None, }) &&
      !table.is_table64 &&
      table.limits.max == Some(table.limits.min) &&
      offset is [I32Const(first)] &&
      first >= 0 &&
      first.to_int64() + elem.init.length().to_int64() <= table.limits.min else {
      continue
    }
    let slots : Map[Int32, Int32] = Map([])
    for i, expr in elem.init {
      if expr is [RefFunc(index)] && index >= functions {
        slots[first + i] = index
      }
    }
    if !slots.is_empty() {
      targets[t] = slots
    }
  }
  for export_ in module_.exports {
    if export_.desc is Table(t) {
      targets.remove(t)
    }
  }
  if targets.is_empty() {
    return targets
  }
  if mutated_tables is Some(mutated) {
    for t, is_mutated in mutated[:] {
      if is_mutated {
        targets.remove(t)
      }
    }
    return targets
  }
  for code in module_.codes {
    let pending = [code.body]
    while pending.pop() is Some(body) {
      for instruction in body[:] {
        match instruction {
          TableSet(t)
          | TableGrow(t)
          | TableFill(t)
          | TableInit(t, _)
          | TableCopy(t, _) => {
            targets.remove(t)
            if targets.is_empty() {
              return targets
            }
          }
          Block(_, nested) | Loop(_, nested) | TryTable(_, _, nested) =>
            pending.push(nested)
          If(_, a, b) => {
            pending.push(a)
            pending.push(b)
          }
          _ => ()
        }
      }
    }
  }
  targets
}
