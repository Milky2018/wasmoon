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
pub fn scalar_instruction(instruction : @types.Instruction) -> Bool {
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
/// Local instruction effects and call edges before transitive analysis.
pub(all) struct FunctionEffectSummary {
  admitted : ReadOnlyArray[Bool]
  read_only : ReadOnlyArray[Bool]
  reads_memory0 : ReadOnlyArray[Bool]
  direct_local_callees : ReadOnlyArray[ReadOnlyArray[Int32]]
  can_track_last_users : Bool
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
fn FunctionEffectCollector::record_call(
  self : FunctionEffectCollector,
  body_index : Int32,
  target : Int32,
  tail~ : Bool,
) -> Unit {
  // Tail calls have a known target but keep their existing GC protocol.
  let local_callee = target - self.num_imports
  if local_callee >= 0 && local_callee < self.local_count {
    self.scratch_direct.push(local_callee)
    if tail {
      self.admitted[body_index] = false
    }
  } else {
    self.admitted[body_index] = false
  }
}

///|
/// Mirror visit_instruction without allocating AST nodes for fast leaves.
pub fn FunctionEffectCollector::visit_fast_leaf(
  self : FunctionEffectCollector,
  body_index : Int32,
  leaf : @parser.ScannedFastLeaf,
) -> Bool {
  if leaf is Fallback(instruction) {
    return self.visit_instruction(body_index, instruction)
  }
  self.work += 1
  if self.work > MAX_EFFECT_ANALYSIS_WORK {
    return false
  }
  match leaf {
    Simple(0x10, target, _) => self.record_call(body_index, target, tail=false)
    Simple(0x12, target, _) => self.record_call(body_index, target, tail=true)
    Simple(0x14, _, _) | Simple(0x15, _, _) => {
      self.can_track_last_users = false
      self.admitted[body_index] = false
    }
    // global.set, struct.set and array.set.
    Simple(0x24, _, _) | Simple(0xFB05, _, _) | Simple(0xFB0E, _, _) =>
      self.read_only[body_index] = false
    Mem(op, 0, _, _) if op >= 0x28 && op <= 0x35 =>
      self.reads_memory0[body_index] = true
    Const64(_, _) | RefOp(0xD0, _) => ()
    Simple(op, _, _) if op >= 0x45 && op <= 0xC4 => ()
    Simple(op, _, _) =>
      match op {
        // Scalar control, locals, global.get, i32.const and reference reads.
        0x00
        | 0x01
        | 0x0C
        | 0x0D
        | 0x0F
        | 0x1A
        | 0x1B
        | 0x20
        | 0x21
        | 0x22
        | 0x23
        | 0x41
        | 0xD1
        | 0xD3
        | 0xD4
        | 0xFB02
        | 0xFB03
        | 0xFB04
        | 0xFB0B
        | 0xFB0C
        | 0xFB0D
        | 0xFB0F
        | 0xFB1C
        | 0xFB1D
        | 0xFB1E => ()
        _ => self.admitted[body_index] = false
      }
    _ => self.admitted[body_index] = false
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
    Call(target) | ReturnCall(target) =>
      self.record_call(body_index, target, tail=instruction is ReturnCall(_))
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
