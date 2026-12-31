///|
#derive(Eq, Debug)
pub(all) enum AArch64RelocKind {
  Absolute64
  Call26
  Jump26
  Page21
  PageOffset12
}

///|
pub impl Show for AArch64RelocKind with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub(all) struct AArch64Reloc[Target] {
  offset : Int32
  kind : AArch64RelocKind
  target : Target
  addend : Int64
}

///|
pub fn[Target] AArch64Reloc::AArch64Reloc(
  offset : Int32,
  kind : AArch64RelocKind,
  target : Target,
  addend~ : Int64 = 0L,
) -> AArch64Reloc[Target] {
  { offset, kind, target, addend, }
}

///|
#derive(Eq, Debug)
pub(all) suberror AArch64LinkError {
  InvalidCodeObject(message~ : String)
  InvalidCodeBase(address~ : Int64)
  UnresolvedRelocation(index~ : Int32)
  RelocationOutOfRange(index~ : Int32)
  UnsupportedRelocation(index~ : Int32)
}

///|
pub impl Show for AArch64LinkError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub extend AArch64LinkError with Show::{to_string, output}

///|
pub extend AArch64LinkError with Debug::{to_repr}

///|
pub extend AArch64LinkError with Eq::{not_equal, equal}

///|
pub extend AArch64LinkPlan with Debug::{to_repr}

///|
#derive(Debug)
struct AArch64LinkPlan[Target] {
  code : Array[Byte]
  relocations : Array[AArch64Reloc[Target]]
  veneer_offsets : Array[Int32]
}

///|
pub fn[Target] AArch64LinkPlan::code(
  self : AArch64LinkPlan[Target],
) -> Array[Byte] {
  self.code.copy()
}

///|
pub fn[Target] AArch64LinkPlan::veneer_offsets(
  self : AArch64LinkPlan[Target],
) -> Array[Int32] {
  self.veneer_offsets.copy()
}

///|
pub const AARCH64_VENEER_SIZE = 16

///|
// ldr x16, #8 followed by br x16.
const BRANCH_VENEER = 0xd61f020058000050UL

///|
fn append_branch_veneer(code : Array[Byte]) -> Int32 {
  let offset = code.length()
  for i in 0..<AARCH64_VENEER_SIZE {
    code.push(
      if i < 8 {
        (BRANCH_VENEER >> (8 * i)).to_byte()
      } else {
        b'\x00'
      },
    )
  }
  offset
}

///|
pub fn[Target : Eq] prepare_aarch64_link(
  code : Array[Byte],
  relocations : Array[AArch64Reloc[Target]],
) -> AArch64LinkPlan[Target] raise AArch64LinkError {
  if code.length() % 4 != 0 {
    raise InvalidCodeObject(
      message="AArch64 code size \{code.length()} must be 4-byte aligned",
    )
  }
  let code = code.copy()
  // Emission normally appends relocations in strictly increasing order.
  // Start tracking offsets only when that ordering breaks.
  let mut seen_offsets : Map[Int32, Unit]? = None
  let mut previous = -1
  for index, relocation in relocations {
    let width = match relocation.kind {
      Absolute64 => 8
      Call26 | Jump26 | Page21 | PageOffset12 => 4
    }
    if relocation.offset < 0 || relocation.offset > code.length() - width {
      raise InvalidCodeObject(
        message="relocation at \{relocation.offset} exceeds code size \{code.length()}",
      )
    }
    if width == 4 && relocation.offset % 4 != 0 {
      raise InvalidCodeObject(
        message="AArch64 instruction relocation at \{relocation.offset} must be 4-byte aligned",
      )
    }
    if relocation.offset <= previous && seen_offsets is None {
      let offsets = Map([])
      for earlier in relocations[:index] {
        offsets[earlier.offset] = ()
      }
      seen_offsets = Some(offsets)
    }
    if seen_offsets is Some(offsets) {
      if offsets.contains(relocation.offset) {
        raise InvalidCodeObject(
          message="duplicate relocation offset \{relocation.offset}",
        )
      }
      offsets[relocation.offset] = ()
    }
    previous = relocation.offset
    if relocation.kind is Call26 &&
      (read_word(code, relocation.offset) & 0xFC000000U) != 0x94000000U {
      raise InvalidCodeObject(
        message="Call26 relocation at \{relocation.offset} requires a BL instruction",
      )
    }
    if relocation.kind is Jump26 &&
      (read_word(code, relocation.offset) & 0xFC000000U) != 0x14000000U {
      raise InvalidCodeObject(
        message="Jump26 relocation at \{relocation.offset} requires a B instruction",
      )
    }
  }
  let relocations = relocations.copy()
  let veneer_offsets = Array::make(relocations.length(), -1)
  let veneer_targets : Array[Target] = []
  let veneer_addends : Array[Int64] = []
  let veneers : Array[Int32] = []
  for index, relocation in relocations {
    if relocation.kind is Call26 || relocation.kind is Jump26 {
      let veneer = for target_index, target in veneer_targets {
        if target == relocation.target &&
          veneer_addends[target_index] == relocation.addend {
          break veneers[target_index]
        }
      } nobreak {
        let veneer = append_branch_veneer(code)
        veneer_targets.push(relocation.target)
        veneer_addends.push(relocation.addend)
        veneers.push(veneer)
        veneer
      }
      veneer_offsets[index] = veneer
    }
  }
  { code, relocations, veneer_offsets, }
}

///|
fn read_word(code : Array[Byte], offset : Int32) -> UInt32 {
  code[offset].to_uint() |
  (code[offset + 1].to_uint() << 8) |
  (code[offset + 2].to_uint() << 16) |
  (code[offset + 3].to_uint() << 24)
}

///|
fn write_word(code : Array[Byte], offset : Int32, word : UInt32) -> Unit {
  code[offset] = (word & 0xFFU).to_byte()
  code[offset + 1] = ((word >> 8) & 0xFFU).to_byte()
  code[offset + 2] = ((word >> 16) & 0xFFU).to_byte()
  code[offset + 3] = ((word >> 24) & 0xFFU).to_byte()
}

///|
fn fits_branch26(delta : Int64) -> Bool {
  delta % 4L == 0L && delta >= -0x8000000L && delta < 0x8000000L
}

///|
fn branch_word(word : UInt32, delta : Int64) -> UInt32 {
  (word & 0xFC000000U) |
  ((delta / 4L).to_int() & 0x3FFFFFF).reinterpret_as_uint()
}

///|
/// Patch a B or BL in place when its byte displacement fits imm26.
pub fn try_patch_branch26(
  code : Array[Byte],
  offset : Int32,
  delta : Int64,
) -> Bool {
  if offset < 0 ||
    offset > code.length() - 4 ||
    offset % 4 != 0 ||
    !fits_branch26(delta) {
    return false
  }
  write_word(code, offset, branch_word(read_word(code, offset), delta))
  true
}

///|
pub fn relocate_page21(word : UInt32, pc : Int64, target : Int64) -> UInt32? {
  let delta = (target >> 12) - (pc >> 12)
  if delta < -0x100000L || delta > 0xFFFFFL {
    return None
  }
  let bits = delta.to_int() & 0x1FFFFF
  let immlo = bits & 0x3
  let immhi = (bits >> 2) & 0x7FFFF
  Some(
    (word & 0x9F00001FU) |
    (immlo << 29).reinterpret_as_uint() |
    (immhi << 5).reinterpret_as_uint(),
  )
}

///|
pub fn relocate_page_offset12(word : UInt32, target : Int64) -> UInt32 {
  let immediate = (target.reinterpret_as_uint64() & 0xFFFUL).to_int()
  (word & 0xFFC003FFU) | (immediate << 10).reinterpret_as_uint()
}

///|
/// Emit little-endian writes for a verified branch and its reserved veneer.
pub fn relocate_branch26(
  base : Int64,
  offset : Int32,
  word : UInt32,
  target : Int64,
  veneer : Int32,
  write : (Int32, Int64, Int32) -> Unit,
) -> Bool {
  let delta = target - (base + offset.to_int64())
  if fits_branch26(delta) {
    write(offset, branch_word(word, delta).to_int64(), 4)
  } else {
    let jump = veneer.to_int64() - offset.to_int64()
    if veneer < 0 || !fits_branch26(jump) {
      return false
    }
    write(offset, branch_word(word, jump).to_int64(), 4)
    write(veneer, BRANCH_VENEER.reinterpret_as_int64(), 8)
    write(veneer + 8, target, 8)
  }
  true
}

///|
pub fn[Target] AArch64LinkPlan::link(
  self : AArch64LinkPlan[Target],
  code_address : Int64,
  resolve : (Target) -> Int64?,
) -> Array[Byte] raise AArch64LinkError {
  if code_address < 0L || code_address % 4L != 0L {
    raise InvalidCodeBase(address=code_address)
  }
  let code = self.code.copy()
  fn write(offset : Int32, value : Int64, width : Int32) -> Unit {
    for i in 0..<width {
      code[offset + i] = (value >> (8 * i)).to_byte()
    }
  }
  for index, relocation in self.relocations {
    guard resolve(relocation.target) is Some(resolved) else {
      raise UnresolvedRelocation(index~)
    }
    let target = resolved + relocation.addend
    match relocation.kind {
      Call26 | Jump26 =>
        if !relocate_branch26(
            code_address,
            relocation.offset,
            read_word(code, relocation.offset),
            target,
            self.veneer_offsets[index],
            write,
          ) {
          raise RelocationOutOfRange(index~)
        }
      Page21 => {
        guard relocate_page21(
            read_word(code, relocation.offset),
            code_address + relocation.offset.to_int64(),
            target,
          )
          is Some(word) else {
          raise RelocationOutOfRange(index~)
        }
        write_word(code, relocation.offset, word)
      }
      PageOffset12 =>
        write_word(
          code,
          relocation.offset,
          relocate_page_offset12(read_word(code, relocation.offset), target),
        )
      Absolute64 => write(relocation.offset, target, 8)
    }
  }
  code
}
