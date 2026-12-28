///|
#inline
fn Parser::read_leb128_u32(self : Parser) -> Int32 raise ParserError {
  let pos = self.pos
  if pos < self.data.length() {
    let b0 = self.data[pos].to_int()
    if (b0 & 0x80) == 0 {
      if self.admit_work is None {
        let next = self.remaining_work - 1L
        if next < 0L {
          raise WorkLimitExceeded
        }
        self.remaining_work = next
      } else {
        self.charge(1L)
      }
      self.pos = pos + 1
      return b0
    }
  }
  @binary.read_u32(self, Parser::read_byte, () => LEB128TooLarge)
}

///|
#inline
fn Parser::read_leb128_i32(self : Parser) -> Int32 raise ParserError {
  let pos = self.pos
  if pos < self.data.length() {
    let b0 = self.data[pos].to_int()
    if (b0 & 0x80) == 0 {
      if self.admit_work is None {
        let next = self.remaining_work - 1L
        if next < 0L {
          raise WorkLimitExceeded
        }
        self.remaining_work = next
      } else {
        self.charge(1L)
      }
      self.pos = pos + 1
      return if (b0 & 0x40) != 0 { b0 | -128 } else { b0 }
    }
  }
  @binary.read_s32(self, Parser::read_byte, () => LEB128TooLarge)
}

///|
#inline
fn Parser::read_leb128_i64(self : Parser) -> Int64 raise ParserError {
  let pos = self.pos
  if pos < self.data.length() {
    let b0 = self.data[pos].to_int()
    if (b0 & 0x80) == 0 {
      if self.admit_work is None {
        let next = self.remaining_work - 1L
        if next < 0L {
          raise WorkLimitExceeded
        }
        self.remaining_work = next
      } else {
        self.charge(1L)
      }
      self.pos = pos + 1
      return (if (b0 & 0x40) != 0 { b0 | -128 } else { b0 }).to_int64()
    }
  }
  @binary.read_s64(self, Parser::read_byte, () => LEB128TooLarge)
}

///|
#inline
fn Parser::read_leb128_u64(self : Parser) -> Int64 raise ParserError {
  let pos = self.pos
  if pos < self.data.length() {
    let b0 = self.data[pos].to_int()
    if (b0 & 0x80) == 0 {
      if self.admit_work is None {
        let next = self.remaining_work - 1L
        if next < 0L {
          raise WorkLimitExceeded
        }
        self.remaining_work = next
      } else {
        self.charge(1L)
      }
      self.pos = pos + 1
      return b0.to_int64()
    }
  }
  @binary.read_u64(self, Parser::read_byte, () => LEB128TooLarge)
}
