///|
/// Instruction bytes supplied by the enclosing target emitter.
struct CodeBuffer {
  code : Array[Byte]
}

///|
pub fn CodeBuffer::CodeBuffer(code : Array[Byte]) -> CodeBuffer {
  { code, }
}

///|
fn CodeBuffer::emit_byte(self : CodeBuffer, byte : Int32) -> Unit {
  self.code.push((byte & 0xFF).to_byte())
}
