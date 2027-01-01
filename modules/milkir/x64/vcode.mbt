///|
pub type GprWidth = @vcode.RegisterWidth

///|
pub type X64IntUnary = @vcode.ScalarIntUnary

///|
#derive(Eq, Debug)
pub(all) enum X64IntBinary {
  Add
  Sub
  Mul
  And
  AndNot
  Orr
  Eor
  Lsl
  Asr
  Lsr
  Ror
  Rol
  Sdiv
  Udiv
}

///|
/// Optional x86-64 CPU ISA extensions beyond the baseline target contract.
#derive(Eq, Debug)
pub(all) struct X64Features {
  popcnt : Bool
  lzcnt : Bool
  bmi1 : Bool
  bmi2 : Bool
  avx : Bool
  fma : Bool
}

///|
pub fn X64Features::baseline() -> X64Features {
  {
    popcnt: false,
    lzcnt: false,
    bmi1: false,
    bmi2: false,
    avx: false,
    fma: false,
  }
}

///|
pub fn X64Features::union(
  self : X64Features,
  other : X64Features,
) -> X64Features {
  {
    popcnt: self.popcnt || other.popcnt,
    lzcnt: self.lzcnt || other.lzcnt,
    bmi1: self.bmi1 || other.bmi1,
    bmi2: self.bmi2 || other.bmi2,
    avx: self.avx || other.avx,
    fma: self.fma || other.fma,
  }
}

///|
pub type X64Condition = @vcode.IntegerCondition

///|
pub type X64FloatUnary = @lowering.FloatUnaryOp

///|
pub type X64FloatBinary = @lowering.FloatBinaryOp

///|
pub type X64FloatTernary = @lowering.FloatTernaryOp

///|
pub type X64VectorIntUnary = @lowering.VectorIntUnaryOp

///|
pub type X64VectorIntBinary = @lowering.VectorIntBinaryOp

///|
pub type X64VectorPredicate = @lowering.VectorPredicateOp

///|
pub type X64VectorConversion = @vcode.VectorConversion

///|
pub type X64FloatCondition = @lowering.FloatComparison

///|
pub type X64FloatTrapCondition = @vcode.FloatTrapCondition

///|
#derive(Eq, Debug)
pub(all) enum X64Conversion {
  WrapI64ToI32
  ExtendI32ToI64(@native.Signedness)
  ZeroExtendKnownI32
  SignExtend(@native.IntegerType, @native.AccessWidth)
  DemoteF64ToF32
  PromoteF32ToF64
  Bitcast(@native.ValueType, @native.ValueType)
  IntToFloat(@native.IntegerType, @native.FloatType, @native.Signedness)
  FloatToInt(@native.FloatType, @native.IntegerType, @native.Signedness)
  FloatToIntSaturating(
    @native.FloatType,
    @native.IntegerType,
    @native.Signedness,
  )
}

///|
pub type X64StackObject = @vcode.SizedStackObject

///|
#derive(Eq, Debug)
pub(all) enum X64Inst {
  IncomingReg(@native.ValueType, @vcode.PhysicalReg)
  IncomingStack(@native.ValueType, Int32)
  IncomingResultArea(@vcode.PhysicalReg)
  IncomingCallResult(@native.ValueType, @vcode.PhysicalReg)
  IncomingCallAreaResult(@native.ValueType, Int32)
  OutgoingReg(@native.ValueType, @vcode.PhysicalReg)
  OutgoingAreaResult(@native.ValueType, Int32)
  KeepAlive(@native.ValueType)
  LoadConstant(GprWidth, UInt64)
  LoadVectorConstant(UInt64, UInt64)
  LoadNull(@native.ValueType)
  StackAddress(X64StackObject)
  LoadFloatConstant(@native.ValueType, UInt64)
  Move(@native.ValueType)
  CarrierMove(@native.ValueType, @native.ValueType)
  Select(@native.ValueType)
  VectorSelect
  VectorSplat(@lowering.VectorLane)
  VectorExtractLane(@lowering.VectorLane, Int32, @native.Signedness?)
  VectorReplaceLane(@lowering.VectorLane, Int32)
  VectorShuffle(FixedArray[Int32])
  VectorSwizzle
  VectorBitwise(@lowering.VectorBitwiseOp)
  VectorIntUnary(@lowering.VectorLane, X64VectorIntUnary)
  VectorIntBinary(@lowering.VectorLane, X64VectorIntBinary)
  VectorIntShift(@lowering.VectorLane, @lowering.VectorIntShiftOp)
  VectorIntShiftImmediate(
    @lowering.VectorLane,
    @lowering.VectorIntShiftOp,
    Int32,
  )
  VectorIntCompare(@lowering.VectorLane, @lowering.VectorIntComparison)
  VectorConvert(X64VectorConversion)
  VectorPredicate(X64VectorPredicate)
  VectorFloatUnary(@lowering.VectorLane, @lowering.VectorFloatUnaryOp)
  VectorFloatBinary(@lowering.VectorLane, @lowering.VectorFloatBinaryOp)
  VectorFloatTernary(@lowering.VectorLane, @lowering.FloatTernaryOp)
  VectorFloatCompare(@lowering.VectorLane, @lowering.VectorFloatComparison)
  VectorPairwiseAddI16x8
  VectorRelaxedDot8To16
  VectorRelaxedLaneSelect(@lowering.VectorLane)
  VectorRelaxedQ15MulrSigned
  VectorRelaxedTruncSigned(@lowering.VectorLane)
  IntUnary(GprWidth, X64IntUnary)
  CountTrailingZeros(GprWidth)
  IntBinary(GprWidth, X64IntBinary)
  IntShiftImmediate(GprWidth, X64IntBinary, Int32)
  IntBinaryImmediate(GprWidth, X64IntBinary, UInt64)
  IntAddShiftedLeft(GprWidth, Int32)
  IntAddShiftedLeftImmediate(GprWidth, Int32, Int32)
  IntShiftVariableBmi2(GprWidth, @encoding.Bmi2ShiftOp)
  PopulationCount(GprWidth)
  IntHighMultiply(GprWidth, @native.Signedness)
  IntWideMultiply(GprWidth, @native.Signedness)
  IntRemainder(GprWidth, @native.Signedness)
  TrapIfZero(GprWidth)
  TrapIfSignedDivOverflow(GprWidth)
  CompareSelect(@native.ValueType, @native.ValueType, X64Condition)
  CompareSelectImmediate(
    @native.ValueType,
    @native.ValueType,
    X64Condition,
    UInt64,
  )
  TestSelect(@native.ValueType, @native.ValueType, X64Condition)
  TestSelectImmediate(
    @native.ValueType,
    @native.ValueType,
    X64Condition,
    UInt64,
  )
  CompareSet(GprWidth, X64Condition)
  CompareSetImmediate(GprWidth, X64Condition, UInt64)
  ReferenceCompareSet(@native.ValueType, X64Condition)
  ReferenceCompareSetImmediate(@native.ValueType, X64Condition)
  FloatUnary(@native.ValueType, X64FloatUnary)
  FloatBinary(@native.ValueType, X64FloatBinary)
  FloatTernary(@native.ValueType, X64FloatTernary)
  FloatCompareSet(@native.ValueType, X64FloatCondition)
  TrapIfFloat(@native.ValueType, X64FloatTrapCondition)
  Convert(X64Conversion)
  AddAddress
  ScalarLoad(
    @native.AccessWidth,
    @native.LoadExtension,
    @native.ValueType,
    UInt64,
  )
  ScalarLoadIndexed(
    @native.AccessWidth,
    @native.LoadExtension,
    @native.ValueType,
    Int32,
    UInt64,
  )
  ScalarStore(@native.AccessWidth, @native.ValueType, UInt64)
  ScalarStoreIndexed(@native.AccessWidth, @native.ValueType, Int32, UInt64)
  ScalarStoreImmediate(@native.AccessWidth, @native.ValueType, UInt64, UInt64)
  ScalarStoreIndexedImmediate(
    @native.AccessWidth,
    @native.ValueType,
    Int32,
    UInt64,
    UInt64,
  )
  StoreRepeated64(UInt64, UInt32, UInt64)
  VectorLoad128(UInt64)
  VectorLoad128Indexed(Int32, UInt64)
  VectorStore128(UInt64)
  VectorStore128Indexed(Int32, UInt64)
  VectorLoadSplat(@lowering.VectorLane, UInt64)
  VectorLoadExtend(@lowering.VectorLane, @native.Signedness, UInt64)
  VectorLoadZero(@native.AccessWidth, UInt64)
  VectorLoadLane(@lowering.VectorLane, Int32, UInt64)
  VectorStoreLane(@lowering.VectorLane, Int32, UInt64)
  AtomicLoad(@native.AccessWidth, @native.ValueType)
  AtomicStore(@native.AccessWidth, @native.ValueType)
  AtomicRmw(@native.AccessWidth, @native.ValueType, @lowering.AtomicRmwOp)
  AtomicCompareExchange(@native.AccessWidth, @native.ValueType)
  AtomicFence
  PlatformCall(@native.ExternalSymbol, @native.Signature)
  StackExchange(resuming~ : Bool)
  StackSwitchCall(
    @native.ExternalSymbol,
    @native.ExternalSymbol,
    @native.Signature,
  )
  // Rootless unary platform call that preserves live volatile registers locally.
  PreserveLiveCall(@native.ExternalSymbol)
  ReturnsTwicePlatformCall(@native.ExternalSymbol, @native.Signature)
  InternalCall(@native.CodeSymbol, @native.Signature, InternalCallPlan)
  InternalCallIndirect(@native.Signature, InternalCallPlan)
  TailCallDirect(@native.CodeSymbol, @native.Signature, InternalCallPlan)
  TailCallIndirect(@native.Signature, InternalCallPlan)
  Jump
  BranchNonZero32
  BranchCompare(GprWidth, X64Condition)
  BranchCompareImmediate(GprWidth, X64Condition, UInt64)
  BranchReferenceCompare(@native.ValueType, X64Condition)
  BranchReferenceNull(@native.ValueType, X64Condition)
  BranchFloatCompare(@native.ValueType, X64FloatCondition)
  BranchTest(GprWidth, X64Condition)
  BranchTestImmediate(GprWidth, X64Condition, UInt64)
  Switch(GprWidth, Array[UInt64])
  Trap(@native.TrapReason)
  Return
}

///|
fn platform_call_layout(types : Array[@native.ValueType]) -> CallLayout {
  @vcode.platform_call_layout(types, @encoding.sysv_int_arg_regs[:])
}

///|
fn platform_result_registers(
  types : Array[@native.ValueType],
) -> Array[@vcode.PhysicalReg] {
  @vcode.platform_result_registers(
    types,
    integer_registers=@encoding.sysv_int_result_regs,
  )
}

///|
fn stack_switch_clobbers() -> Array[@vcode.PhysicalReg] {
  let all = platform_call_clobbers().copy()
  for id in [3, 12, 13, 14, 15] {
    all.push(PhysicalReg(id, Int))
  }
  all
}

///|
fn platform_call_clobbers() -> Array[@vcode.PhysicalReg] {
  let clobbers : Array[@vcode.PhysicalReg] = []
  for index in @encoding.sysv_caller_saved_gprs {
    clobbers.push(PhysicalReg(index, Int))
  }
  for index in 0..<16 {
    clobbers.push(PhysicalReg(index, FpVector))
  }
  clobbers
}

///|
/// The preserving call saves only allocated values. ABI and spill scratch
/// registers are still clobbered by the runtime call.
let preserving_call_clobbers : Array[@vcode.PhysicalReg] = platform_call_clobbers().filter(reg => {
    !is_allocatable(reg)
  },
)

///|
fn internal_call_clobbers(plan : InternalCallPlan) -> Array[@vcode.PhysicalReg] {
  let clobbers = platform_call_clobbers()
  if plan.result_area_register() is Some(reg) && !clobbers.contains(reg) {
    clobbers.push(reg)
  }
  clobbers
}

///|
fn integer_type(width : GprWidth) -> @native.ValueType {
  match width {
    W32 => I32
    W64 => I64
  }
}

///|
/// Physical registers an x64 instruction always overwrites beyond its declared
/// outputs.
///
/// These are properties of the instruction encoding itself, not of any
/// particular lowering path:
///
/// - Variable shifts and rotates take their count in `cl`, so the emitter
///   always materializes the count into `rcx`.
/// - `imul`/`idiv`/`div` and the `rax`-based atomic read-modify-write loops
///   write both `rax` and `rdx`.
///
/// Lowering must not be trusted to remember them. The `append_body` helper in
/// `lower.mbt` unions this set into every appended instruction, so a clobber
/// cannot be lost by a special-case lowering path that bypasses the generic
/// instruction-selection code.
fn X64Inst::mandatory_clobbers(self : X64Inst) -> Array[@vcode.PhysicalReg] {
  let rax = @vcode.PhysicalReg(0, Int)
  let rcx = @vcode.PhysicalReg(1, Int)
  let rdx = @vcode.PhysicalReg(2, Int)
  match self {
    IntBinary(_, Lsl | Asr | Lsr | Ror | Rol) => [rcx]
    IntBinary(_, Sdiv | Udiv) => [rdx]
    IntRemainder(_, _) | IntHighMultiply(_, _) => [rax]
    AtomicRmw(_, _, And | Or | Xor) => [rdx]
    _ => []
  }
}

///|
/// Reject VCode that omits an instruction's mandatory clobbers.
///
/// Register allocation trusts the declared clobber set: a missing entry lets it
/// keep a live value in a register the emitter is going to overwrite. Checking
/// it here makes the invariant hold for any VCode reaching the verifier, not
/// only VCode built through this module's `append_body` helper.
fn require_mandatory_clobbers(
  function : @vcode.Function[X64Inst],
  instruction : @vcode.Instruction,
) -> Unit raise TargetVCodeVerifyError {
  let inst = function.instruction(instruction).unwrap()
  let required = inst.mandatory_clobbers()
  if required.is_empty() {
    return
  }
  let declared = function.instruction_clobbers(instruction)
  for reg in required {
    if !declared.contains(reg) {
      raise InvalidInstruction(
        instruction~,
        message="instruction must declare its mandatory clobber of physical register \{reg.id}",
      )
    }
  }
}

///|
fn fits_signed_32(bits : UInt64) -> Bool {
  let signed = bits.reinterpret_as_int64()
  signed >= -0x80000000L && signed <= 0x7FFFFFFFL
}

///|
fn valid_int_binary_immediate(
  width : GprWidth,
  operation : X64IntBinary,
  bits : UInt64,
) -> Bool {
  if !(operation is (Add | Sub | Mul | And | Orr | Eor)) {
    return false
  }
  match width {
    W32 => bits <= 0xFFFFFFFFUL
    W64 => fits_signed_32(bits) || (operation == And && bits == 0xFFFFFFFFUL)
  }
}

///|
fn valid_int_compare_immediate(width : GprWidth, bits : UInt64) -> Bool {
  match width {
    W32 => bits <= 0xFFFFFFFFUL
    W64 => fits_signed_32(bits)
  }
}

///|
fn valid_indexed_address(shift : Int32, offset : UInt64) -> Bool {
  shift >= 0 && shift <= 3 && fits_signed_32(offset)
}

///|
fn valid_store_immediate(width : @native.AccessWidth, bits : UInt64) -> Bool {
  match width {
    W8 | W16 | W32 => true
    W64 => fits_signed_32(bits)
    W128 => false
  }
}

///|
fn valid_bit_test_immediate(width : GprWidth, bits : UInt64) -> Bool {
  match width {
    W32 => bits <= 0xFFFFFFFFUL
    W64 => bits <= 0xFFFFFFFFUL || fits_signed_32(bits)
  }
}

///|
/// Whether executing this instruction guarantees that its `I32` GPR result has
/// bits 32..63 cleared to zero on x86_64.
fn X64Inst::produces_zero_extended_i32(self : X64Inst) -> Bool {
  match self {
    LoadConstant(W32, _)
    | IntUnary(W32, Neg | Mvn | Clz | Rev)
    | CountTrailingZeros(W32)
    | PopulationCount(W32)
    | IntBinary(
      W32,
      Add
      | Sub
      | Mul
      | And
      | AndNot
      | Orr
      | Eor
      | Lsl
      | Lsr
      | Asr
      | Ror
      | Rol
      | Sdiv
      | Udiv,
    )
    | IntRemainder(W32, _)
    | IntBinaryImmediate(W32, _, _)
    | IntAddShiftedLeft(W32, _)
    | IntAddShiftedLeftImmediate(W32, _, _)
    | IntShiftVariableBmi2(W32, _)
    | IntHighMultiply(W32, _)
    | IntWideMultiply(W32, _)
    | Select(I32)
    | CompareSelect(_, I32, _)
    | CompareSelectImmediate(_, I32, _, _)
    | TestSelect(_, I32, _)
    | TestSelectImmediate(_, I32, _, _)
    | CompareSet(_, _)
    | CompareSetImmediate(_, _, _)
    | ReferenceCompareSet(_, _)
    | ReferenceCompareSetImmediate(_, _)
    | FloatCompareSet(_, _)
    | VectorPredicate(_)
    | Convert(
      SignExtend(I32, W8 | W16)
      | FloatToInt(_, I32, _)
      | FloatToIntSaturating(_, I32, _),
    )
    | ScalarLoad(W8 | W16, Unsigned, I32, _)
    | ScalarLoad(W32, None, I32, _)
    | ScalarLoadIndexed(W8 | W16, Unsigned, I32, _, _)
    | ScalarLoadIndexed(W32, None, I32, _, _) => true
    IntShiftImmediate(W32, _, amount) => amount > 0
    _ => false
  }
}

///|
fn conversion_shape(
  conversion : X64Conversion,
) -> (@native.ValueType, @native.ValueType)? {
  match conversion {
    WrapI64ToI32 => Some((I64, I32))
    ExtendI32ToI64(_) | ZeroExtendKnownI32 => Some((I32, I64))
    SignExtend(I32, W8 | W16) => Some((I32, I32))
    SignExtend(I64, W8 | W16 | W32) => Some((I64, I64))
    DemoteF64ToF32 => Some((F64, F32))
    PromoteF32ToF64 => Some((F32, F64))
    Bitcast(from, to) =>
      if @native.valid_scalar_bitcast(from, to) {
        Some((from, to))
      } else {
        None
      }
    IntToFloat(I32, F32, _) => Some((I32, F32))
    IntToFloat(I32, F64, _) => Some((I32, F64))
    IntToFloat(I64, F32, _) => Some((I64, F32))
    IntToFloat(I64, F64, _) => Some((I64, F64))
    FloatToInt(F32, I32, _) | FloatToIntSaturating(F32, I32, _) =>
      Some((F32, I32))
    FloatToInt(F32, I64, _) | FloatToIntSaturating(F32, I64, _) =>
      Some((F32, I64))
    FloatToInt(F64, I32, _) | FloatToIntSaturating(F64, I32, _) =>
      Some((F64, I32))
    FloatToInt(F64, I64, _) | FloatToIntSaturating(F64, I64, _) =>
      Some((F64, I64))
    _ => None
  }
}

///|
pub fn verify_vcode(
  function : @vcode.Function[X64Inst],
) -> Unit raise TargetVCodeVerifyError {
  @vcode.verify_selected(function) catch {
    error => raise CommonFailure(cause=error)
  }
  verify_target_vcode(function)
}

///|
fn verify_target_vcode(
  function : @vcode.Function[X64Inst],
) -> Unit raise TargetVCodeVerifyError {
  let mut zero_extended_values : Array[Bool]? = None
  for index in 0..<function.instruction_count() {
    let instruction = function.instruction_at(index).unwrap()
    require_mandatory_clobbers(function, instruction)
    let check = @vcode.TargetInstructionVerifier(function, instruction)
    match function.instruction(instruction).unwrap() {
      IncomingReg(ty, reg) => check.incoming_reg(ty, reg)
      IncomingStack(ty, offset) => check.incoming_stack(ty, offset)
      IncomingResultArea(reg) => check.incoming_result_area(reg)
      IncomingCallResult(ty, reg) => check.incoming_call_result(ty, reg)
      IncomingCallAreaResult(ty, offset) =>
        check.incoming_call_area_result(ty, offset)
      LoadConstant(width, bits) =>
        check.load_constant(integer_type(width), bits)
      LoadVectorConstant(_, _) => check.shape([], [V128])
      LoadNull(ty) => check.load_null(ty)
      StackAddress(object) => check.stack_address(object.is_valid())
      LoadFloatConstant(ty, bits) => check.load_float_constant(ty, bits)
      OutgoingReg(ty, reg) => check.outgoing_reg(ty, reg)
      OutgoingAreaResult(ty, offset) => check.outgoing_area_result(ty, offset)
      KeepAlive(ty) => check.shape([ty], [])
      Move(ty) => check.shape([ty], [ty])
      CarrierMove(from, to) => check.carrier_move(from, to)
      Select(ty) => check.scalar_select(ty)
      VectorSelect => check.shape([I32, V128, V128], [V128])
      VectorSplat(lane) => check.shape([lane.scalar_type()], [V128])
      VectorExtractLane(lane, index, extension) =>
        check.vector_extract_lane(lane, index, extension is Some(_))
      VectorReplaceLane(lane, index) => check.vector_replace_lane(lane, index)
      VectorShuffle(mask) => check.vector_shuffle(mask)
      VectorSwizzle
      | VectorRelaxedDot8To16
      | VectorPairwiseAddI16x8
      | VectorRelaxedQ15MulrSigned => check.shape([V128, V128], [V128])
      VectorRelaxedLaneSelect(lane) => {
        if !(lane is (I8x16 | I16x8 | I32x4 | I64x2)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 relaxed laneselect requires an integer vector lane",
          )
        }
        check.shape([V128, V128, V128], [V128])
      }
      VectorRelaxedTruncSigned(lane) => {
        if !(lane is (F32x4 | F64x2)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 relaxed signed truncation requires a float vector lane",
          )
        }
        check.shape([V128], [V128])
      }
      VectorIntUnary(lane, operation) => check.vector_int_unary(lane, operation)
      VectorIntBinary(lane, operation) =>
        check.vector_int_binary(lane, operation)
      VectorIntShift(lane, _) => check.vector_int_shift(lane)
      VectorIntShiftImmediate(lane, _, amount) => {
        let lane_bits = match lane {
          I8x16 => 8
          I16x8 => 16
          I32x4 => 32
          I64x2 => 64
          F32x4 | F64x2 => 0
        }
        if lane_bits == 0 || amount < 0 || amount >= lane_bits {
          raise InvalidInstruction(
            instruction~,
            message="x64 immediate vector shift lane or amount is invalid",
          )
        }
        check.shape([V128], [V128])
      }
      VectorIntCompare(lane, _) => check.vector_int_compare(lane)
      VectorConvert(conversion) => check.vector_conversion(conversion)
      VectorPredicate(predicate) => check.vector_predicate(predicate)
      VectorFloatUnary(lane, _) => check.vector_float_unary(lane)
      VectorFloatBinary(lane, _) | VectorFloatCompare(lane, _) =>
        check.vector_float_binary(lane)
      VectorFloatTernary(lane, _) => check.vector_float_ternary(lane)
      VectorBitwise(operation) => check.vector_bitwise(operation)
      IntUnary(width, _) | CountTrailingZeros(width) | PopulationCount(width) =>
        check.shape([integer_type(width)], [integer_type(width)])
      IntShiftImmediate(width, operation, amount) => {
        let ty = integer_type(width)
        let bit_width = if width == W32 { 32 } else { 64 }
        if !(operation is (Lsl | Asr | Lsr | Ror | Rol)) ||
          amount < 0 ||
          amount >= bit_width {
          raise InvalidInstruction(
            instruction~,
            message="x64 immediate shift operation or amount is invalid",
          )
        }
        check.shape([ty], [ty])
      }
      IntBinaryImmediate(width, operation, bits) => {
        let ty = integer_type(width)
        if !valid_int_binary_immediate(width, operation, bits) {
          raise InvalidInstruction(
            instruction~,
            message="x64 integer immediate cannot be encoded",
          )
        }
        check.shape([ty], [ty])
      }
      IntAddShiftedLeft(width, amount)
      | IntAddShiftedLeftImmediate(width, amount, _) => {
        let ty = integer_type(width)
        if amount < 1 || amount > 3 {
          raise InvalidInstruction(
            instruction~,
            message="x64 LEA shift amount must be in 1..3",
          )
        }
        check.shape([ty, ty], [ty])
      }
      IntBinary(width, _)
      | IntShiftVariableBmi2(width, _)
      | IntHighMultiply(width, _)
      | IntRemainder(width, _) =>
        check.shape([integer_type(width), integer_type(width)], [
          integer_type(width),
        ])
      IntWideMultiply(width, _) => {
        let ty = integer_type(width)
        check.shape([ty, ty], [ty, ty])
        let lhs = function.instruction_operand_at(instruction, 0).unwrap()
        let rhs = function.instruction_operand_at(instruction, 1).unwrap()
        let low = function.instruction_operand_at(instruction, 2).unwrap()
        let high = function.instruction_operand_at(instruction, 3).unwrap()
        if lhs.constraint != FixedReg(int_physical(0)) ||
          !(rhs.constraint is (AnyReg | FixedReg(_))) ||
          low.constraint != FixedReg(int_physical(0)) ||
          high.constraint != FixedReg(int_physical(2)) {
          raise InvalidInstruction(
            instruction~,
            message="wide multiply must read RAX and a register multiplier and write [RAX, RDX]",
          )
        }
      }
      TrapIfZero(width) => check.trap_if_zero(integer_type(width))
      TrapIfSignedDivOverflow(width) =>
        check.trap_if_signed_div_overflow(integer_type(width))
      CompareSelectImmediate(input, output, condition, bits) => {
        let valid_output = output is (I32 | I64 | Ptr64 | GcRef64)
        let valid_input = match input {
          I32 => valid_int_compare_immediate(W32, bits)
          I64 => valid_int_compare_immediate(W64, bits)
          Ptr64 | GcRef64 => condition is (Eq | Ne) && bits == 0UL
          _ => false
        }
        if !valid_input || !valid_output {
          raise InvalidInstruction(
            instruction~,
            message="comparison immediate or type cannot be encoded",
          )
        }
        check.shape([input, output, output], [output])
      }
      CompareSelect(input, output, condition) => {
        let valid_output = output is (I32 | I64 | Ptr64 | GcRef64)
        let valid_input = match input {
          I32 | I64 => true
          Ptr64 | GcRef64 => condition is (Eq | Ne)
          _ => false
        }
        if !valid_input || !valid_output {
          raise InvalidInstruction(
            instruction~,
            message="comparison select input or output type is invalid",
          )
        }
        check.shape([input, input, output, output], [output])
      }
      TestSelectImmediate(input, output, condition, bits) => {
        let valid_output = output is (I32 | I64 | Ptr64 | GcRef64)
        let valid_input = condition is (Eq | Ne) &&
          (match input {
            I32 => valid_bit_test_immediate(W32, bits)
            I64 => valid_bit_test_immediate(W64, bits)
            _ => false
          })
        if !valid_input || !valid_output {
          raise InvalidInstruction(
            instruction~,
            message="bit-test select immediate or type cannot be encoded",
          )
        }
        check.shape([input, output, output], [output])
      }
      TestSelect(input, output, condition) => {
        let valid_output = output is (I32 | I64 | Ptr64 | GcRef64)
        let valid_input = condition is (Eq | Ne) && input is (I32 | I64)
        if !valid_input || !valid_output {
          raise InvalidInstruction(
            instruction~,
            message="bit-test select input or output type is invalid",
          )
        }
        check.shape([input, input, output, output], [output])
      }
      CompareSet(width, _) =>
        check.shape([integer_type(width), integer_type(width)], [I32])
      CompareSetImmediate(width, _, bits) => {
        if !valid_int_compare_immediate(width, bits) {
          raise InvalidInstruction(
            instruction~,
            message="x64 comparison immediate cannot be encoded",
          )
        }
        check.shape([integer_type(width)], [I32])
      }
      ReferenceCompareSet(ty, _) => check.reference_compare(ty)
      ReferenceCompareSetImmediate(ty, condition) => {
        if !(ty is (Ptr64 | GcRef64)) || !(condition is (Eq | Ne)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 reference null comparison requires Ptr64/GcRef64 equality",
          )
        }
        check.shape([ty], [I32])
      }
      FloatUnary(ty, _) => check.float_unary(ty)
      FloatBinary(ty, _) => check.float_binary(ty)
      FloatTernary(ty, _) => check.float_ternary(ty)
      FloatCompareSet(ty, _) => check.float_compare(ty)
      TrapIfFloat(ty, condition) =>
        check.trap_if_float(ty, condition == Unordered)
      Convert(conversion) => {
        check.conversion(
          conversion_shape(conversion),
          conversion is (Bitcast(I64, Ptr64) | Bitcast(Ptr64, I64)),
          target="x64",
        )
        if conversion is ZeroExtendKnownI32 {
          let known = match zero_extended_values {
            Some(known) => known
            None => {
              let table = Array::make(function.value_count(), false)
              for def_index in 0..<function.instruction_count() {
                let def_inst = function.instruction_at(def_index).unwrap()
                if function
                  .instruction(def_inst)
                  .unwrap()
                  .produces_zero_extended_i32() {
                  for result in function.instruction_results(def_inst) {
                    if function.value_index(result) is Some(id) {
                      table[id] = true
                    }
                  }
                }
              }
              zero_extended_values = Some(table)
              table
            }
          }
          let source = function.instruction_operand_at(instruction, 0).unwrap().value
          let source_known = match function.value_index(source) {
            Some(id) => known[id]
            None => false
          }
          if !source_known {
            raise InvalidInstruction(
              instruction~,
              message="ZeroExtendKnownI32 requires an I32 operand proven to have zeroed upper 32 bits",
            )
          }
        }
      }
      AddAddress => check.shape([Ptr64, I64], [Ptr64])
      ScalarLoad(width, extension, result_type, _) =>
        check.scalar_load(width, extension, result_type, target="x64")
      ScalarLoadIndexed(width, extension, result_type, shift, offset) => {
        if !@native.valid_scalar_load(width, extension, result_type) ||
          !valid_indexed_address(shift, offset) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 indexed scalar load",
          )
        }
        check.shape([Ptr64, I64], [result_type])
      }
      StoreRepeated64(offset, count, _) => check.store_repeated64(offset, count)
      ScalarStore(width, value_type, _) =>
        check.scalar_store(width, value_type, target="x64")
      ScalarStoreIndexed(width, value_type, shift, offset) => {
        if !@native.valid_scalar_store(width, value_type) ||
          !valid_indexed_address(shift, offset) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 indexed scalar store",
          )
        }
        check.shape([Ptr64, I64, value_type], [])
      }
      ScalarStoreImmediate(width, value_type, _, bits) => {
        if !@native.valid_scalar_store(width, value_type) ||
          !valid_store_immediate(width, bits) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 immediate scalar store",
          )
        }
        check.shape([Ptr64], [])
      }
      ScalarStoreIndexedImmediate(width, value_type, shift, offset, bits) => {
        if !@native.valid_scalar_store(width, value_type) ||
          !valid_indexed_address(shift, offset) ||
          !valid_store_immediate(width, bits) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 indexed immediate scalar store",
          )
        }
        check.shape([Ptr64, I64], [])
      }
      VectorLoad128(_) | VectorLoadSplat(_, _) => check.shape([Ptr64], [V128])
      VectorLoad128Indexed(shift, offset) => {
        if !valid_indexed_address(shift, offset) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 indexed vector load",
          )
        }
        check.shape([Ptr64, I64], [V128])
      }
      VectorStore128(_) => check.shape([Ptr64, V128], [])
      VectorStore128Indexed(shift, offset) => {
        if !valid_indexed_address(shift, offset) {
          raise InvalidInstruction(
            instruction~,
            message="invalid x64 indexed vector store",
          )
        }
        check.shape([Ptr64, I64, V128], [])
      }
      VectorLoadZero(width, _) => check.vector_load_zero(width)
      VectorLoadExtend(lane, _, _) => check.vector_load_extend(lane)
      VectorLoadLane(lane, index, _) => check.vector_load_lane(lane, index)
      VectorStoreLane(lane, index, _) => check.vector_store_lane(lane, index)
      AtomicLoad(width, ty) => check.atomic_load(width, ty, target="x64")
      AtomicStore(width, ty) => check.atomic_store(width, ty, target="x64")
      AtomicRmw(width, ty, operation) => {
        check.atomic_rmw(width, ty, target="x64")
        if operation is (And | Or | Xor) {
          check.atomic_early_def(
            "compare-exchange atomic RMW result must be an early definition",
          )
        }
      }
      AtomicCompareExchange(width, ty) => {
        check.atomic_compare_exchange(width, ty, target="x64")
        for index, register in [11, 0, 10, 0] {
          let operand = function
            .instruction_operand_at(instruction, index)
            .unwrap()
          if operand.constraint != FixedReg(int_physical(register)) {
            raise InvalidInstruction(
              instruction~,
              message="atomic compare-exchange must reserve its address, accumulator, and replacement registers",
            )
          }
        }
      }
      AtomicFence => check.shape([], [])
      StackExchange(_) => {
        check.shape([Ptr64], [])
        if function.instruction_clobbers(instruction) != stack_switch_clobbers() ||
          function.instruction_operand_at(instruction, 0).unwrap().constraint !=
          AnyReg {
          raise InvalidInstruction(
            instruction~,
            message="invalid context exchange",
          )
        }
      }
      StackSwitchCall(enter, finish, signature) => {
        if !(signature.results is ([] | [I32])) ||
          enter.name.is_empty() ||
          finish.name.is_empty() {
          raise InvalidInstruction(
            instruction~,
            message="invalid stack switch signature or target",
          )
        }
        check.platform_call(
          signature, platform_call_layout, is_allocatable, stack_switch_clobbers,
        )
      }
      PlatformCall(_, signature) | ReturnsTwicePlatformCall(_, signature) =>
        check.platform_call(
          signature, platform_call_layout, is_allocatable, platform_call_clobbers,
        )
      PreserveLiveCall(_) => {
        check.shape([Ptr64], [])
        let metadata = function.instruction_metadata(instruction).unwrap()
        if function.protocol() != Internal ||
          function.instruction_operand_at(instruction, 0).unwrap().constraint !=
          AnyReg ||
          function.instruction_clobbers(instruction) != preserving_call_clobbers ||
          !metadata.live_gc_roots.is_empty() ||
          metadata.stack_map is Some(_) {
          raise InvalidInstruction(
            instruction~,
            message="preserving live registers requires an internal frame and a rootless call with only scratch clobbers",
          )
        }
      }
      InternalCall(_, signature, plan) =>
        check.internal_call(
          signature,
          plan,
          indirect=false,
          is_allocatable,
          internal_call_clobbers,
        )
      InternalCallIndirect(signature, plan) =>
        check.internal_call(
          signature,
          plan,
          indirect=true,
          is_allocatable,
          internal_call_clobbers,
        )
      TailCallDirect(_, signature, plan) =>
        require_tail_call_plan(
          function,
          instruction,
          signature,
          plan,
          false,
          is_allocatable,
          internal_call_clobbers(plan),
        )
      TailCallIndirect(signature, plan) =>
        require_tail_call_plan(
          function,
          instruction,
          signature,
          plan,
          true,
          is_allocatable,
          internal_call_clobbers(plan),
        )
      Jump => check.shape([], [], successors=1)
      BranchNonZero32 => check.shape([I32], [], successors=2)
      BranchCompare(width, _) =>
        check.shape(
          [integer_type(width), integer_type(width)],
          [],
          successors=2,
        )
      BranchCompareImmediate(width, _, bits) => {
        if !valid_int_compare_immediate(width, bits) {
          raise InvalidInstruction(
            instruction~,
            message="x64 branch comparison immediate cannot be encoded",
          )
        }
        check.shape([integer_type(width)], [], successors=2)
      }
      BranchReferenceCompare(ty, condition) => {
        if !(ty is (Ptr64 | GcRef64)) || !(condition is (Eq | Ne)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 reference branch requires Ptr64/GcRef64 equality",
          )
        }
        check.shape([ty, ty], [], successors=2)
      }
      BranchReferenceNull(ty, condition) => {
        if !(ty is (Ptr64 | GcRef64)) || !(condition is (Eq | Ne)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 reference null branch requires Ptr64/GcRef64 equality",
          )
        }
        check.shape([ty], [], successors=2)
      }
      BranchFloatCompare(ty, _) => {
        if !(ty is (F32 | F64)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 float branch requires F32 or F64 operands",
          )
        }
        check.shape([ty, ty], [], successors=2)
      }
      BranchTest(width, condition) => {
        if !(condition is (Eq | Ne)) {
          raise InvalidInstruction(
            instruction~,
            message="x64 bit-test branch requires Eq or Ne condition",
          )
        }
        check.shape(
          [integer_type(width), integer_type(width)],
          [],
          successors=2,
        )
      }
      BranchTestImmediate(width, condition, bits) => {
        if !(condition is (Eq | Ne)) || !valid_bit_test_immediate(width, bits) {
          raise InvalidInstruction(
            instruction~,
            message="x64 immediate bit-test branch condition or mask is invalid",
          )
        }
        check.shape([integer_type(width)], [], successors=2)
      }
      Switch(width, cases) => check.switch_shape(integer_type(width), cases)
      Trap(reason) => check.trap(reason)
      Return => check.return_shape()
    }
  }
  @vcode.verify_abi_materialization(
    function, abi_materialization, platform_result_registers,
  )
}

///|
fn verify_feature_requirements(
  function : @vcode.Function[X64Inst],
  features : X64Features,
) -> Unit raise TargetVCodeVerifyError {
  for index in 0..<function.instruction_count() {
    let instruction = function.instruction_at(index).unwrap()
    match function.instruction(instruction).unwrap() {
      IntShiftVariableBmi2(_, _) =>
        if !features.bmi2 {
          raise InvalidInstruction(
            instruction~,
            message="x64 BMI2 variable shift requires features.bmi2",
          )
        }
      FloatTernary(_, _) | VectorFloatTernary(_, _) =>
        if !(features.fma && features.avx) {
          raise InvalidInstruction(
            instruction~,
            message="x64 fused multiply-add requires features.fma and features.avx",
          )
        }
      _ => ()
    }
  }
}

///|
fn abi_materialization(inst : X64Inst) -> @vcode.AbiMaterialization {
  match inst {
    StackSwitchCall(_, _, signature)
    | PlatformCall(_, signature)
    | ReturnsTwicePlatformCall(_, signature) => PlatformResults(signature)
    InternalCall(_, signature, plan) | InternalCallIndirect(signature, plan) =>
      InternalResults(signature, plan)
    TailCallDirect(_, signature, plan) if plan.result_area_size > 0 =>
      ForwardResultArea(signature.params.length(), indirect=false)
    TailCallIndirect(signature, plan) if plan.result_area_size > 0 =>
      ForwardResultArea(signature.params.length() + 1, indirect=true)
    IncomingResultArea(_) => ReceiveResultArea
    IncomingCallResult(ty, reg) => ReceiveRegisterResult(ty, reg)
    IncomingCallAreaResult(ty, offset) => ReceiveAreaResult(ty, offset)
    OutgoingReg(ty, _) => ReturnRegisterResult(ty)
    OutgoingAreaResult(ty, _) => ReturnAreaResult(ty)
    Return => Return
    _ => Ordinary
  }
}
