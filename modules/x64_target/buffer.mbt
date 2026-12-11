///|
/// Instruction byte buffer for x86-64 machine-code encoding.
struct CodeBuffer {
  code : Array[Byte]
}

///|
pub fn CodeBuffer::CodeBuffer(code : Array[Byte]) -> CodeBuffer {
  { code, }
}

///|
pub fn CodeBuffer::new() -> CodeBuffer {
  { code: [], }
}

///|
pub fn CodeBuffer::code(self : CodeBuffer) -> Array[Byte] {
  self.code.copy()
}

///|
pub fn CodeBuffer::position(self : CodeBuffer) -> Int32 {
  self.code.length()
}

///|
pub fn CodeBuffer::emit_byte(self : CodeBuffer, byte : Int32) -> Unit {
  self.code.push((byte & 0xFF).to_byte())
}

///|
pub fn CodeBuffer::patch_u32(
  self : CodeBuffer,
  offset : Int32,
  word : UInt32,
) -> Unit {
  self.code[offset] = (word & 0xFFU).to_byte()
  self.code[offset + 1] = ((word >> 8) & 0xFFU).to_byte()
  self.code[offset + 2] = ((word >> 16) & 0xFFU).to_byte()
  self.code[offset + 3] = ((word >> 24) & 0xFFU).to_byte()
}

///|
pub fn CodeBuffer::patch_rel32(
  self : CodeBuffer,
  displacement_offset : Int32,
  next_instruction_offset : Int32,
  target_offset : Int32,
) -> Bool {
  let delta = target_offset.to_int64() - next_instruction_offset.to_int64()
  if delta < -0x80000000L || delta > 0x7FFFFFFFL {
    return false
  }
  self.patch_u32(displacement_offset, delta.to_int().reinterpret_as_uint())
  true
}
