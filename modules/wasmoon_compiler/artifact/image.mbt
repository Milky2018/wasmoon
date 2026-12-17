///|
/// Offsets from the start of the code section, plus optional mapped cold
/// source diagnostic extents relative to `hot_metadata_size`.
pub struct ImageLayout {
  offsets : Array[Int32]
  lengths : Array[Int32]
  body_lengths : Array[Int32]
  veneer_offsets : Array[Array[Int32]]
  size : Int32
  code_bytes : Int32
  hot_metadata_size : Int32
  source_files : Array[String]
  cold_offsets : Array[Int32]
  cold_lengths : Array[Int32]
  cold_source_counts : Array[Int32]
  cold_trap_counts : Array[Int32]
  cold_unwind_counts : Array[Int32]
}

///|
/// The v15 layout reserves one veneer per distinct branch destination in
/// each function, matching the target link plans. No process address enters
/// the file. A module image must fit in one native allocation.
pub fn image_layout(functions : Array[FunctionCode]) -> ImageLayout? {
  image_layout_with_lengths(functions, None)
}

///|
fn image_layout_with_lengths(
  functions : Array[FunctionCode],
  sizes : Array[Int32]?,
  hot_metadata_size~ : Int32 = 0,
  source_files~ : Array[String] = [],
  cold_offsets~ : Array[Int32] = [],
  cold_lengths~ : Array[Int32] = [],
  cold_source_counts~ : Array[Int32] = [],
  cold_trap_counts~ : Array[Int32] = [],
  cold_unwind_counts~ : Array[Int32] = [],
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
    let mut length = body_lengths[i].to_int64()
    let reloc_count = function.relocations.length()
    if reloc_count > 0 {
      let slots = Array::make(reloc_count, -1)
      if reloc_count <= 8 {
        small_veneers.clear()
        for j, r in function.relocations {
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
        for j, r in function.relocations {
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
      veneer_offsets[i] = slots
    }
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
    source_files,
    cold_offsets,
    cold_lengths,
    cold_source_counts,
    cold_trap_counts,
    cold_unwind_counts,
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
    cold_offsets: self.cold_offsets.copy(),
    cold_lengths: self.cold_lengths.copy(),
    cold_source_counts: self.cold_source_counts.copy(),
    cold_trap_counts: self.cold_trap_counts.copy(),
    cold_unwind_counts: self.cold_unwind_counts.copy(),
  }
}
