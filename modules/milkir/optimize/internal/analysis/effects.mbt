///|
pub(all) enum MemoryEffect {
  None
  Read
  Write
  Unknown
}

///|
pub struct OpcodeSemantics {
  memory : MemoryEffect
  may_trap : Bool
  other_observable_effect : Bool
}

///|
fn pure_opcode_semantics() -> OpcodeSemantics {
  { memory: None, may_trap: false, other_observable_effect: false, }
}

///|
fn trapping_opcode_semantics() -> OpcodeSemantics {
  { memory: None, may_trap: true, other_observable_effect: false, }
}

///|
fn memory_read_opcode_semantics() -> OpcodeSemantics {
  { memory: Read, may_trap: true, other_observable_effect: false, }
}

///|
fn memory_write_opcode_semantics() -> OpcodeSemantics {
  { memory: Write, may_trap: true, other_observable_effect: false, }
}

///|
fn unknown_opcode_semantics() -> OpcodeSemantics {
  { memory: Unknown, may_trap: true, other_observable_effect: true, }
}

///|
fn @milkir.IntBinaryOp::semantics(
  self : @milkir.IntBinaryOp,
) -> OpcodeSemantics {
  match self {
    SignedDiv | UnsignedDiv | SignedRem | UnsignedRem =>
      trapping_opcode_semantics()
    Add
    | Sub
    | Mul
    | UnsignedMulHigh
    | SignedMulHigh
    | And
    | Or
    | Xor
    | ShiftLeft
    | SignedShiftRight
    | UnsignedShiftRight
    | RotateLeft
    | RotateRight => pure_opcode_semantics()
  }
}

///|
fn @milkir.IntUnaryOp::semantics(self : @milkir.IntUnaryOp) -> OpcodeSemantics {
  match self {
    Not
    | CountLeadingZeros
    | CountTrailingZeros
    | PopulationCount
    | ReverseBytes => pure_opcode_semantics()
  }
}

///|
fn @milkir.FloatBinaryOp::semantics(
  self : @milkir.FloatBinaryOp,
) -> OpcodeSemantics {
  match self {
    Add | Sub | Mul | Div | Min | Max => pure_opcode_semantics()
  }
}

///|
fn @milkir.FloatUnaryOp::semantics(
  self : @milkir.FloatUnaryOp,
) -> OpcodeSemantics {
  match self {
    Neg | Abs | Sqrt | Ceil | Floor | Trunc | Nearest => pure_opcode_semantics()
  }
}

///|
fn @milkir.ConversionOp::semantics(
  self : @milkir.ConversionOp,
) -> OpcodeSemantics {
  match self {
    FloatToSignedInt | FloatToUnsignedInt => trapping_opcode_semantics()
    IntReduce
    | SignedExtend
    | UnsignedExtend
    | FloatPromote
    | FloatDemote
    | FloatToSignedIntSaturating
    | FloatToUnsignedIntSaturating
    | SignedIntToFloat
    | UnsignedIntToFloat
    | Bitcast => pure_opcode_semantics()
  }
}

///|
fn @milkir.ScalarOp::semantics(self : @milkir.ScalarOp) -> OpcodeSemantics {
  match self {
    IntBinary(op) => op.semantics()
    IntUnary(op) => op.semantics()
    FloatBinary(op) => op.semantics()
    FloatUnary(op) => op.semantics()
    Convert(op) => op.semantics()
    IntConst(_)
    | FloatConst32(_)
    | FloatConst64(_)
    | IntCompare(_)
    | FloatCompare(_)
    | SignExtendFrom(_)
    | Select
    | Copy => pure_opcode_semantics()
  }
}

///|
fn @milkir.MemoryOp::semantics(self : @milkir.MemoryOp) -> OpcodeSemantics {
  match self {
    // Every atomic is an ordering boundary, including unused loads and fences.
    Atomic(_) => unknown_opcode_semantics()
    Load(_) | LoadNarrow(_, _, _) | LoadAt(_, _) | LoadNarrowAt(_, _, _, _) =>
      memory_read_opcode_semantics()
    Store(_) | StoreNarrow(_) | StoreAt(_, _) | StoreNarrowAt(_, _) =>
      memory_write_opcode_semantics()
    Vector(LoadExtend(_, _) | LoadSplat(_) | LoadZero(_) | LoadLane(_, _)) =>
      memory_read_opcode_semantics()
    Vector(StoreLane(_, _)) => memory_write_opcode_semantics()
  }
}

///|
fn @milkir.CallOp::semantics(self : @milkir.CallOp) -> OpcodeSemantics {
  match self {
    Direct(_, _) | Pointer(_, _) => unknown_opcode_semantics()
  }
}

///|
fn @milkir.VectorOp::semantics(self : @milkir.VectorOp) -> OpcodeSemantics {
  match self {
    Const(_)
    | Splat(_)
    | ExtractLane(_, _, _)
    | ReplaceLane(_, _)
    | Shuffle(_)
    | Swizzle
    | Bitwise(_)
    | Predicate(_)
    | IntUnary(_, _)
    | IntBinary(_, _)
    | IntShift(_, _)
    | IntCompare(_, _)
    | Narrow(_, _)
    | FloatUnary(_, _)
    | FloatBinary(_, _)
    | FloatCompare(_, _)
    | Convert(_)
    | Relaxed(_) => pure_opcode_semantics()
  }
}

///|
pub fn opcode_semantics(opcode : @milkir.Opcode) -> OpcodeSemantics {
  match opcode {
    Scalar(op) => op.semantics()
    Call(op) => op.semantics()
    Memory(op) => op.semantics()
    GlobalValue(_) => pure_opcode_semantics()
    Ext(extension, _) =>
      match extension.effects {
        None => unknown_opcode_semantics()
        Some(effects) =>
          {
            memory: if effects.write is Some(_) {
              Write
            } else if effects.read is Some(_) {
              Read
            } else {
              None
            },
            may_trap: effects.may_trap,
            other_observable_effect: effects.observable ||
            effects.invalidates_addresses,
          }
      }
    Vector(op) => op.semantics()
  }
}

///|
pub fn MemoryEffect::reads_memory(self : MemoryEffect) -> Bool {
  match self {
    Read | Unknown => true
    None | Write => false
  }
}

///|
pub fn MemoryEffect::may_write_memory(self : MemoryEffect) -> Bool {
  match self {
    Write | Unknown => true
    None | Read => false
  }
}

///|
pub fn OpcodeSemantics::must_preserve_if_unused(self : OpcodeSemantics) -> Bool {
  self.may_trap ||
  self.other_observable_effect ||
  self.memory.may_write_memory()
}

///|
pub fn OpcodeSemantics::can_stage_as_pure_candidate(
  self : OpcodeSemantics,
) -> Bool {
  !self.may_trap && !self.other_observable_effect && self.memory is None
}
