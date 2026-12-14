///|
/// Offsets from the start of the code section. Only function bodies and
/// reserved veneers count towards the executable code quota.
pub struct ImageLayout {
  offsets : Array[Int32]
  lengths : Array[Int32]
  body_lengths : Array[Int32]
  veneer_offsets : Array[Array[Int32]]
  size : Int32
  code_bytes : Int32
}

///|
/// The v14 layout reserves one veneer per distinct branch destination in
/// each function, matching the target link plans. No process address enters
/// the file. A module image must fit in one native allocation.
pub fn image_layout(functions : Array[FunctionCode]) -> ImageLayout? {
  image_layout_with_lengths(functions, None)
}

///|
fn image_layout_with_lengths(
  functions : Array[FunctionCode],
  sizes : Array[Int32]?,
) -> ImageLayout? {
  let offsets = Array(capacity=functions.length())
  let lengths = Array(capacity=functions.length())
  let body_lengths = match sizes {
    Some(sizes) => sizes
    None => functions.map(f => f.code.length())
  }
  let veneer_offsets = Array::make(functions.length(), [])
  let mut size = 0L
  let mut code_bytes = 0
  for i, function in functions {
    let mut length = body_lengths[i].to_int64()
    if !function.relocations.is_empty() {
      let veneers : Map[(@code_object.RelocationTarget, Int64), Int32] = Map([])
      let slots = Array::make(function.relocations.length(), -1)
      for j, r in function.relocations {
        let width = match r.kind {
          AArch64Call26 | AArch64Jump26 =>
            @aarch64.AARCH64_VENEER_SIZE.to_int64()
          X64PcRelative32 => @x64.X64_VENEER_SIZE.to_int64()
          _ => continue
        }
        let key = (r.target, r.addend)
        slots[j] = match veneers.get(key) {
          Some(offset) => offset
          None => {
            let offset = length.to_int()
            veneers[key] = offset
            length += width
            offset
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
  }
}
