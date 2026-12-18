///|
// Decode optional debug metadata inside bounded sub-readers. Resource admission
// shares the enclosing parser budget; malformed metadata is ignored by its caller.
fn Parser::read_function_names(
  self : Parser,
  payload : Bytes,
) -> Map[Int32, String] raise ParserError {
  let reader = { ..self, data: payload, pos: 0, }
  let names : Map[Int32, String] = Map([])
  while !reader.is_eof() {
    let id = reader.read_byte()
    let size = reader.read_u32()
    let bytes = reader.read_bytes(size)
    if id == 1 {
      let subsection = { ..reader, data: bytes, pos: 0, }
      let count = subsection.read_u32()
      for _ in 0..<count {
        let index = subsection.read_u32()
        let name = subsection.read_string()
        names.set(index, name)
      }
      guard subsection.is_eof() else { raise SectionSizeMismatch }
    }
  }
  names
}

///|
fn lookup_function_name_in_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
  target_index : Int32,
) -> String? raise ParserError {
  let end = start + len
  let reader = { ..Parser(data), pos: start, }
  let mut found : String? = None
  while reader.pos < end {
    let id = reader.read_byte()
    let size = reader.read_u32()
    if size < 0 || reader.pos + size > end {
      raise UnexpectedEndOfInput
    }
    let sub_end = reader.pos + size
    if id == 1 {
      let count = reader.read_u32()
      for _ in 0..<count {
        let index = reader.read_u32()
        let str_len = reader.read_u32()
        let str_start = reader.pos
        reader.skip(str_len)
        if index == target_index {
          let decoded = @utf8.decode(
            data[str_start:reader.pos],
            ignore_bom=false,
          ) catch {
            _ => raise ParseError("malformed UTF-8 encoding")
          }
          found = Some(decoded)
        }
      }
      guard reader.pos == sub_end else { raise SectionSizeMismatch }
    } else {
      reader.pos = sub_end
    }
  }
  guard reader.pos == end else { raise SectionSizeMismatch }
  found
}
