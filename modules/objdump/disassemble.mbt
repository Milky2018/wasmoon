///|
#derive(Eq, Debug)
pub(all) enum Architecture {
  AArch64
  X64
}

///|
pub extend Architecture with Debug::{to_repr}

///|
pub extend Architecture with Eq::{not_equal, equal}

///|
/// A run of little-endian data elements embedded between instructions.
/// Offsets and lengths are in bytes. Each element occupies 2, 4 or 8 bytes.
#derive(Debug)
pub(all) struct InlineData {
  offset : Int32
  length : Int32
  width : Int32
}

///|
/// Locate the first overlapping, out-of-bounds or partial data element.
pub fn invalid_inline_data(
  code_size : Int32,
  regions : ArrayView[InlineData],
) -> Int32? {
  let mut end = 0
  for index, region in regions {
    if region.offset < end ||
      region.length <= 0 ||
      region.offset > code_size - region.length ||
      !(region.width is (2 | 4 | 8)) ||
      region.length % region.width != 0 {
      return Some(index)
    }
    end = region.offset + region.length
  }
  None
}

///|
#derive(Eq, Debug)
pub(all) suberror DisassemblyError {
  InvalidInlineData(index~ : Int32)
  UnknownInstruction(Architecture, offset~ : Int32)
}

///|
pub impl Show for DisassemblyError with fn output(self, logger) {
  match self {
    InvalidInlineData(index~) =>
      logger.write_string("invalid inline data at index \{index}")
    UnknownInstruction(arch, offset~) =>
      logger.write_string(
        "unknown or incomplete \{Repr(arch)} instruction at 0x\{offset.to_string(radix=16)}",
      )
  }
}

///|
pub extend DisassemblyError with Show::{output, to_string}

///|
/// Decode a raw machine code buffer into byte offsets and assembly text.
/// Branch targets use offsets relative to the start of this buffer.
pub fn disassemble(
  arch : Architecture,
  code : ArrayView[Byte],
  inline_data~ : ArrayView[InlineData] = [],
) -> Array[(Int32, String)] raise DisassemblyError {
  let lines = []
  walk(arch, code, inline_data, (pc, _, text) => lines.push((pc, text)))
  lines
}

///|
/// Format byte offsets, instruction bytes and assembly text, one row per
/// instruction or data element. A nonempty listing ends in a newline.
pub fn dump(
  arch : Architecture,
  code : ArrayView[Byte],
  inline_data~ : ArrayView[InlineData] = [],
) -> String raise DisassemblyError {
  let out = StringBuilder()
  walk(arch, code, inline_data, (pc, size, text) => {
    let bytes = code[pc:pc + size]
      .map(b => b.to_string(radix=16).pad_start(2, '0'))
      .join(" ")
    out.write_string(
      "\{pc.to_string(radix=16).pad_start(4,'0')}  \{bytes.pad_end(23,' ')}  \{text}\n",
    )
  })
  out.to_string()
}

///|
/// Bound every decoder read by the next data region. In particular a
/// variable-length x64 instruction must never consume a trap payload.
fn walk(
  arch : Architecture,
  code : ArrayView[Byte],
  regions : ArrayView[InlineData],
  emit : (Int32, Int32, String) -> Unit,
) -> Unit raise DisassemblyError {
  if invalid_inline_data(code.length(), regions) is Some(index) {
    raise InvalidInlineData(index~)
  }
  let mut pc = 0
  for i in 0..<=regions.length() {
    let end = if i == regions.length() {
      code.length()
    } else {
      regions[i].offset
    }
    while pc < end {
      let instruction = match arch {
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
        raise UnknownInstruction(arch, offset=pc)
      }
      emit(pc, size, text)
      pc += size
    }
    if i < regions.length() {
      let data = regions[i]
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
        emit(pc, data.width, "\{directive} 0x\{value.to_string(radix=16)}")
        pc += data.width
      }
    }
  }
}
