///|
/// Decode emitted bytes at function-relative addresses. Keep embedded data
/// separate so an instruction cannot consume a trap payload or a table entry.
pub fn UnlinkedCodeObject::disassemble(
  self : UnlinkedCodeObject,
) -> Array[(Int32, String)] raise {
  let code = self.code
  let result = []
  let mut pc = 0
  for i in 0..<=self.inline_data.length() {
    let end = if i == self.inline_data.length() {
      code.length()
    } else {
      self.inline_data[i].offset
    }
    while pc < end {
      let instruction = match self.architecture {
        X64 => @x64_target.decode_instruction(code[pc:end], offset=pc)
        AArch64 if end - pc >= 4 => {
          let word = code[pc].to_uint() |
            (code[pc + 1].to_uint() << 8) |
            (code[pc + 2].to_uint() << 16) |
            (code[pc + 3].to_uint() << 24)
          @aarch64_target.decode_instruction(word, offset=pc).map(text => {
            (4, text)
          })
        }
        AArch64 => None
      }
      guard instruction is Some((size, text)) else {
        fail(
          "unknown or incomplete \{Repr(self.architecture)} instruction at 0x\{pc.to_string(radix=16)}",
        )
      }
      result.push((pc, text))
      pc += size
    }
    if i < self.inline_data.length() {
      let data = self.inline_data[i]
      let directive = match data.width {
        2 => ".short"
        4 => ".long"
        _ => ".quad"
      }
      while pc < data.offset + data.length {
        let mut value = 0UL
        for j in 0..<data.width {
          value = value | (code[pc + j].to_uint64() << (j * 8))
        }
        result.push((pc, "\{directive} 0x\{value.to_string(radix=16)}"))
        pc += data.width
      }
    }
  }
  result
}
