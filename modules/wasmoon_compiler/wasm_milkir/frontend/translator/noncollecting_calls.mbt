///|
/// Unknown instructions remain collecting. Only operations whose existing
/// lowering cannot allocate guest objects, invoke host code or suspend qualify.
pub fn noncollecting_instruction(instruction : @types.Instruction) -> Bool {
  match instruction {
    SelectTyped(_)
    | GlobalGet(_)
    | GlobalSet(_)
    | RefNull(_)
    | RefIsNull
    | RefAsNonNull
    | RefEqInstr
    | RefI31
    | I31GetS
    | I31GetU
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | StructSet(_, _)
    | ArrayGet(_)
    | ArrayGetS(_)
    | ArrayGetU(_)
    | ArraySet(_)
    | ArrayLen => true
    _ => scalar_instruction(instruction)
  }
}

///|
fn scalar_instruction(instruction : @types.Instruction) -> Bool {
  match instruction {
    Unreachable
    | Nop
    | Drop
    | Select
    | LocalGet(_)
    | LocalSet(_)
    | LocalTee(_)
    | Br(_)
    | BrIf(_)
    | BrTable(_, _)
    | Return
    | I32Const(_)
    | I64Const(_)
    | F32Const(_)
    | F64Const(_)
    | I32Eqz
    | I32Eq
    | I32Ne
    | I32LtS
    | I32LtU
    | I32GtS
    | I32GtU
    | I32LeS
    | I32LeU
    | I32GeS
    | I32GeU
    | I32Clz
    | I32Ctz
    | I32Popcnt
    | I32Add
    | I32Sub
    | I32Mul
    | I32DivS
    | I32DivU
    | I32RemS
    | I32RemU
    | I32And
    | I32Or
    | I32Xor
    | I32Shl
    | I32ShrS
    | I32ShrU
    | I32Rotl
    | I32Rotr
    | I32Extend8S
    | I32Extend16S
    | I64Eqz
    | I64Eq
    | I64Ne
    | I64LtS
    | I64LtU
    | I64GtS
    | I64GtU
    | I64LeS
    | I64LeU
    | I64GeS
    | I64GeU
    | I64Clz
    | I64Ctz
    | I64Popcnt
    | I64Add
    | I64Add128
    | I64Sub128
    | I64Sub
    | I64Mul
    | I64MulWideS
    | I64MulWideU
    | I64DivS
    | I64DivU
    | I64RemS
    | I64RemU
    | I64And
    | I64Or
    | I64Xor
    | I64Shl
    | I64ShrS
    | I64ShrU
    | I64Rotl
    | I64Rotr
    | I64Extend8S
    | I64Extend16S
    | I64Extend32S
    | F32Eq
    | F32Ne
    | F32Lt
    | F32Gt
    | F32Le
    | F32Ge
    | F32Abs
    | F32Neg
    | F32Ceil
    | F32Floor
    | F32Trunc
    | F32Nearest
    | F32Sqrt
    | F32Add
    | F32Sub
    | F32Mul
    | F32Div
    | F32Min
    | F32Max
    | F32Copysign
    | F64Eq
    | F64Ne
    | F64Lt
    | F64Gt
    | F64Le
    | F64Ge
    | F64Abs
    | F64Neg
    | F64Ceil
    | F64Floor
    | F64Trunc
    | F64Nearest
    | F64Sqrt
    | F64Add
    | F64Sub
    | F64Mul
    | F64Div
    | F64Min
    | F64Max
    | F64Copysign
    | I32WrapI64
    | I32TruncF32S
    | I32TruncF32U
    | I32TruncF64S
    | I32TruncF64U
    | I64ExtendI32S
    | I64ExtendI32U
    | I64TruncF32S
    | I64TruncF32U
    | I64TruncF64S
    | I64TruncF64U
    | F32ConvertI32S
    | F32ConvertI32U
    | F32ConvertI64S
    | F32ConvertI64U
    | F32DemoteF64
    | F64ConvertI32S
    | F64ConvertI32U
    | F64ConvertI64S
    | F64ConvertI64U
    | F64PromoteF32
    | I32ReinterpretF32
    | I64ReinterpretF64
    | F32ReinterpretI32
    | F64ReinterpretI64
    | I32TruncSatF32S
    | I32TruncSatF32U
    | I32TruncSatF64S
    | I32TruncSatF64U
    | I64TruncSatF32S
    | I64TruncSatF32U
    | I64TruncSatF64S
    | I64TruncSatF64U => true
    _ => false
  }
}

///|
const NO_INLINE_USER : Int32 = -1

///|
/// Per-function non-collecting call-effect summary produced by streaming
/// prevalidated Section-10 bodies without allocating AST slices.
pub(all) struct FunctionEffectSummary {
  admitted : ReadOnlyArray[Bool]
  read_only : ReadOnlyArray[Bool]
  reads_memory0 : ReadOnlyArray[Bool]
  direct_local_callees : ReadOnlyArray[ReadOnlyArray[Int32]]
  can_track_last_users : Bool
}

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
const MAX_EFFECT_ANALYSIS_FUNCTIONS : Int32 = 65536

///|
const MAX_EFFECT_ANALYSIS_WORK : Int32 = 1048576

///|
/// Shared per-module collector for whole-module non-collecting call-effect
/// proofs across both decoded ASTs and zero-AST Section-10 instruction streams.
struct FunctionEffectCollector {
  num_imports : Int32
  local_count : Int32
  admitted : Array[Bool]
  read_only : Array[Bool]
  reads_memory0 : Array[Bool]
  direct_local_callees : Array[ReadOnlyArray[Int32]]
  scratch_direct : Array[Int32]
  mut can_track_last_users : Bool
  mut work : Int32
}

///|
pub fn FunctionEffectCollector::new(
  num_imports~ : Int32,
  local_count~ : Int32,
) -> FunctionEffectCollector? {
  if local_count <= 0 || local_count > MAX_EFFECT_ANALYSIS_FUNCTIONS {
    return None
  }
  let empty_i32 : ReadOnlyArray[Int32] = ReadOnlyArray::from_array([])
  Some({
    num_imports,
    local_count,
    admitted: Array::make(local_count, true),
    read_only: Array::make(local_count, true),
    reads_memory0: Array::make(local_count, false),
    direct_local_callees: Array::make(local_count, empty_i32),
    scratch_direct: [],
    can_track_last_users: true,
    work: 0,
  })
}

///|
pub fn FunctionEffectCollector::begin_body(
  self : FunctionEffectCollector,
) -> Unit {
  self.scratch_direct.clear()
}

///|
pub fn FunctionEffectCollector::visit_control(
  self : FunctionEffectCollector,
  body_index : Int32,
  is_try_table~ : Bool,
) -> Bool {
  self.work += 1
  if self.work > MAX_EFFECT_ANALYSIS_WORK {
    return false
  }
  if is_try_table {
    self.can_track_last_users = false
    self.admitted[body_index] = false
  }
  true
}

///|
pub fn FunctionEffectCollector::visit_instruction(
  self : FunctionEffectCollector,
  body_index : Int32,
  instruction : @types.Instruction,
) -> Bool {
  self.work += 1
  if self.work > MAX_EFFECT_ANALYSIS_WORK {
    return false
  }
  if instruction is (GlobalSet(_) | StructSet(_, _) | ArraySet(_)) {
    self.read_only[body_index] = false
  }
  match instruction {
    I32Load(0, _, _)
    | I64Load(0, _, _)
    | F32Load(0, _, _)
    | F64Load(0, _, _)
    | I32Load8S(0, _, _)
    | I32Load8U(0, _, _)
    | I32Load16S(0, _, _)
    | I32Load16U(0, _, _)
    | I64Load8S(0, _, _)
    | I64Load8U(0, _, _)
    | I64Load16S(0, _, _)
    | I64Load16U(0, _, _)
    | I64Load32S(0, _, _)
    | I64Load32U(0, _, _) => self.reads_memory0[body_index] = true
    Call(target) | ReturnCall(target) => {
      // Tail calls have a known target but keep their existing GC protocol.
      if instruction is ReturnCall(_) {
        self.admitted[body_index] = false
      }
      let local_callee = target - self.num_imports
      if local_callee >= 0 && local_callee < self.local_count {
        self.scratch_direct.push(local_callee)
      } else {
        self.admitted[body_index] = false
      }
    }
    CallRef(_) | ReturnCallRef(_) => {
      self.can_track_last_users = false
      self.admitted[body_index] = false
    }
    _ =>
      if !noncollecting_instruction(instruction) {
        self.admitted[body_index] = false
      }
  }
  true
}

///|
pub fn FunctionEffectCollector::finish_body(
  self : FunctionEffectCollector,
  body_index : Int32,
) -> Unit {
  if !self.scratch_direct.is_empty() {
    self.direct_local_callees[body_index] = ReadOnlyArray::from_array(
      self.scratch_direct[:],
    )
  }
}

///|
pub fn FunctionEffectCollector::finish(
  self : FunctionEffectCollector,
) -> FunctionEffectSummary {
  {
    admitted: ReadOnlyArray::from_array(self.admitted),
    read_only: ReadOnlyArray::from_array(self.read_only),
    reads_memory0: ReadOnlyArray::from_array(self.reads_memory0),
    direct_local_callees: ReadOnlyArray::from_array(self.direct_local_callees),
    can_track_last_users: self.can_track_last_users,
  }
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
        _ => if !scalar_instruction(op) { return false }
      }
    }
  }
  true
}
