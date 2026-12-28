// ============================================================
// Basic Type Parsing
// ============================================================

///|
/// Read a u32
fn Parser::read_u32(self : Parser) -> Int32 raise ParserError {
  self.read_leb128_u32()
}

///|
/// Read a u64
fn Parser::read_u64(self : Parser) -> Int64 raise ParserError {
  self.read_leb128_u64()
}

///|
#valtype
priv struct MemArg {
  memidx : Int32
  align : Int32
  offset : Int64
}

///|
#inline
fn Parser::read_memarg_val(self : Parser) -> MemArg raise ParserError {
  let flags = self.read_leb128_u32()
  if flags.reinterpret_as_uint() >= 0x80U {
    raise MalformedMemopFlags
  }
  let memidx = if (flags & 0x40) != 0 { self.read_leb128_u32() } else { 0 }
  let align = flags & 0x3F
  let offset = self.read_leb128_u64()
  { memidx, align, offset, }
}

///|
/// Read an i32
fn Parser::read_i32(self : Parser) -> Int32 raise ParserError {
  self.read_leb128_i32()
}

///|
/// Read an i64
fn Parser::read_i64(self : Parser) -> Int64 raise ParserError {
  self.read_leb128_i64()
}

///|
/// Read f32 (IEEE 754, little-endian)
fn Parser::read_f32(self : Parser) -> Float raise ParserError {
  let pos = self.pos
  if pos > self.data.length() - 4 {
    for _ in 0..<4 {
      self.read_byte() |> ignore
    }
    abort("unreachable")
  }
  self.charge(4L)
  self.pos = pos + 4
  let b0 = self.data[pos].to_int()
  let b1 = self.data[pos + 1].to_int()
  let b2 = self.data[pos + 2].to_int()
  let b3 = self.data[pos + 3].to_int()
  let bits = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
  Float::reinterpret_from_int(bits)
}

///|
/// Read f64 (IEEE 754, little-endian)
fn Parser::read_f64(self : Parser) -> Double raise ParserError {
  let pos = self.pos
  if pos > self.data.length() - 8 {
    for _ in 0..<8 {
      self.read_byte() |> ignore
    }
    abort("unreachable")
  }
  self.charge(8L)
  self.pos = pos + 8
  let b0 = self.data[pos].to_int().to_int64()
  let b1 = self.data[pos + 1].to_int().to_int64()
  let b2 = self.data[pos + 2].to_int().to_int64()
  let b3 = self.data[pos + 3].to_int().to_int64()
  let b4 = self.data[pos + 4].to_int().to_int64()
  let b5 = self.data[pos + 5].to_int().to_int64()
  let b6 = self.data[pos + 6].to_int().to_int64()
  let b7 = self.data[pos + 7].to_int().to_int64()
  let bits = b0 |
    (b1 << 8) |
    (b2 << 16) |
    (b3 << 24) |
    (b4 << 32) |
    (b5 << 40) |
    (b6 << 48) |
    (b7 << 56)
  Int64::reinterpret_as_double(bits)
}

///|
/// Read a UTF-8 string with validation
fn Parser::read_string(self : Parser) -> String raise ParserError {
  let len = self.read_u32()
  let start = self.pos
  self.skip(len)
  @utf8.decode(self.data[start:self.pos], ignore_bom=false) catch {
    _ => raise ParseError("malformed UTF-8 encoding")
  }
}
