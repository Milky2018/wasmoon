///|
/// `nop`, which fills the reserved slot when the short form suffices.
pub const AARCH64_NOP : UInt32 = 0xD503201FU

///|
/// `b` with an empty imm26 field.
pub const AARCH64_BRANCH : UInt32 = 0x14000000U

///|
/// `ret` (`ret x30`).
pub const AARCH64_RET : UInt32 = 0xD65F03C0U

///|
pub(all) enum MoveWideOp {
  Movz
  Movn
  Movk
}

///|
pub fn encode_move_wide(
  width : GprWidth,
  op : MoveWideOp,
  rd : Int32,
  halfword : Int32,
  imm16 : UInt32,
) -> UInt32 {
  let base = match op {
    Movz => 0x52800000U
    Movn => 0x12800000U
    Movk => 0x72800000U
  }
  let (sf, hw_mask) = match width {
    W32 => (0U, 1U)
    W64 => (0x80000000U, 3U)
  }
  base |
  sf |
  ((halfword.reinterpret_as_uint() & hw_mask) << 21) |
  ((imm16 & 0xffffU) << 5) |
  (rd.reinterpret_as_uint() & 31U)
}

///|
/// LDR Xt, [Xn, Xm, LSL #3].
pub fn encode_load_scaled_x(rt : Int32, rn : Int32, rm : Int32) -> UInt32 {
  0xf8607800U |
  ((rm.reinterpret_as_uint() & 31U) << 16) |
  ((rn.reinterpret_as_uint() & 31U) << 5) |
  (rt.reinterpret_as_uint() & 31U)
}

///|
/// Byte scale of an unsigned-offset `LDR`/`STR` immediate (`4`, `8`, or `16`).
pub fn unsigned_offset_scale(class_ : UnsignedOffsetClass) -> Int32 {
  match class_ {
    Gpr32 | Simd32 => 4
    Gpr64 | Simd64 => 8
    Simd128 => 16
  }
}

///|
/// Encode `LDR`/`STR` with a non-negative scaled unsigned byte offset
/// (`[Xn|SP, #byte_offset]`), returning `None` when `rt` or `rn` is outside
/// `0..=31`, `byte_offset` is negative, unaligned for `class_`, or exceeds
/// `4095 * scale`.
pub fn encode_unsigned_offset_mem(
  class_ : UnsignedOffsetClass,
  rt : Int32,
  rn : Int32,
  byte_offset : Int32,
  load~ : Bool = false,
) -> UInt32? {
  if rt < 0 || rt > 31 || rn < 0 || rn > 31 {
    return None
  }
  let scale = unsigned_offset_scale(class_)
  if byte_offset < 0 || byte_offset % scale != 0 {
    return None
  }
  let scaled = byte_offset / scale
  if scaled > 4095 {
    return None
  }
  let base = match (class_, load) {
    (Gpr32, false) => 0xb9000000U
    (Gpr32, true) => 0xb9400000U
    (Gpr64, false) => 0xf9000000U
    (Gpr64, true) => 0xf9400000U
    (Simd32, false) => 0xbd000000U
    (Simd32, true) => 0xbd400000U
    (Simd64, false) => 0xfd000000U
    (Simd64, true) => 0xfd400000U
    (Simd128, false) => 0x3d800000U
    (Simd128, true) => 0x3dc00000U
  }
  Some(
    base |
    (scaled.reinterpret_as_uint() << 10) |
    (rn.reinterpret_as_uint() << 5) |
    rt.reinterpret_as_uint(),
  )
}

///|
pub fn encode_register_branch(rn : Int32, link~ : Bool = false) -> UInt32 {
  let base = if link { 0xd63f0000U } else { 0xd61f0000U }
  base | ((rn.reinterpret_as_uint() & 31U) << 5)
}

///|
/// Maximum byte span allowed for non-fixup fixed-length instruction skips.
pub const FIXED_SPAN_LIMIT : Int32 = 64

///|
#derive(Eq, Debug)
pub suberror AArch64BranchError {
  BranchLabelUnbound(label~ : Int32)
  BranchSpanNotFixed(offset~ : Int32)
  BranchOutOfRange(offset~ : Int32, bits~ : Int32)
  InvalidBranchWidth(bits~ : Int32)
}

///|
pub impl Show for AArch64BranchError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
priv struct LabelBranchFixup {
  offset : Int32
  label : Int32
  bits : Int32
  base : UInt32
  wide : Bool
}

///|
/// AArch64 32-bit word assembler with local labels and optional two-word
/// conditional branch relaxation (`imm19` inverted over `imm26` `b`).
struct CodeBuffer {
  code : Array[Byte]
  fixups : Array[LabelBranchFixup]
  labels : Array[Int32]
  long_branches : Bool
}

///|
pub fn CodeBuffer::CodeBuffer(
  long_branches~ : Bool = false,
  code~ : Array[Byte] = [],
) -> CodeBuffer {
  { code, fixups: [], labels: [], long_branches, }
}

///|
pub fn CodeBuffer::new(long_branches~ : Bool = false) -> CodeBuffer {
  CodeBuffer(long_branches~)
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
pub fn CodeBuffer::emit_word(self : CodeBuffer, word : UInt32) -> Unit {
  self.code.push((word & 0xFFU).to_byte())
  self.code.push(((word >> 8) & 0xFFU).to_byte())
  self.code.push(((word >> 16) & 0xFFU).to_byte())
  self.code.push(((word >> 24) & 0xFFU).to_byte())
}

///|
pub fn CodeBuffer::read_word(self : CodeBuffer, offset : Int32) -> UInt32 {
  self.code[offset].to_uint() |
  (self.code[offset + 1].to_uint() << 8) |
  (self.code[offset + 2].to_uint() << 16) |
  (self.code[offset + 3].to_uint() << 24)
}

///|
pub fn CodeBuffer::patch_word(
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
pub fn CodeBuffer::new_label(self : CodeBuffer) -> Int32 {
  self.labels.push(-1)
  self.labels.length() - 1
}

///|
pub fn CodeBuffer::bind_label(self : CodeBuffer, label : Int32) -> Unit {
  self.labels[label] = self.position()
}

///|
pub fn CodeBuffer::label_offset(self : CodeBuffer, label : Int32) -> Int32 {
  self.labels[label]
}

///|
pub fn CodeBuffer::emit_label_branch(
  self : CodeBuffer,
  label : Int32,
  bits : Int32,
  base : UInt32,
) -> Unit {
  let offset = self.position()
  self.emit_word(base)
  let wide = bits == 19 && self.long_branches
  if wide {
    self.emit_word(AARCH64_NOP)
  }
  self.fixups.push({ offset, label, bits, base, wide, })
}

///|
/// Flip an `imm19` conditional branch (`b.cond`, `cbz`, `cbnz`) to its inverse.
pub fn invert_conditional_branch(word : UInt32) -> UInt32? {
  if (word & 0xFF000000U) == 0x54000000U {
    Some(word ^ 1U)
  } else if (word & 0x7E000000U) == 0x34000000U {
    Some(word ^ 0x01000000U)
  } else {
    None
  }
}

///|
pub fn branch_reaches(offset : Int32, target : Int32, bits : Int32) -> Bool {
  if !(bits is (14 | 19 | 26)) {
    return false
  }
  let delta = target - offset
  if delta % 4 != 0 {
    return false
  }
  let words = delta / 4
  words >= -(1 << (bits - 1)) && words <= (1 << (bits - 1)) - 1
}

///|
pub fn encode_relative_branch_word(
  original : UInt32,
  offset : Int32,
  target : Int32,
  bits : Int32,
) -> UInt32 raise AArch64BranchError {
  let (mask, shift) = match bits {
    14 => (0x3FFFU, 5)
    19 => (0x7FFFFU, 5)
    26 => (0x03FFFFFFU, 0)
    _ => raise InvalidBranchWidth(bits~)
  }
  if !branch_reaches(offset, target, bits) {
    raise BranchOutOfRange(offset=target - offset, bits~)
  }
  let words = (target - offset) / 4
  let base = original & (mask << shift).lnot()
  base | ((words.reinterpret_as_uint() & mask) << shift)
}

///|
pub fn encode_wide_conditional_branch_words(
  original : UInt32,
  offset : Int32,
  target : Int32,
) -> (UInt32, UInt32) raise AArch64BranchError {
  if branch_reaches(offset, target, 19) {
    return (
      encode_relative_branch_word(original, offset, target, 19),
      AARCH64_NOP,
    )
  }
  guard invert_conditional_branch(original) is Some(inverted) else {
    raise BranchOutOfRange(offset=target - offset, bits=19)
  }
  (
    encode_relative_branch_word(inverted, offset, offset + 8, 19),
    encode_relative_branch_word(AARCH64_BRANCH, offset + 4, target, 26),
  )
}

///|
pub fn patch_relative_branch(
  buffer : CodeBuffer,
  offset : Int32,
  target : Int32,
  bits : Int32,
) -> Unit raise AArch64BranchError {
  let patched = encode_relative_branch_word(
    buffer.read_word(offset),
    offset,
    target,
    bits,
  )
  buffer.patch_word(offset, patched)
}

///|
pub fn patch_fixed_span_branch(
  buffer : CodeBuffer,
  offset : Int32,
  target : Int32,
  bits : Int32,
) -> Unit raise AArch64BranchError {
  let delta = target - offset
  if delta > FIXED_SPAN_LIMIT || delta < -FIXED_SPAN_LIMIT {
    raise BranchSpanNotFixed(offset=delta)
  }
  patch_relative_branch(buffer, offset, target, bits)
}

///|
pub fn patch_wide_conditional_branch(
  buffer : CodeBuffer,
  offset : Int32,
  target : Int32,
) -> Unit raise AArch64BranchError {
  let (first, second) = encode_wide_conditional_branch_words(
    buffer.read_word(offset),
    offset,
    target,
  )
  buffer.patch_word(offset, first)
  buffer.patch_word(offset + 4, second)
}

///|
pub fn CodeBuffer::resolve_labels(
  self : CodeBuffer,
) -> Unit raise AArch64BranchError {
  for fixup in self.fixups {
    if self.labels[fixup.label] < 0 {
      raise BranchLabelUnbound(label=fixup.label)
    }
  }
  for fixup in self.fixups {
    let target = self.labels[fixup.label]
    if fixup.wide {
      let (first, second) = encode_wide_conditional_branch_words(
        fixup.base,
        fixup.offset,
        target,
      )
      self.patch_word(fixup.offset, first)
      self.patch_word(fixup.offset + 4, second)
    } else {
      let patched = encode_relative_branch_word(
        fixup.base,
        fixup.offset,
        target,
        fixup.bits,
      )
      self.patch_word(fixup.offset, patched)
    }
  }
}
