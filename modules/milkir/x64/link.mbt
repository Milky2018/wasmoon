///|
pub using @encoding {
  type X64LinkError,
  type X64LinkPlan,
  try_patch_rel32,
  relocate_rel32,
  X64_VENEER_SIZE,
}

///|
fn x64_access_width(width : @native.AccessWidth) -> @encoding.X64AccessWidth {
  match width {
    W8 => W8
    W16 => W16
    W32 => W32
    W64 => W64
    W128 => W128
  }
}

///|
pub fn prepare_x64_link(
  object : @code_object.UnlinkedCodeObject,
) -> @encoding.X64LinkPlan[@code_object.RelocationTarget] raise @encoding.X64LinkError {
  // UnlinkedCodeObject owns a verified snapshot. The target linker still
  // checks the raw relocation records produced by the conversion below.
  if object.architecture() != X64 {
    raise InvalidCodeObject(message="expected an x64 code object")
  }
  let relocations : Array[@encoding.X64Reloc[@code_object.RelocationTarget]] = []
  for index, relocation in object.relocations() {
    let kind : @encoding.X64RelocKind = match relocation.kind {
      Absolute64 => Absolute64
      X64PcRelative32 => PcRelative32
      AArch64Call26 | AArch64Jump26 | AArch64Page21 | AArch64PageOffset12 =>
        raise UnsupportedRelocation(index~)
    }
    relocations.push(
      X64Reloc(
        relocation.offset,
        kind,
        relocation.target,
        addend=relocation.addend,
      ),
    )
  }
  @encoding.prepare_x64_link(object.code(), relocations)
}

///|
pub type MachineCodeBuffer = @encoding.CodeBuffer
