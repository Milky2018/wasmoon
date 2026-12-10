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
fn append_branch_veneer(code : Array[Byte]) -> Int32 {
  let offset = code.length()
  code.append([
    b'\x50', b'\x00', b'\x00', b'\x58', b'\x00', b'\x02', b'\x1f', b'\xd6', b'\x00',
    b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ])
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
  let seen_offsets : Map[Int32, Unit] = Map([])
  for relocation in relocations {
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
    if seen_offsets.contains(relocation.offset) {
      raise InvalidCodeObject(
        message="duplicate relocation offset \{relocation.offset}",
      )
    }
    seen_offsets[relocation.offset] = ()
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
fn write_address(code : Array[Byte], offset : Int32, address : Int64) -> Unit {
  let bits = address.reinterpret_as_uint64()
  for byte in 0..<8 {
    code[offset + byte] = ((bits >> (byte * 8)) & 0xFFUL).to_byte()
  }
}

///|
fn patch_branch(
  code : Array[Byte],
  offset : Int32,
  delta : Int64,
  relocation_index : Int32,
) -> Unit raise AArch64LinkError {
  if delta % 4L != 0L {
    raise RelocationOutOfRange(index=relocation_index)
  }
  let words = delta / 4L
  if words < -0x2000000L || words > 0x1FFFFFFL {
    raise RelocationOutOfRange(index=relocation_index)
  }
  let immediate = words.to_int() & 0x3FFFFFF
  let word = (read_word(code, offset) & 0xFC000000U) |
    immediate.reinterpret_as_uint()
  write_word(code, offset, word)
}

///|
fn patch_page21(
  code : Array[Byte],
  offset : Int32,
  pc : Int64,
  target : Int64,
  relocation_index : Int32,
) -> Unit raise AArch64LinkError {
  let delta = (target >> 12) - (pc >> 12)
  if delta < -0x100000L || delta > 0xFFFFFL {
    raise RelocationOutOfRange(index=relocation_index)
  }
  let bits = delta.to_int() & 0x1FFFFF
  let immlo = bits & 0x3
  let immhi = (bits >> 2) & 0x7FFFF
  let word = (read_word(code, offset) & 0x9F00001FU) |
    (immlo << 29).reinterpret_as_uint() |
    (immhi << 5).reinterpret_as_uint()
  write_word(code, offset, word)
}

///|
fn patch_page_offset12(
  code : Array[Byte],
  offset : Int32,
  target : Int64,
) -> Unit {
  let immediate = (target.reinterpret_as_uint64() & 0xFFFUL).to_int()
  let word = (read_word(code, offset) & 0xFFC003FFU) |
    (immediate << 10).reinterpret_as_uint()
  write_word(code, offset, word)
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
  for index, relocation in self.relocations {
    guard resolve(relocation.target) is Some(resolved) else {
      raise UnresolvedRelocation(index~)
    }
    let target = resolved + relocation.addend
    match relocation.kind {
      Call26 | Jump26 => {
        let pc = code_address + relocation.offset.to_int64()
        let direct_delta = target - pc
        if direct_delta % 4L == 0L &&
          direct_delta / 4L >= -0x2000000L &&
          direct_delta / 4L <= 0x1FFFFFFL {
          patch_branch(code, relocation.offset, direct_delta, index)
        } else {
          let veneer = self.veneer_offsets[index]
          if veneer < 0 {
            raise RelocationOutOfRange(index~)
          }
          patch_branch(
            code,
            relocation.offset,
            veneer.to_int64() - relocation.offset.to_int64(),
            index,
          )
          write_address(code, veneer + 8, target)
        }
      }
      Page21 =>
        patch_page21(
          code,
          relocation.offset,
          code_address + relocation.offset.to_int64(),
          target,
          index,
        )
      PageOffset12 => patch_page_offset12(code, relocation.offset, target)
      Absolute64 => write_address(code, relocation.offset, target)
    }
  }
  code
}
