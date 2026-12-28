///|
pub using @function_effects {
  type FunctionEffectCollector,
  type FunctionEffectSummary,
  noncollecting_instruction,
}

///|
const NO_INLINE_USER : Int32 = -1

///|
fn finish_noncollecting_fixed_point(
  callers : Array[Array[Int32]],
  dependencies : Array[Int32],
  admitted : ArrayView[Bool],
  read_only : Array[Bool],
  reads_memory : Array[Bool],
  ready : Array[Int32],
  can_track_last_users : Bool,
  imports : Int32,
  base : Int32,
  polling : Bool,
) -> (Map[Int32, @wasm_milkir.WasmFunctionEffects], Array[Int32]) {
  let result : Map[Int32, @wasm_milkir.WasmFunctionEffects] = Map([])
  while ready.pop() is Some(index) {
    if !polling || read_only[index] {
      result[base + imports + index] = if polling {
        ReadOnlyExceptPolls
      } else if !read_only[index] {
        NonCollectingReadWrite
      } else if reads_memory[index] {
        NonCollectingLinearReadOnly
      } else {
        NonCollectingReadOnly
      }
    }
    for caller in callers[index] {
      read_only[caller] = read_only[caller] && read_only[index]
      reads_memory[caller] = reads_memory[caller] || reads_memory[index]
      dependencies[caller] -= 1
      if admitted[caller] && dependencies[caller] == 0 {
        ready.push(caller)
      }
    }
  }
  // Callers were visited in module order. Propagate two hops so transitive
  // direct-wrapper targets stay in `scalar_callees` until their last indirect
  // caller has been compiled.
  let last_users = if can_track_last_users {
    let users = callers.map(indices => indices.last().unwrap_or(NO_INLINE_USER))
    for _ in 0..<2 {
      for callee_idx in 0..<callers.length() {
        let mut max_user = users[callee_idx]
        for caller_idx in callers[callee_idx] {
          max_user = max_user.max(caller_idx).max(users[caller_idx])
        }
        users[callee_idx] = max_user
      }
    }
    users
  } else {
    []
  }
  (result, last_users)
}

///|
fn noncollecting_local_functions_from_summary(
  summary : FunctionEffectSummary,
  imports : Int32,
  base : Int32,
  polling~ : Bool,
  linear_reads~ : Bool,
) -> (Map[Int32, @wasm_milkir.WasmFunctionEffects], Array[Int32]) {
  let count = summary.admitted.length()
  if count == 0 || count > 65536 {
    return (Map([]), [])
  }
  let callers : Array[Array[Int32]] = Array::makei(count, _ => [])
  let dependencies = Array::make(count, 0)
  let read_only = summary.read_only[:].to_owned()
  let reads_memory = Array::makei(count, i => {
    linear_reads && summary.reads_memory0[i]
  })
  let ready : Array[Int32] = []
  for index in 0..<count {
    let callees = summary.direct_local_callees[index]
    dependencies[index] = callees.length()
    for callee_index in callees[:] {
      callers[callee_index].push(index)
    }
    if summary.admitted[index] && dependencies[index] == 0 {
      ready.push(index)
    }
  }
  finish_noncollecting_fixed_point(
    callers,
    dependencies,
    summary.admitted[:],
    read_only,
    reads_memory,
    ready,
    summary.can_track_last_users,
    imports,
    base,
    polling,
  )
}

///|
/// A least fixed point admits only closed acyclic local call chains. Imports,
/// recursion, unknown operations and exhausted analysis bounds keep full roots.
/// Keep polling summaries separate from the noncollecting call protocol.
fn noncollecting_local_functions(
  module_ : @types.Module,
  imports : Int32,
  base : Int32,
  polling~ : Bool,
  linear_reads~ : Bool,
) -> (Map[Int32, @wasm_milkir.WasmFunctionEffects], Array[Int32]) {
  guard FunctionEffectCollector::new(
      num_imports=imports,
      local_count=module_.codes.length(),
    )
    is Some(collector) else {
    return (Map([]), [])
  }
  for index, code in module_.codes {
    collector.begin_body()
    let pending = [code.body]
    while pending.pop() is Some(body) {
      for instruction in body[:] {
        match instruction {
          Block(_, nested) | Loop(_, nested) => {
            if !collector.visit_control(index, is_try_table=false) {
              return (Map([]), [])
            }
            pending.push(nested)
          }
          If(_, yes, no) => {
            if !collector.visit_control(index, is_try_table=false) {
              return (Map([]), [])
            }
            pending.push(yes)
            pending.push(no)
          }
          TryTable(_, _, _) =>
            if !collector.visit_control(index, is_try_table=true) {
              return (Map([]), [])
            }
          _ =>
            if !collector.visit_instruction(index, instruction) {
              return (Map([]), [])
            }
        }
      }
    }
    collector.finish_body(index)
  }
  noncollecting_local_functions_from_summary(
    collector.finish(),
    imports,
    base,
    polling~,
    linear_reads~,
  )
}

///|
/// The function cache keys scalar signatures, memory layout and numeric globals.
/// Indexed block signatures, calls and references require other module state.
pub fn independent_scalar_body(
  code : @types.FunctionCode,
  ty : @types.FuncType,
  scalar_globals : Bool,
) -> Bool {
  fn numeric(t : @types.ValueType) -> Bool {
    t is (I32 | I64 | F32 | F64)
  }
  guard ty.params.all(numeric) &&
    ty.results.all(numeric) &&
    code.locals.all(numeric) else {
    return false
  }
  let pending = [code.body]
  while pending.pop() is Some(body) {
    for op in body {
      match op {
        Block(t, nested) | Loop(t, nested) | If(t, nested, _) => {
          guard t is Empty || (t is Value(v) && numeric(v)) else {
            return false
          }
          pending.push(nested)
          if op is If(_, _, other) {
            pending.push(other)
          }
        }
        GlobalGet(_) | GlobalSet(_) => if !scalar_globals { return false }
        I32Load(_, _, _)
        | I64Load(_, _, _)
        | F32Load(_, _, _)
        | F64Load(_, _, _)
        | I32Load8S(_, _, _)
        | I32Load8U(_, _, _)
        | I32Load16S(_, _, _)
        | I32Load16U(_, _, _)
        | I64Load8S(_, _, _)
        | I64Load8U(_, _, _)
        | I64Load16S(_, _, _)
        | I64Load16U(_, _, _)
        | I64Load32S(_, _, _)
        | I64Load32U(_, _, _)
        | I32Store(_, _, _)
        | I64Store(_, _, _)
        | F32Store(_, _, _)
        | F64Store(_, _, _)
        | I32Store8(_, _, _)
        | I32Store16(_, _, _)
        | I64Store8(_, _, _)
        | I64Store16(_, _, _)
        | I64Store32(_, _, _) => ()
        _ => if !@function_effects.scalar_instruction(op) { return false }
      }
    }
  }
  true
}
