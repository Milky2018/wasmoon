///|
#derive(Debug)
pub suberror X64AllocationError {
  InvalidVCode(cause~ : TargetVCodeVerifyError)
  AllocatorFailure(cause~ : @vcode_regalloc.VCodeAllocationError)
  InvalidAllocation(cause~ : @vcode.AllocationVerifyError)
  IllegalRegister(reg~ : @vcode.PhysicalReg)
}

///|
pub impl Show for X64AllocationError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn int_physical(index : Int32) -> @vcode.PhysicalReg {
  PhysicalReg(index, Int)
}

///|
fn fp_physical(index : Int32) -> @vcode.PhysicalReg {
  PhysicalReg(index, FpVector)
}

///|
fn int_transfer_scratch() -> @vcode.PhysicalReg {
  int_physical(15)
}

///|
/// R11 is reserved as FixedOperand-only and never appears in edge parallel moves,
/// so edge transfers can break cycles through R11 without spilling callee-saved R15.
fn int_edge_scratch() -> @vcode.PhysicalReg {
  int_physical(11)
}

///|
fn fp_transfer_scratch() -> @vcode.PhysicalReg {
  fp_physical(13)
}

///|
priv enum AllocationRegisterRole {
  ValueHome
  SpillEdit
  FixedOperand
  SpillEditFixedOperand
  Transfer
  Emitter
  Reserved
}

///|
/// SysV caller-saved homes first, followed by RBX and R12-R14.
let int_value_home_order : Array[Int32] = [0, 1, 2, 6, 7, 8, 9, 3, 12, 13, 14]

///|
fn allocation_register_role(reg : @vcode.PhysicalReg) -> AllocationRegisterRole {
  match reg.class {
    Int =>
      if int_value_home_order.contains(reg.id) {
        ValueHome
      } else if reg.id == 10 {
        SpillEditFixedOperand
      } else if reg.id == 11 {
        FixedOperand
      } else if reg.id == 15 {
        Transfer
      } else {
        Reserved
      }
    Float | Vector | FpVector =>
      if reg.id >= 0 && reg.id < 13 {
        ValueHome
      } else if reg.id == 13 {
        Transfer
      } else if reg.id == 14 {
        SpillEdit
      } else if reg.id == 15 {
        Emitter
      } else {
        Reserved
      }
  }
}

///|
fn AllocationRegisterRole::allows_value_home(
  self : AllocationRegisterRole,
) -> Bool {
  match self {
    ValueHome => true
    SpillEdit
    | FixedOperand
    | SpillEditFixedOperand
    | Transfer
    | Emitter
    | Reserved => false
  }
}

///|
fn AllocationRegisterRole::allows_spill_edit(
  self : AllocationRegisterRole,
) -> Bool {
  match self {
    SpillEdit | SpillEditFixedOperand => true
    _ => false
  }
}

///|
fn AllocationRegisterRole::allows_fixed_operand(
  self : AllocationRegisterRole,
) -> Bool {
  match self {
    FixedOperand | SpillEditFixedOperand => true
    _ => false
  }
}

///|
fn is_allocatable(reg : @vcode.PhysicalReg) -> Bool {
  allocation_register_role(reg).allows_value_home()
}

///|
fn allocatable_physical_regs() -> Array[@vcode.PhysicalReg] {
  let regs : Array[@vcode.PhysicalReg] = []
  for index in int_value_home_order {
    regs.push(int_physical(index))
  }
  for index in 0..<16 {
    let reg = fp_physical(index)
    if allocation_register_role(reg).allows_value_home() {
      regs.push(reg)
    }
  }
  regs
}

///|
fn spill_scratch_regs() -> Array[@vcode.PhysicalReg] {
  let regs : Array[@vcode.PhysicalReg] = []
  for index in 0..<16 {
    let reg = int_physical(index)
    if allocation_register_role(reg).allows_spill_edit() {
      regs.push(reg)
    }
  }
  for index in 0..<16 {
    let reg = fp_physical(index)
    if allocation_register_role(reg).allows_spill_edit() {
      regs.push(reg)
    }
  }
  regs
}

///|
fn fixed_operand_only_regs() -> Array[@vcode.PhysicalReg] {
  let regs : Array[@vcode.PhysicalReg] = []
  for index in 0..<16 {
    let reg = int_physical(index)
    if allocation_register_role(reg) is FixedOperand {
      regs.push(reg)
    }
  }
  regs
}

///|
fn require_legal_value_register(
  reg : @vcode.PhysicalReg,
) -> Unit raise X64AllocationError {
  if !allocation_register_role(reg).allows_value_home() {
    raise IllegalRegister(reg~)
  }
}

///|
fn require_legal_operand_register(
  function : @vcode.Function[X64Inst],
  instruction : @vcode.Instruction,
  operand_index : Int32,
  reg : @vcode.PhysicalReg,
) -> Unit raise X64AllocationError {
  let role = allocation_register_role(reg)
  if role.allows_value_home() {
    return
  }
  let operand = function
    .instruction_operand_at(instruction, operand_index)
    .unwrap()
  if operand.constraint is FixedReg(required) &&
    required == reg &&
    role.allows_fixed_operand() {
    return
  }
  raise IllegalRegister(reg~)
}

///|
fn require_legal_edit_register(
  function : @vcode.Function[X64Inst],
  edit : @vcode.Edit,
  reg : @vcode.PhysicalReg,
  source : Bool,
) -> Unit raise X64AllocationError {
  let role = allocation_register_role(reg)
  if role.allows_value_home() || role.allows_spill_edit() {
    return
  }
  if role.allows_fixed_operand() && edit.point is Some(point) {
    let required_role = match (point.placement(), source) {
      (Before, false) => Some(@vcode.OperandRole::Use)
      (After, true) => Some(Def)
      _ => None
    }
    if required_role is Some(role) {
      let instruction = point.instruction()
      let edit_value = match edit.kind {
        Spill(value~, ..)
        | Reload(value~, ..)
        | Move(value~, ..)
        | EdgeMove(value~, ..) => value
      }
      for operand in function.instruction_operands(instruction) {
        if operand.value == edit_value &&
          operand.role == role &&
          operand.constraint == FixedReg(reg) {
          return
        }
      }
    }
  }
  raise IllegalRegister(reg~)
}

///|
pub fn verify_allocation(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
) -> Unit raise X64AllocationError {
  verify_vcode(function) catch {
    error => raise InvalidVCode(cause=error)
  }
  @vcode.verify_allocated(function, allocation) catch {
    error => raise InvalidAllocation(cause=error)
  }
  verify_target_allocation(function, allocation)
}

///|
fn verify_target_allocation(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
) -> Unit raise X64AllocationError {
  for index in 0..<function.value_count() {
    let location = allocation.allocated_value_location_at(index).unwrap()
    if location.is_register() {
      require_legal_value_register(location.register_unchecked())
    }
  }
  for instruction_index in 0..<function.instruction_count() {
    let instruction = function.instruction_at(instruction_index).unwrap()
    for operand_index in 0..<function.instruction_operand_count(instruction) {
      let location = allocation
        .allocated_operand_location_at(instruction_index, operand_index)
        .unwrap()
      if location.is_register() {
        require_legal_operand_register(
          function,
          instruction,
          operand_index,
          location.register_unchecked(),
        )
      }
    }
  }
  for edit in allocation.edits() {
    match edit.kind {
      Spill(reg~, ..) => require_legal_edit_register(function, edit, reg, true)
      Reload(reg~, ..) =>
        require_legal_edit_register(function, edit, reg, false)
      Move(from~, to~, ..) => {
        require_legal_edit_register(function, edit, from, true)
        require_legal_edit_register(function, edit, to, false)
      }
      EdgeMove(from~, to~, ..) => {
        if from is Register(reg) {
          require_legal_edit_register(function, edit, reg, true)
        }
        if to is Register(reg) {
          require_legal_edit_register(function, edit, reg, false)
        }
      }
    }
  }
}

///|
fn x64_reusable_inputs(features : X64Features, inst : X64Inst) -> Int32 {
  match inst {
    Move(_)
    | CarrierMove(_, _)
    | Convert(WrapI64ToI32 | ZeroExtendKnownI32)
    | IntUnary(_, Mvn | Neg | Rev)
    | FloatUnary(_, Negate | Absolute)
    | VectorReplaceLane(_, _)
    | VectorBitwise(Not)
    | VectorRelaxedTruncSigned(_) => 1
    VectorBitwise(BitSelect) | VectorRelaxedLaneSelect(_) =>
      if features.avx {
        0
      } else {
        1
      }
    Select(I32 | I64 | Ptr64 | GcRef64)
    | CompareSelectImmediate(_, _, _, _)
    | TestSelectImmediate(_, _, _, _) => 6
    CompareSelect(_, _, _) | TestSelect(_, _, _) => 12
    IntShiftImmediate(_, Lsl | Asr | Lsr, amount) =>
      if amount > 0 {
        1
      } else {
        0
      }
    IntShiftImmediate(_, Ror | Rol, amount) =>
      if amount > 0 && !features.bmi2 {
        1
      } else {
        0
      }
    IntBinaryImmediate(width, And, bits) =>
      if (width == W64 && bits == 0xFFFFFFFFUL) ||
        bits == 0xFFUL ||
        bits == 0xFFFFUL {
        0
      } else {
        1
      }
    IntBinaryImmediate(_, Orr | Eor, _) => 1
    IntBinary(_, Sub | Ror | Rol) => 1
    IntBinary(_, Lsl | Asr | Lsr) => if features.bmi2 { 0 } else { 1 }
    IntBinary(_, Mul | And | Orr | Eor) => 3
    FloatBinary(_, CopySign) => 2
    FloatBinary(_, Add | Sub | Mul | Div) => if features.avx { 0 } else { 1 }
    VectorBitwise(And | Or | Xor)
    | VectorRelaxedQ15MulrSigned
    | VectorIntCompare(_, Equal | NotEqual) => if features.avx { 0 } else { 3 }
    VectorFloatBinary(_, PseudoMin | PseudoMax) =>
      if features.avx {
        0
      } else {
        2
      }
    VectorFloatBinary(_, Min | Max)
    | VectorIntBinary(I64x2, Mul | Min(_) | Max(_)) => 0
    VectorIntBinary(
      _,
      Add
      | AverageUnsigned
      | SaturatingAdd(_)
      | Dot16To32Signed
      | Q15MultiplyRoundedSaturating,
    )
    | VectorIntBinary(I8x16 | I16x8 | I32x4, Mul)
    | VectorIntBinary(I8x16 | I16x8 | I32x4, Min(_) | Max(_)) =>
      if features.avx {
        0
      } else {
        3
      }
    VectorSwizzle
    | VectorFloatBinary(_, Add | Sub | Mul | Div)
    | VectorIntBinary(_, _) => if features.avx { 0 } else { 1 }
    VectorIntShift(_, _) => 1
    VectorIntShiftImmediate(_, _, amount) =>
      if amount == 0 || !features.avx {
        1
      } else {
        0
      }
    _ => 0
  }
}

///|
fn allocate_verified(
  function : @vcode.Function[X64Inst],
  on_phase~ : ((String?) -> Unit)? = None,
  on_statistics~ : ((@vcode.RegallocLoopStatistics) -> Unit)? = None,
  verify_allocation~ : Bool = true,
  features~ : X64Features = X64Features::baseline(),
  allocation_session~ : @vcode_regalloc.AllocationSession = AllocationSession(),
  allocation_environment~ : @vcode_regalloc.VCodeAllocationEnvironment = @vcode_regalloc.VCodeAllocationEnvironment(
    allocatable_physical_regs(),
    spill_scratch_regs(),
  ).with_fixed_operand_regs(fixed_operand_only_regs()),
) -> @vcode.Allocation raise X64AllocationError {
  let allocation = allocation_session.allocate_selected_vcode(
    function,
    allocation_environment,
    on_phase~,
    on_statistics~,
    verify=verify_allocation,
    returns_twice=inst => inst is ReturnsTwicePlatformCall(_, _),
    reads_value_homes=is_function_output,
    reusable_inputs=inst => x64_reusable_inputs(features, inst),
  ) catch {
    error => raise AllocatorFailure(cause=error)
  }
  if verify_allocation {
    verify_target_allocation(function, allocation)
  }
  allocation
}

///|
pub fn allocate(
  function : @vcode.Function[X64Inst],
) -> @vcode.Allocation raise X64AllocationError {
  verify_vcode(function) catch {
    error => raise InvalidVCode(cause=error)
  }
  allocate_verified(function)
}
