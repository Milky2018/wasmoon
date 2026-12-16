///|
pub(all) enum GprEncodingWidth {
  R32
  R64
}

///|
pub(all) enum GprRegisterOp {
  Add
  Sub
  Sbb
  And
  Or
  Xor
  Imul
  Mov
  Cmp
  Test
}

///|
pub(all) enum GprUnaryOp {
  Not
  Neg
}

///|
pub(all) enum GprImmediateOp {
  Add
  Or
  And
  Sub
  Xor
  Cmp
}

///|
pub(all) enum GprShiftOp {
  Rol
  Shl
  Shr
  Sar
  Ror
}

///|
#derive(Eq, Debug)
pub(all) enum Bmi2ShiftOp {
  Shlx
  Sarx
  Shrx
}

///|
fn CodeBuffer::emit_gpr_rex(
  self : CodeBuffer,
  width : GprEncodingWidth,
  reg : Int32,
  rm : Int32,
) -> Unit {
  let r = (reg >> 3) & 1
  let b = (rm >> 3) & 1
  match width {
    R64 => emit_rex_w(self, r, b)
    R32 => if r != 0 || b != 0 { emit_rex(self, r, b) }
  }
}

///|
pub fn CodeBuffer::x86_emit_gpr(
  self : CodeBuffer,
  operation : GprRegisterOp,
  width : GprEncodingWidth,
  left : Int32,
  right : Int32,
) -> Unit {
  let (opcode, reg, rm) = match operation {
    Add => (0x01, right, left)
    Sub => (0x29, right, left)
    Sbb => (0x19, right, left)
    And => (0x21, right, left)
    Or => (0x09, right, left)
    Xor => (0x31, right, left)
    Mov => (0x89, right, left)
    Cmp => (0x39, right, left)
    Test => (0x85, right, left)
    // IMUL writes the ModRM reg operand and uses the escaped opcode map.
    Imul => (0xAF, left, right)
  }
  self.emit_gpr_rex(width, reg, rm)
  if operation is Imul {
    self.emit_byte(0x0F)
  }
  self.emit_byte(opcode)
  emit_modrm(self, 3, reg, rm)
}

///|
fn CodeBuffer::emit_gpr_group(
  self : CodeBuffer,
  width : GprEncodingWidth,
  opcode : Int32,
  extension : Int32,
  operand : Int32,
) -> Unit {
  self.emit_gpr_rex(width, 0, operand)
  self.emit_byte(opcode)
  emit_modrm(self, 3, extension, operand)
}

///|
pub fn CodeBuffer::x86_emit_gpr_unary(
  self : CodeBuffer,
  operation : GprUnaryOp,
  width : GprEncodingWidth,
  operand : Int32,
) -> Unit {
  let extension = match operation {
    Not => 2
    Neg => 3
  }
  self.emit_gpr_group(width, 0xF7, extension, operand)
}

///|
pub fn CodeBuffer::x86_emit_bswap(
  self : CodeBuffer,
  width : GprEncodingWidth,
  operand : Int32,
) -> Unit {
  validate_reg_idx_0_15("bswap.reg", operand)
  self.emit_gpr_rex(width, 0, operand)
  self.emit_byte(0x0F)
  self.emit_byte(0xC8 + (operand & 7))
}

///|
fn GprImmediateOp::extension(self : GprImmediateOp) -> Int32 {
  match self {
    Add => 0
    Or => 1
    And => 4
    Sub => 5
    Xor => 6
    Cmp => 7
  }
}

///|
pub fn CodeBuffer::x86_emit_gpr_imm(
  self : CodeBuffer,
  operation : GprImmediateOp,
  width : GprEncodingWidth,
  operand : Int32,
  imm : Int32,
) -> Unit {
  if imm >= -128 && imm <= 127 {
    self.emit_gpr_group(width, 0x83, operation.extension(), operand)
    self.emit_byte(imm & 255)
  } else {
    self.emit_gpr_group(width, 0x81, operation.extension(), operand)
    emit_u32_le(self, imm)
  }
}

///|
/// Emit `test r32, imm32` or `test r64, imm32` (sign-extended to 64 bits).
pub fn CodeBuffer::x86_emit_test_imm(
  self : CodeBuffer,
  width : GprEncodingWidth,
  operand : Int32,
  imm : Int32,
) -> Unit {
  self.emit_gpr_group(width, 0xF7, 0, operand)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_imul_imm(
  self : CodeBuffer,
  width : GprEncodingWidth,
  dst : Int32,
  src : Int32,
  imm : Int32,
) -> Unit {
  self.emit_gpr_rex(width, dst, src)
  if imm >= -128 && imm <= 127 {
    self.emit_byte(0x6B)
    emit_modrm(self, 3, dst, src)
    self.emit_byte(imm & 255)
  } else {
    self.emit_byte(0x69)
    emit_modrm(self, 3, dst, src)
    emit_u32_le(self, imm)
  }
}

///|
pub fn CodeBuffer::x86_emit_mov_r32_imm32(
  self : CodeBuffer,
  dst : Int32,
  imm : Int32,
) -> Unit {
  let b = (dst >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xB8 + (dst & 7))
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_mov_r64_imm32_sext(
  self : CodeBuffer,
  dst : Int32,
  imm : Int32,
) -> Unit {
  self.emit_gpr_group(R64, 0xC7, 0, dst)
  emit_u32_le(self, imm)
}

///|
fn GprShiftOp::extension(self : GprShiftOp) -> Int32 {
  match self {
    Rol => 0
    Ror => 1
    Shl => 4
    Shr => 5
    Sar => 7
  }
}

///|
pub fn CodeBuffer::x86_emit_gpr_shift_cl(
  self : CodeBuffer,
  operation : GprShiftOp,
  width : GprEncodingWidth,
  operand : Int32,
) -> Unit {
  self.emit_gpr_group(width, 0xD3, operation.extension(), operand)
}

///|
/// BMI1 `andn dst, inverted_src, src`: `dst = (~inverted_src) & src`.
pub fn CodeBuffer::x86_emit_andn(
  self : CodeBuffer,
  width : GprEncodingWidth,
  dst : Int32,
  inverted_src : Int32,
  src : Int32,
) -> Unit {
  validate_reg_idx_0_15("andn.dst", dst)
  validate_reg_idx_0_15("andn.inv", inverted_src)
  validate_reg_idx_0_15("andn.src", src)
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  let w = if width is R64 { 0x80 } else { 0 }
  self.emit_byte(0xC4)
  self.emit_byte(((r ^ 1) << 7) | 0x40 | ((b ^ 1) << 5) | 0x02)
  self.emit_byte(w | (((inverted_src & 15) ^ 15) << 3))
  self.emit_byte(0xF2)
  emit_modrm(self, 3, dst, src)
}

///|
/// BMI2 `rorx dst, src, imm8`: non-destructive rotate right without flag writes.
pub fn CodeBuffer::x86_emit_rorx_imm8(
  self : CodeBuffer,
  width : GprEncodingWidth,
  dst : Int32,
  src : Int32,
  imm8 : Int32,
) -> Unit {
  validate_reg_idx_0_15("rorx.dst", dst)
  validate_reg_idx_0_15("rorx.src", src)
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  let w = if width is R64 { 0x80 } else { 0 }
  self.emit_byte(0xC4)
  self.emit_byte(((r ^ 1) << 7) | 0x40 | ((b ^ 1) << 5) | 0x03)
  self.emit_byte(w | (0x0F << 3) | 0x03)
  self.emit_byte(0xF0)
  emit_modrm(self, 3, dst, src)
  self.emit_byte(imm8 & 0xFF)
}

///|
/// BMI2 `shlx` / `sarx` / `shrx dst, src, count`: non-destructive shift without
/// requiring `RCX` or modifying flags.
pub fn CodeBuffer::x86_emit_shiftx(
  self : CodeBuffer,
  operation : Bmi2ShiftOp,
  width : GprEncodingWidth,
  dst : Int32,
  src : Int32,
  count : Int32,
) -> Unit {
  validate_reg_idx_0_15("shiftx.dst", dst)
  validate_reg_idx_0_15("shiftx.src", src)
  validate_reg_idx_0_15("shiftx.count", count)
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  let w = if width is R64 { 0x80 } else { 0 }
  let pp = match operation {
    Shlx => 0x01
    Sarx => 0x02
    Shrx => 0x03
  }
  self.emit_byte(0xC4)
  self.emit_byte(((r ^ 1) << 7) | 0x40 | ((b ^ 1) << 5) | 0x02)
  self.emit_byte(w | (((count & 15) ^ 15) << 3) | pp)
  self.emit_byte(0xF7)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_gpr_shift_imm8(
  self : CodeBuffer,
  operation : GprShiftOp,
  width : GprEncodingWidth,
  operand : Int32,
  amount : Int32,
) -> Unit {
  self.emit_gpr_group(width, 0xC1, operation.extension(), operand)
  self.emit_byte(amount & 255)
}
