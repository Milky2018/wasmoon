///|
/// Byte extent and record counts for one function's cold diagnostic slice
/// relative to `hot_metadata_size`.
#derive(Eq, Debug)
pub struct ColdFunctionSlice {
  offset : Int32
  length : Int32
  source_count : Int32
  trap_count : Int32
  unwind_count : Int32
}

///|
pub fn ColdFunctionSlice::ColdFunctionSlice(
  offset~ : Int32,
  length~ : Int32,
  source_count~ : Int32,
  trap_count~ : Int32,
  unwind_count~ : Int32,
) -> ColdFunctionSlice {
  { offset, length, source_count, trap_count, unwind_count, }
}

///|
/// Summary of validated module capabilities persisted in the v16 hot header so
/// mapped cache hits can enforce feature policies and resource budgets without
/// re-decoding Section-10 function bodies.
#derive(Eq, Debug)
pub struct ModuleCacheSummary {
  required_wasm_features : Int32
  compilation_units : Int64
  max_compilation_depth : Int32
  uses_continuation_gc_storage : Bool
}

///|
pub fn ModuleCacheSummary::ModuleCacheSummary(
  required_wasm_features~ : Int32 = 0,
  compilation_units~ : Int64 = 0L,
  max_compilation_depth~ : Int32 = 0,
  uses_continuation_gc_storage~ : Bool = false,
) -> ModuleCacheSummary {
  {
    required_wasm_features,
    compilation_units,
    max_compilation_depth,
    uses_continuation_gc_storage,
  }
}

///|
pub fn ModuleCacheSummary::default() -> ModuleCacheSummary {
  ModuleCacheSummary()
}

///|
/// Offsets from the start of the code section, plus mapped cold diagnostic
/// extents, SHA-256 integrity digest, and validated module summary.
pub struct ImageLayout {
  offsets : Array[Int32]
  lengths : Array[Int32]
  body_lengths : Array[Int32]
  veneer_offsets : Array[Array[Int32]]
  size : Int32
  code_bytes : Int32
  hot_metadata_size : Int32
  cold_sources_size : Int32
  cold_sources_digest : Digest?
  module_summary : ModuleCacheSummary
  source_files : Array[String]
  cold_slices : Array[ColdFunctionSlice]
}

///|
/// The v16 layout reserves one veneer per distinct branch destination in
/// each function, matching the target link plans. No process address enters
/// the file. A module image must fit in one native allocation.
pub fn image_layout(functions : Array[FunctionCode]) -> ImageLayout? {
  image_layout_with_lengths(functions, None)
}

///|
fn layout_body(
  body_size : Int32,
  relocations : Array[@code_object.Relocation],
  small_veneers : Array[(@code_object.RelocationTarget, Int64, Int32)],
  large_veneers : Map[(@code_object.RelocationTarget, Int64), Int32],
) -> (Int64, Array[Int32]) {
  let mut length = body_size.to_int64()
  let reloc_count = relocations.length()
  if reloc_count > 0 {
    let slots = Array::make(reloc_count, -1)
    if reloc_count <= 8 {
      small_veneers.clear()
      for j, r in relocations {
        let width = match r.kind {
          AArch64Call26 | AArch64Jump26 =>
            @aarch64.AARCH64_VENEER_SIZE.to_int64()
          X64PcRelative32 => @x64.X64_VENEER_SIZE.to_int64()
          _ => continue
        }
        let mut found = -1
        for entry in small_veneers {
          if entry.1 == r.addend && entry.0 == r.target {
            found = entry.2
            break
          }
        }
        if found >= 0 {
          slots[j] = found
        } else {
          let offset = length.to_int()
          small_veneers.push((r.target, r.addend, offset))
          length += width
          slots[j] = offset
        }
      }
    } else {
      large_veneers.clear()
      for j, r in relocations {
        let width = match r.kind {
          AArch64Call26 | AArch64Jump26 =>
            @aarch64.AARCH64_VENEER_SIZE.to_int64()
          X64PcRelative32 => @x64.X64_VENEER_SIZE.to_int64()
          _ => continue
        }
        let key = (r.target, r.addend)
        slots[j] = match large_veneers.get(key) {
          Some(offset) => offset
          None => {
            let offset = length.to_int()
            large_veneers[key] = offset
            length += width
            offset
          }
        }
      }
    }
    return (length, slots)
  }
  (length, [])
}

///|
/// Use the image layout's veneer sharing rules for a standalone body.
pub fn body_layout(
  body_size : Int32,
  relocations : Array[@code_object.Relocation],
) -> (Int32, Array[Int32])? {
  if body_size < 0 {
    return None
  }
  if relocations.is_empty() {
    return Some((body_size, []))
  }
  let (size, slots) = layout_body(body_size, relocations, [], {})
  if size > 0x7fffffffL {
    None
  } else {
    Some((size.to_int(), slots))
  }
}

///|
fn image_layout_with_lengths(
  functions : Array[FunctionCode],
  sizes : Array[Int32]?,
  hot_metadata_size~ : Int32 = 0,
  cold_sources_size~ : Int32 = 0,
  cold_sources_digest~ : Digest? = None,
  module_summary~ : ModuleCacheSummary = ModuleCacheSummary::default(),
  source_files~ : Array[String] = [],
  cold_slices~ : Array[ColdFunctionSlice] = [],
) -> ImageLayout? {
  let offsets = Array(capacity=functions.length())
  let lengths = Array(capacity=functions.length())
  let body_lengths = match sizes {
    Some(sizes) => sizes
    None => functions.map(f => f.code.length())
  }
  let veneer_offsets = Array::make(functions.length(), [])
  let small_veneers : Array[(@code_object.RelocationTarget, Int64, Int32)] = Array(
    capacity=8,
  )
  let large_veneers : Map[(@code_object.RelocationTarget, Int64), Int32] = Map([])
  let mut size = 0L
  let mut code_bytes = 0
  for i, function in functions {
    let (length, slots) = layout_body(
      body_lengths[i],
      function.relocations,
      small_veneers,
      large_veneers,
    )
    veneer_offsets[i] = slots
    size = (size + 63L) & -64L
    if size + length > 0x7fffffffL {
      return None
    }
    offsets.push(size.to_int())
    lengths.push(length.to_int())
    size += length
    code_bytes += length.to_int()
  }
  Some({
    offsets,
    lengths,
    body_lengths,
    veneer_offsets,
    size: size.to_int(),
    code_bytes,
    hot_metadata_size,
    cold_sources_size,
    cold_sources_digest,
    module_summary,
    source_files,
    cold_slices,
  })
}

///|
/// Detach editable inspection data from the verified installation layout.
pub fn ImageLayout::copy(self : ImageLayout) -> ImageLayout {
  {
    ..self,
    offsets: self.offsets.copy(),
    lengths: self.lengths.copy(),
    body_lengths: self.body_lengths.copy(),
    veneer_offsets: self.veneer_offsets.map(offsets => offsets.copy()),
    source_files: self.source_files.copy(),
    cold_slices: self.cold_slices.copy(),
  }
}
