///|
#derive(Eq, Debug)
pub(all) enum GprWidth {
  W32
  W64
}

///|
pub impl Show for GprWidth with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub(all) enum AArch64ImmOp {
  Add
  Sub
  And
  Orr
  Eor
}

///|
pub impl Show for AArch64ImmOp with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub(all) enum AArch64Shift {
  Lsl
  Lsr
  Asr
  Ror
}

///|
pub impl Show for AArch64Shift with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub(all) enum AArch64Condition {
  Eq
  Ne
  Hs
  Lo
  Hi
  Ls
  Ge
  Lt
  Gt
  Le
}

///|
pub impl Show for AArch64Condition with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub fn condition_code(condition : AArch64Condition) -> UInt32 {
  match condition {
    Eq => 0x0U
    Ne => 0x1U
    Hs => 0x2U
    Lo => 0x3U
    Hi => 0x8U
    Ls => 0x9U
    Ge => 0xAU
    Lt => 0xBU
    Gt => 0xCU
    Le => 0xDU
  }
}

///|
#derive(Eq, Debug)
pub(all) enum UnsignedOffsetClass {
  Gpr32
  Gpr64
  Simd32
  Simd64
  Simd128
}

///|
pub impl Show for UnsignedOffsetClass with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub fn encode_three_register(
  base : UInt32,
  destination : Int32,
  left : Int32,
  right : Int32,
) -> UInt32 {
  let rd = (destination & 31).reinterpret_as_uint()
  let rn = (left & 31).reinterpret_as_uint()
  let rm = (right & 31).reinterpret_as_uint()
  base | (rm << 16) | (rn << 5) | rd
}
