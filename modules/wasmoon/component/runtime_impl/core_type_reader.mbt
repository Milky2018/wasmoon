///|
/// Local reader and core-type skipping helpers used by runtime instantiation.

///|
priv struct Reader {
  data : Bytes
  mut pos : Int32
}

///|
fn Reader::Reader(data : Bytes) -> Reader {
  { data, pos: 0, }
}

///|
fn Reader::is_eof(self : Reader) -> Bool {
  self.pos >= self.data.length()
}

///|
fn Reader::read_u8(self : Reader) -> Int32 raise ComponentRuntimeError {
  if self.pos >= self.data.length() {
    raise ComponentParseError("unexpected end of input")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn Reader::read_bytes(
  self : Reader,
  n : Int32,
) -> Bytes raise ComponentRuntimeError {
  let start = self.pos
  if n < 0 || n > self.data.length() - start {
    raise ComponentParseError("unexpected end of input")
  }
  let bytes = self.data[start:start + n].to_owned()
  self.pos += n
  bytes
}

///|
fn decode_utf8_validated(bytes : Bytes) -> String raise ComponentRuntimeError {
  @utf8.decode(bytes, ignore_bom=false) catch {
    _ => raise ComponentParseError("invalid utf-8")
  }
}

///|
fn Reader::read_name(self : Reader) -> String raise ComponentRuntimeError {
  let len = self.read_leb_u32()
  let bytes = self.read_bytes(len)
  decode_utf8_validated(bytes)
}

///|
fn Reader::read_label(self : Reader) -> String raise ComponentRuntimeError {
  self.read_name()
}

///|
fn Reader::read_leb_u32(self : Reader) -> Int32 raise ComponentRuntimeError {
  @binary.read_u32(self, Reader::read_u8, () => {
    ComponentParseError("invalid leb128")
  })
}

///|
fn skip_limits(reader : Reader) -> Unit raise ComponentRuntimeError {
  let flags = reader.read_u8()
  reader.read_leb_u32() |> ignore
  if (flags & 0x01) != 0 {
    reader.read_leb_u32() |> ignore
  }
}

///|
fn Reader::read_func_type_form(
  self : Reader,
) -> Int32 raise ComponentRuntimeError {
  let form = self.read_u8()
  if form is (0x50 | 0x4f) {
    guard self.read_leb_u32() == 0 else {
      raise ComponentParseError("unsupported core supertype")
    }
    self.read_u8()
  } else {
    form
  }
}

///|
fn skip_core_functype_inline(
  reader : Reader,
) -> Unit raise ComponentRuntimeError {
  if reader.read_func_type_form() != 0x60 {
    raise ComponentParseError("invalid core type section")
  }
  skip_core_functype_body(reader)
}

///|
fn skip_core_functype_body(reader : Reader) -> Unit raise ComponentRuntimeError {
  let nparams = reader.read_leb_u32()
  for _i in 0..<nparams {
    reader.read_u8() |> ignore
  }
  let nresults = reader.read_leb_u32()
  for _i in 0..<nresults {
    reader.read_u8() |> ignore
  }
}

///|
fn skip_core_extern_type(
  reader : Reader,
  kind : Int32,
) -> Unit raise ComponentRuntimeError {
  match kind {
    0x00 => reader.read_leb_u32() |> ignore
    0x01 => {
      reader.read_u8() |> ignore
      skip_limits(reader)
    }
    0x02 => skip_limits(reader)
    0x03 => {
      reader.read_u8() |> ignore
      reader.read_u8() |> ignore
    }
    0x04 => reader.read_leb_u32() |> ignore
    _ => raise ComponentParseError("invalid core type section")
  }
}

///|
fn skip_core_moduletype(reader : Reader) -> Unit raise ComponentRuntimeError {
  let ndecls = reader.read_leb_u32()
  for _i in 0..<ndecls {
    let tag = reader.read_u8()
    match tag {
      0x00 => {
        reader.read_label() |> ignore
        reader.read_label() |> ignore
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      0x01 => skip_core_functype_inline(reader)
      0x02 => {
        reader.read_u8() |> ignore
        let target = reader.read_u8()
        if target == 0x01 {
          reader.read_leb_u32() |> ignore
          reader.read_leb_u32() |> ignore
        } else {
          raise ComponentParseError("invalid core type section")
        }
      }
      0x03 => {
        reader.read_label() |> ignore
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      _ => raise ComponentParseError("invalid core type section")
    }
  }
}

///|
fn skip_core_typedef(reader : Reader) -> Unit raise ComponentRuntimeError {
  let op = reader.read_u8()
  match op {
    0x50 => skip_core_moduletype(reader)
    0x60 => skip_core_functype_body(reader)
    0x00 => {
      if reader.read_u8() != 0x50 {
        raise ComponentParseError("invalid core type section")
      }
      let supertype_count = reader.read_leb_u32()
      for _ in 0..<supertype_count {
        reader.read_leb_u32() |> ignore
      }
      if reader.read_u8() != 0x60 {
        raise ComponentParseError("invalid core type section")
      }
      skip_core_functype_body(reader)
    }
    _ => raise ComponentParseError("invalid core type section")
  }
}
