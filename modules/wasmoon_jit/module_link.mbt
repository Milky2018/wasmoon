///|
/// Resolve branches only after the final function order is known. A masked
/// compilation can refer to definitions absent from this particular image.
fn link_module_functions(functions : Array[@artifact.FunctionCode]) -> Bool {
  if !functions.any(f => f.relocations.any(r => r.target is Code(_))) {
    return true
  }
  let indices : Map[@native.CodeSymbol, Int32] = Map([])
  for i, function in functions {
    indices[function.identity.symbol] = i
  }
  let pending : Array[(Int32, Int32, @code_object.Relocation)] = []
  for i, function in functions {
    if function.relocations.is_empty() {
      continue
    }
    let remaining = []
    for r in function.relocations {
      if r.kind is (AArch64Call26 | AArch64Jump26 | X64PcRelative32) &&
        r.target is Code(symbol) &&
        indices.get(symbol) is Some(j) {
        pending.push((i, j, r))
      } else {
        remaining.push(r)
      }
    }
    functions[i] = { ..function, relocations: remaining, }
  }
  // An out-of-range branch needs the target linker's absolute veneer. Its
  // reservation can move later functions, so repatch the remaining edges.
  while !pending.is_empty() {
    guard @artifact.image_layout(functions) is Some(layout) else {
      return false
    }
    let mut changed = false
    for k = pending.length() - 1; k >= 0; k = k - 1 {
      let (i, j, r) = pending[k]
      let code = functions[i].code
      let delta = layout.offsets[j].to_int64() +
        functions[j].entry_offset.to_int64() +
        r.addend -
        layout.offsets[i].to_int64() -
        r.offset.to_int64()
      let patched = match r.kind {
        X64PcRelative32 =>
          @x64_target.try_patch_rel32(code, r.offset, delta - 4L)
        _ => @aarch64_target.try_patch_branch26(code, r.offset, delta)
      }
      if !patched {
        functions[i].relocations.push(r)
        pending[k] = pending[pending.length() - 1]
        pending.pop() |> ignore
        changed = true
      }
    }
    if !changed {
      break
    }
  }
  true
}
