///|
#derive(Eq, Debug)
pub(all) enum X64RelocKind {
  Absolute64
  PcRelative32
}

///|
pub impl Show for X64RelocKind with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub(all) struct X64Reloc[Target] {
  offset : Int32
  kind : X64RelocKind
  target : Target
  addend : Int64
}

///|
pub fn[Target] X64Reloc::X64Reloc(
  offset : Int32,
  kind : X64RelocKind,
  target : Target,
  addend~ : Int64 = 0L,
) -> X64Reloc[Target] {
  { offset, kind, target, addend, }
}

///|
#derive(Eq, Debug)
pub(all) suberror X64LinkError {
  InvalidCodeObject(message~ : String)
  InvalidCodeBase(address~ : Int64)
  UnresolvedRelocation(index~ : Int32)
  RelocationOutOfRange(index~ : Int32)
  UnsupportedRelocation(index~ : Int32)
}

///|
pub impl Show for X64LinkError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub extend X64LinkError with Show::{to_string, output}

///|
pub extend X64LinkError with Debug::{to_repr}

///|
pub extend X64LinkError with Eq::{not_equal, equal}

///|
pub extend X64LinkPlan with Debug::{to_repr}

///|
#derive(Debug)
struct X64LinkPlan[Target] {
  code : Array[Byte]
  relocations : Array[X64Reloc[Target]]
  veneer_offsets : Array[Int32]
}

///|
pub fn[Target] X64LinkPlan::code(self : X64LinkPlan[Target]) -> Array[Byte] {
  self.code.copy()
}

///|
pub fn[Target] X64LinkPlan::veneer_offsets(
  self : X64LinkPlan[Target],
) -> Array[Int32] {
  self.veneer_offsets.copy()
}

///|
pub const X64_VENEER_SIZE = 14

///|
const JMP_RIP_INDIRECT = 0x25ffL

///|
fn append_call_veneer(code : Array[Byte]) -> Int32 {
  let offset = code.length()
  // jmp qword ptr [rip + 0], followed by the absolute target address.
  for i in 0..<X64_VENEER_SIZE {
    code.push(
      if i < 2 {
        (JMP_RIP_INDIRECT >> (8 * i)).to_byte()
      } else {
        b'\x00'
      },
    )
  }
  offset
}

///|
pub fn[Target : Eq] prepare_x64_link(
  code : Array[Byte],
  relocations : Array[X64Reloc[Target]],
) -> X64LinkPlan[Target] raise X64LinkError {
  let code = code.copy()
  // Emission normally appends relocations in strictly increasing order.
  // Start tracking offsets only when that ordering breaks.
  let mut seen_offsets : Map[Int32, Unit]? = None
  let mut previous = -1
  for index, relocation in relocations {
    let width = match relocation.kind {
      Absolute64 => 8
      PcRelative32 => 4
    }
    if relocation.offset < 0 || relocation.offset > code.length() - width {
      raise InvalidCodeObject(
        message="relocation at \{relocation.offset} exceeds code size \{code.length()}",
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
  }
  let relocations = relocations.copy()
  let veneer_offsets = Array::make(relocations.length(), -1)
  let veneer_targets : Array[Target] = []
  let veneer_addends : Array[Int64] = []
  let veneers : Array[Int32] = []
  for index, relocation in relocations {
    if relocation.kind is PcRelative32 {
      let veneer = for target_index, target in veneer_targets {
        if target == relocation.target &&
          veneer_addends[target_index] == relocation.addend {
          break veneers[target_index]
        }
      } nobreak {
        let veneer = append_call_veneer(code)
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
fn write_u32(code : Array[Byte], offset : Int32, value : UInt32) -> Unit {
  for byte in 0..<4 {
    code[offset + byte] = ((value >> (byte * 8)) & 0xFFU).to_byte()
  }
}

///|
/// Patch a signed rel32 field in place. The displacement is relative to
/// the end of the field.
pub fn try_patch_rel32(
  code : Array[Byte],
  offset : Int32,
  displacement : Int64,
) -> Bool {
  if offset < 0 || offset > code.length() - 4 || !fits_rel32(displacement) {
    return false
  }
  write_u32(code, offset, displacement.to_int().reinterpret_as_uint())
  true
}

///|
fn fits_rel32(delta : Int64) -> Bool {
  delta >= -0x80000000L && delta <= 0x7FFFFFFFL
}

///|
/// Emit little-endian writes for a verified rel32 site and its reserved veneer.
pub fn relocate_rel32(
  base : Int64,
  offset : Int32,
  target : Int64,
  veneer : Int32,
  write : (Int32, Int64, Int32) -> Unit,
) -> Bool {
  let next = offset.to_int64() + 4L
  let delta = target - (base + next)
  if fits_rel32(delta) {
    write(offset, delta, 4)
  } else {
    let jump = veneer.to_int64() - next
    if veneer < 0 || !fits_rel32(jump) {
      return false
    }
    write(offset, jump, 4)
    write(veneer, JMP_RIP_INDIRECT, X64_VENEER_SIZE - 8)
    write(veneer + X64_VENEER_SIZE - 8, target, 8)
  }
  true
}

///|
pub fn[Target] X64LinkPlan::link(
  self : X64LinkPlan[Target],
  code_address : Int64,
  resolve : (Target) -> Int64?,
) -> Array[Byte] raise X64LinkError {
  if code_address < 0L {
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
      Absolute64 => write(relocation.offset, target, 8)
      PcRelative32 =>
        if !relocate_rel32(
            code_address,
            relocation.offset,
            target,
            self.veneer_offsets[index],
            write,
          ) {
          raise RelocationOutOfRange(index~)
        }
    }
  }
  code
}
