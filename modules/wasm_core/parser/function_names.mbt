///|
fn parse_function_name_subsection(
  reader : Parser,
  bytes : Bytes,
  names : Map[Int32, String],
) -> Unit raise ParserError {
  let subsection = { ..reader, data: bytes, pos: 0, }
  defer {
    reader.remaining_work = subsection.remaining_work
  }
  let count = subsection.read_u32()
  if count < 0 {
    raise UnexpectedEndOfInput
  }
  for _ in 0..<count {
    let index = subsection.read_u32()
    let name = subsection.read_string()
    names.set(index, name)
  }
  guard subsection.is_eof() else { raise SectionSizeMismatch }
}

///|
// Decode optional debug metadata inside bounded sub-readers. Resource admission
// shares the enclosing parser budget; malformed metadata is ignored by its caller.
fn Parser::read_function_names(
  self : Parser,
  payload : Bytes,
) -> Map[Int32, String] raise ParserError {
  let reader = { ..self, data: payload, pos: 0, }
  defer {
    self.remaining_work = reader.remaining_work
  }
  let names : Map[Int32, String] = Map([])
  while !reader.is_eof() {
    let id = reader.read_byte()
    let size = reader.read_u32()
    let bytes = reader.read_bytes(size)
    if id == 1 {
      parse_function_name_subsection(reader, bytes, names)
    }
  }
  names
}

///|
/// Validate RFC 3629 UTF-8 bytes (`ignore_bom=false`) and return the decoded
/// UTF-16 code-unit length without allocating a `String` or `Bytes` copy.
fn utf8_utf16_code_unit_length(bytes : BytesView) -> Int32 raise ParserError {
  let len = bytes.length()
  let mut i = 0
  let mut units = 0
  while i < len {
    let b0 = bytes[i].to_int()
    if b0 < 0x80 {
      units += 1
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        raise ParseError("malformed UTF-8 encoding")
      }
      let b1 = bytes[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        raise ParseError("malformed UTF-8 encoding")
      }
      units += 1
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= len {
        raise ParseError("malformed UTF-8 encoding")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 ||
        (b2 & 0xC0) != 0x80 ||
        (b0 == 0xE0 && b1 < 0xA0) ||
        (b0 == 0xED && b1 >= 0xA0) {
        raise ParseError("malformed UTF-8 encoding")
      }
      units += 1
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= len {
        raise ParseError("malformed UTF-8 encoding")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      let b3 = bytes[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 ||
        (b2 & 0xC0) != 0x80 ||
        (b3 & 0xC0) != 0x80 ||
        (b0 == 0xF0 && b1 < 0x90) ||
        (b0 == 0xF4 && b1 >= 0x90) {
        raise ParseError("malformed UTF-8 encoding")
      }
      units += 2
      i += 4
    } else {
      raise ParseError("malformed UTF-8 encoding")
    }
  }
  units
}

///|
fn scan_function_name_slice(
  reader : Parser,
  start : Int32,
  len : Int32,
  charge_section : Bool,
  on_entry : (Int32, Int32, Int32) -> Unit raise ParserError,
) -> Unit raise ParserError {
  let data_len = reader.data.length()
  if start < 0 || len < 0 || start > data_len || len > data_len - start {
    raise UnexpectedEndOfInput
  }
  if charge_section {
    reader.charge(len.to_int64())
  }
  let end = start + len
  reader.pos = start
  while reader.pos < end {
    let id = reader.read_byte()
    let size = reader.read_u32()
    if size < 0 || size > end - reader.pos {
      raise UnexpectedEndOfInput
    }
    if charge_section {
      reader.charge(size.to_int64())
    }
    let sub_end = reader.pos + size
    if id == 1 {
      let count = reader.read_u32()
      if count < 0 {
        raise UnexpectedEndOfInput
      }
      for _ in 0..<count {
        let index = reader.read_u32()
        let str_len = reader.read_u32()
        if str_len < 0 || str_len > sub_end - reader.pos {
          raise UnexpectedEndOfInput
        }
        if charge_section {
          reader.charge(str_len.to_int64())
        }
        let str_start = reader.pos
        reader.pos = str_start + str_len
        on_entry(index, str_start, reader.pos)
      }
      guard reader.pos == sub_end else { raise SectionSizeMismatch }
    } else {
      reader.pos = sub_end
    }
  }
  guard reader.pos == end else { raise SectionSizeMismatch }
}

///|
fn Parser::read_function_name_lengths_in_slice(
  self : Parser,
  start : Int32,
  len : Int32,
) -> Map[Int32, Int32] raise ParserError {
  self.pos = start
  let reader = { ..self, pos: start, }
  defer {
    self.remaining_work = reader.remaining_work
  }
  let section_lengths : Map[Int32, Int32] = Map([])
  scan_function_name_slice(reader, start, len, true, fn(
    index,
    str_start,
    str_end,
  ) raise ParserError {
    let code_units = utf8_utf16_code_unit_length(reader.data[str_start:str_end])
    section_lengths.set(index, code_units)
  })
  self.pos = start + len
  section_lengths
}

///|
fn lookup_function_name_in_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
  target_index : Int32,
) -> String? raise ParserError {
  let reader = {
    ..Parser(data),
    remaining_work: UNBOUNDED_PARSE_WORK,
    pos: start,
  }
  let mut found : String? = None
  scan_function_name_slice(reader, start, len, false, fn(
    index,
    str_start,
    str_end,
  ) raise ParserError {
    if index == target_index {
      let decoded = @utf8.decode(data[str_start:str_end], ignore_bom=false) catch {
        _ => raise ParseError("malformed UTF-8 encoding")
      }
      found = Some(decoded)
    }
  })
  found
}
