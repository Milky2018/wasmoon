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
/// Only the standalone runner owns the Store for the entire invocation.
/// An embedder can mutate even a non-exported table via Store::get_table.
pub fn private_table_targets(module_ : @types.Module) -> Map[Int32, Int32] {
  guard standalone_table_candidate(module_) &&
    module_.tables is [{ type_: table, init: None, }] &&
    !table.is_table64 &&
    table.limits.max == Some(table.limits.min) &&
    !module_.exports.any(e => e.desc is Table(_)) &&
    module_.elems is [{ mode: Active(0, [I32Const(first)]), init, .. }] &&
    first >= 0 &&
    first.to_int64() + init.length().to_int64() <= table.limits.min else {
    return Map([])
  }
  for code in module_.codes {
    let pending = [code.body]
    while pending.pop() is Some(body) {
      for instruction in body {
        match instruction {
          TableSet(_)
          | TableGrow(_)
          | TableFill(_)
          | TableInit(_, _)
          | TableCopy(_, _) => return Map([])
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
  let targets : Map[Int32, Int32] = Map([])
  let num_imports = @types.count_func_imports(module_.imports)
  for i, expr in init {
    if expr is [RefFunc(index)] && index >= num_imports {
      targets[first + i] = index
    }
  }
  targets
}
