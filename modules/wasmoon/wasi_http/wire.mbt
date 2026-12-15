///|
#derive(Debug)
priv suberror HttpTransportError {
  HttpTransportError(Int32, String)
}

///|
priv struct HttpInput {
  reader : &@io.BinaryReader
  mut buffer : Bytes
  mut offset : Int32
  timeout : Int32?
  mut body_deadline : @async.Timer?
}

///|
async fn HttpInput::refill(self : HttpInput) -> Bool {
  async fn read_chunk() -> Bytes? {
    guard self.reader.peek() is Some(bytes) else { return None }
    Some(self.reader.read_exactly(Int32::min(bytes.length(), 65536)))
  }

  let result = if self.body_deadline is Some(timer) {
    let mut chunk = None
    @async.with_task_group(async fn(group) {
      group.spawn_bg(no_wait=true, async fn() {
        timer.wait()
        raise HttpTransportError(9, "HTTP body progress timeout")
      })
      chunk = read_chunk()
    })
    chunk
  } else {
    match self.timeout {
      Some(millis) =>
        @async.with_timeout(
          millis,
          read_chunk,
          error=HttpTransportError(9, "HTTP read timeout"),
        )
      None => read_chunk()
    }
  }
  guard result is Some(bytes) else { return false }
  self.buffer = bytes
  self.offset = 0
  true
}

///|
async fn HttpInput::read(self : HttpInput, maximum : Int32) -> Bytes? {
  if self.offset == self.buffer.length() && !self.refill() {
    return None
  }
  let count = Int32::min(maximum, self.buffer.length() - self.offset)
  let bytes = self.buffer[self.offset:self.offset + count].to_owned()
  self.offset += count
  Some(bytes)
}

///|
async fn HttpInput::line(self : HttpInput) -> BytesView {
  let mut partial : Buffer? = None
  while self.offset < self.buffer.length() || self.refill() {
    let window = self.buffer[self.offset:]
    let lf = window.find(b"\n")
    let count = lf.unwrap_or(window.length())
    // The line budget includes CR but excludes LF.
    if count + partial.map(b => b.length()).unwrap_or(0) > 65536 {
      raise HttpTransportError(26, "HTTP line limit exceeded")
    }
    self.offset += count
    if lf is None {
      let buf = partial.unwrap_or_else(fn() { Buffer() })
      buf.write_bytesview(window)
      partial = Some(buf)
      continue
    }
    self.offset += 1
    let line = if partial is Some(buf) {
      buf.write_bytesview(window[:count])
      buf.to_bytes()[:]
    } else {
      window[:count]
    }
    guard line.strip_suffix(b"\r") is Some(content) else {
      raise HttpTransportError(35, "HTTP requires CRLF")
    }
    return content
  }
  raise HttpTransportError(25, "unexpected end of HTTP message")
}

///|
fn ascii_text(bytes : BytesView) -> String raise {
  for byte in bytes {
    if byte >= 128 {
      raise HttpTransportError(35, "non-ASCII HTTP syntax")
    }
  }
  @utf8.decode(bytes)
}

///|
async fn HttpInput::fields(self : HttpInput) -> HttpFields {
  let entries : Array[(String, Bytes)] = []
  let mut total = 0
  while true {
    let line = self.line()
    if line.is_empty() {
      return { entries, immutable: true, }
    }
    total += line.length() + 2
    if total > 65536 || entries.length() >= 1024 {
      raise HttpTransportError(26, "HTTP field section limit exceeded")
    }
    guard line.find(b":") is Some(colon) && colon > 0 else {
      raise HttpTransportError(35, "invalid HTTP field")
    }
    let name = ascii_text(line[:colon])
    if !field_token(name) {
      raise HttpTransportError(35, "invalid HTTP field name")
    }
    let mut start = colon + 1
    let mut end = line.length()
    while start < end && (line[start] == 32 || line[start] == 9) {
      start += 1
    }
    while end > start && (line[end - 1] == 32 || line[end - 1] == 9) {
      end -= 1
    }
    let value = line[start:end].to_owned()
    if !field_valid(value) {
      raise HttpTransportError(35, "invalid HTTP field value")
    }
    entries.push((name, value))
  }
  abort("unreachable")
}

///|
priv enum HttpFraming {
  Length(Int64)
  Chunked
  UntilClose
}

///|
fn decimal_length(text : String) -> Int64 raise {
  if text.is_empty() {
    raise HttpTransportError(35, "empty content length")
  }
  let mut result = 0L
  for char in text {
    if !(char is ('0'..<='9')) {
      raise HttpTransportError(35, "invalid content length")
    }
    let digit = (char.to_int() - 48).to_int64()
    if result > (0x7fffffffffffffffL - digit) / 10L {
      raise HttpTransportError(35, "content length overflow")
    }
    result = result * 10L + digit
  }
  result
}

///|
fn message_framing(
  fields : HttpFields,
  response~ : Bool,
  no_body~ : Bool,
) -> HttpFraming raise {
  if no_body {
    return Length(0L)
  }
  let encodings = fields.get("transfer-encoding")
  let lengths = fields.get("content-length")
  if !encodings.is_empty() {
    if !lengths.is_empty() ||
      encodings.length() != 1 ||
      ascii_text(encodings[0]).to_lower() != "chunked" {
      raise HttpTransportError(35, "ambiguous or unsupported HTTP framing")
    }
    return Chunked
  }
  let mut length : Int64? = None
  for value in lengths {
    for part in ascii_text(value).split(",") {
      let current = decimal_length(part.trim().to_owned())
      if length is Some(previous) && previous != current {
        raise HttpTransportError(35, "conflicting content lengths")
      }
      length = Some(current)
    }
  }
  match length {
    Some(value) => Length(value)
    None => if response { UntilClose } else { Length(0L) }
  }
}

///|
fn chunk_length(line : BytesView) -> Int64 raise {
  let mut index = 0
  let mut length = 0L
  while index < line.length() {
    let digit = match line[index] {
      b'0'..<=b'9' => line[index].to_int() - 48
      b'a'..<=b'f' => line[index].to_int() - 87
      b'A'..<=b'F' => line[index].to_int() - 55
      _ => break
    }
    if length > (0x7fffffffffffffffL - digit.to_int64()) / 16L {
      raise HttpTransportError(35, "chunk size overflow")
    }
    length = length * 16L + digit.to_int64()
    index += 1
  }
  if index == 0 {
    raise HttpTransportError(35, "invalid chunk size")
  }
  while index < line.length() {
    while index < line.length() && (line[index] == 32 || line[index] == 9) {
      index += 1
    }
    if index >= line.length() || line[index] != 59 {
      raise HttpTransportError(35, "invalid chunk extension")
    }
    index += 1
    while index < line.length() && (line[index] == 32 || line[index] == 9) {
      index += 1
    }
    let start = index
    while index < line.length() && chunk_token_byte(line[index]) {
      index += 1
    }
    if index == start {
      raise HttpTransportError(35, "missing chunk extension name")
    }
    let after_name = index
    while index < line.length() && (line[index] == 32 || line[index] == 9) {
      index += 1
    }
    if index >= line.length() || line[index] != 61 {
      // Whitespace belongs to the next extension's leading BWS.
      index = after_name
      continue
    }
    index += 1
    while index < line.length() && (line[index] == 32 || line[index] == 9) {
      index += 1
    }
    if index < line.length() && line[index] == 34 {
      index += 1
      while index < line.length() && line[index] != 34 {
        if line[index] == 92 {
          index += 1
          if index >= line.length() {
            raise HttpTransportError(35, "truncated quoted extension")
          }
        }
        if (line[index] < 32 && line[index] != 9) || line[index] == 127 {
          raise HttpTransportError(35, "invalid quoted extension")
        }
        index += 1
      }
      if index >= line.length() {
        raise HttpTransportError(35, "unterminated quoted extension")
      }
      index += 1
    } else {
      let start = index
      while index < line.length() && chunk_token_byte(line[index]) {
        index += 1
      }
      if index == start {
        raise HttpTransportError(35, "missing chunk extension value")
      }
    }
  }
  length
}

///|
fn chunk_token_byte(byte : Byte) -> Bool {
  byte
  is (b'a'..<=b'z'
  | b'A'..<=b'Z'
  | b'0'..<=b'9'
  | b'!'
  | b'#'
  | b'$'
  | b'%'
  | b'&'
  | b'\''
  | b'*'
  | b'+'
  | b'-'
  | b'.'
  | b'^'
  | b'_'
  | b'`'
  | b'|'
  | b'~')
}

///|
async fn HttpInput::body(
  self : HttpInput,
  framing : HttpFraming,
  consume : async (Bytes) -> Unit,
) -> HttpFields {
  let mut remaining = match framing {
    Length(n) => n
    _ => 0L
  }
  while true {
    if framing is Chunked && remaining == 0L {
      remaining = chunk_length(self.line())
      if remaining == 0L {
        let trailers = self.fields()
        for entry in trailers.entries {
          if field_forbidden(entry.0) ||
            ["content-length", "host", "trailer"].contains(entry.0.to_lower()) {
            raise HttpTransportError(35, "forbidden trailer")
          }
        }
        return trailers
      }
    }
    if framing is Length(_) && remaining == 0L {
      return HttpFields::from_list().unwrap()
    }
    let count = if framing is UntilClose {
      65536
    } else {
      Int64::min(remaining, 65536L).to_int()
    }
    guard self.read(count) is Some(bytes) else {
      if framing is UntilClose {
        return HttpFields::from_list().unwrap()
      }
      raise HttpTransportError(25, "truncated HTTP body")
    }
    consume(bytes)
    // Only body data advances the response deadline, never chunk framing.
    // Start the next budget after delivery so consumer backpressure is excluded.
    if !bytes.is_empty() && self.body_deadline is Some(_) {
      self.body_deadline = self.timeout.map(millis => Timer(millis))
    }
    if !(framing is UntilClose) {
      remaining -= bytes.length().to_int64()
    }
    if framing is Chunked && remaining == 0L {
      if !self.line().is_empty() {
        raise HttpTransportError(35, "invalid chunk terminator")
      }
    }
  }
  abort("unreachable")
}

///|
async fn write_fields(writer : &@io.BinaryWriter, fields : HttpFields) -> Unit {
  for entry in fields.entries {
    if !field_token(entry.0) || !field_valid(entry.1) {
      raise HttpTransportError(35, "invalid outgoing HTTP field")
    }
    writer.write(@utf8.encode(entry.0))
    writer.write(b": ")
    writer.write(entry.1)
    writer.write(b"\r\n")
  }
}
