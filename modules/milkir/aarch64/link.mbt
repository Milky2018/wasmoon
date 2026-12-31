///|
pub using @hw {
  type AArch64LinkError,
  type AArch64LinkPlan,
  try_patch_branch26,
  relocate_branch26,
  relocate_page21,
  relocate_page_offset12,
  AARCH64_VENEER_SIZE,
}

///|
fn hw_width(width : GprWidth) -> @hw.GprWidth {
  match width {
    W32 => W32
    W64 => W64
  }
}

///|
fn hw_imm_op(operation : AArch64IntBinary) -> @hw.AArch64ImmOp? {
  match operation {
    Add => Some(Add)
    Sub => Some(Sub)
    And => Some(And)
    Orr => Some(Orr)
    Eor => Some(Eor)
    Mul | Sdiv | Udiv => None
  }
}

///|
fn logical_immediate_bits(value : UInt64, width : GprWidth) -> Int32? {
  @hw.logical_immediate_bits(value, hw_width(width))
}

///|
fn add_sub_immediate_shift(bits : UInt64) -> Int32? {
  @hw.add_sub_immediate_shift(bits)
}

///|
fn valid_int_binary_immediate(
  width : GprWidth,
  operation : AArch64IntBinary,
  bits : UInt64,
) -> Bool {
  match hw_imm_op(operation) {
    Some(op) => @hw.valid_imm_binary(hw_width(width), op, bits)
    None => false
  }
}

///|
fn encode_int_binary_immediate(
  width : GprWidth,
  operation : AArch64IntBinary,
  bits : UInt64,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> UInt32 {
  @hw.encode_imm_binary(
    hw_width(width),
    hw_imm_op(operation).unwrap(),
    bits,
    destination.id,
    source.id,
  )
}

///|
pub fn prepare_aarch64_link(
  object : @code_object.UnlinkedCodeObject,
) -> @hw.AArch64LinkPlan[@code_object.RelocationTarget] raise @hw.AArch64LinkError {
  // UnlinkedCodeObject owns a verified snapshot. The target linker still
  // checks the raw relocation records produced by the conversion below.
  if object.architecture() != AArch64 {
    raise InvalidCodeObject(message="expected an AArch64 code object")
  }
  let relocations : Array[@hw.AArch64Reloc[@code_object.RelocationTarget]] = []
  for index, relocation in object.relocations() {
    let kind : @hw.AArch64RelocKind = match relocation.kind {
      Absolute64 => Absolute64
      AArch64Call26 => Call26
      AArch64Jump26 => Jump26
      AArch64Page21 => Page21
      AArch64PageOffset12 => PageOffset12
      X64PcRelative32 => raise UnsupportedRelocation(index~)
    }
    relocations.push(
      AArch64Reloc(
        relocation.offset,
        kind,
        relocation.target,
        addend=relocation.addend,
      ),
    )
  }
  @hw.prepare_aarch64_link(object.code(), relocations)
}

///|
pub type MachineCodeBuffer = @hw.CodeBuffer

///|
pub using @hw {
  type UnsignedOffsetClass,
  encode_move_wide,
  encode_register_branch,
  encode_load_scaled_x,
  encode_unsigned_offset_mem,
  encode_imm_binary,
  AARCH64_RET,
  IP0_REG,
  IP1_REG,
  LR_REG,
  SP_ZR_REG,
}
