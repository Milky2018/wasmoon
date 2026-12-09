///|
/// S-expression tokenizer, parser, and formatter for Component Model WAT text.

///|
pub suberror ComponentTextError {
  ParseError(String)
  Unsupported(String)
}

///|
pub fn ComponentTextError::to_string(self : ComponentTextError) -> String {
  match self {
    ParseError(msg) => "parse error: \{msg}"
    Unsupported(msg) => "unsupported: \{msg}"
  }
}

///|
pub impl Show for ComponentTextError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
priv enum SExpr {
  Atom(String)
  Str(Bytes, String) // decoded literal bytes and original WAT spelling
  List(Array[SExpr])
}

///|
priv struct TextReader {
  input : String
  mut pos : Int32
}

///|
fn TextReader::TextReader(input : String) -> TextReader {
  { input, pos: 0, }
}

///|
fn TextReader::is_eof(self : TextReader) -> Bool {
  self.pos >= self.input.length()
}

///|
fn TextReader::peek_unit(self : TextReader) -> Int32? {
  if self.is_eof() {
    None
  } else {
    Some(self.input.code_unit_at(self.pos).to_int())
  }
}

///|
fn TextReader::peek_next_unit(self : TextReader) -> Int32? {
  if self.pos + 1 >= self.input.length() {
    None
  } else {
    Some(self.input.code_unit_at(self.pos + 1).to_int())
  }
}

///|
fn TextReader::next_unit(self : TextReader) -> Int32? {
  if self.is_eof() {
    None
  } else {
    let cu = self.input.code_unit_at(self.pos).to_int()
    self.pos += 1
    Some(cu)
  }
}

///|
fn TextReader::skip_block_comment(
  self : TextReader,
) -> Unit raise ComponentTextError {
  let mut depth = 1
  while depth > 0 {
    if self.is_eof() {
      raise ParseError("unterminated block comment")
    }
    let current = self.peek_unit()
    let next = self.peek_next_unit()
    if current == Some('(') && next == Some(';') {
      self.pos += 2
      depth += 1
      continue
    }
    if current == Some(';') && next == Some(')') {
      self.pos += 2
      depth -= 1
      continue
    }
    self.pos += 1
  }
}

///|
fn TextReader::skip_ws_and_comments(
  self : TextReader,
) -> Unit raise ComponentTextError {
  while !self.is_eof() {
    lexmatch self.input[self.pos:] with longest {
      (re"^[ \t\r\n]+|^;;[^\n]*" as trivia, after=_) =>
        self.pos += trivia.length()
      (re"^\(;", after=_) => {
        self.pos += 2
        self.skip_block_comment()
      }
      _ => break
    }
  }
}

///|
fn TextReader::read_string(self : TextReader) -> Bytes raise ComponentTextError {
  let start = self.pos
  self.next_unit() |> ignore // consume opening quote
  while self.next_unit() is Some(cu) {
    if cu == '"' {
      return @wat.parse_string_literal(self.input[start:self.pos].to_owned()) catch {
        error => raise ParseError(error.to_string())
      }
    }
    // Scan the boundary only; Core WAT owns escape and character validation.
    if cu == '\\' && self.next_unit() is None {
      raise ParseError("unterminated string escape")
    }
  }
  raise ParseError("unterminated string literal")
}

///|
fn TextReader::read_atom(self : TextReader) -> String raise ComponentTextError {
  lexmatch self.input[self.pos:] with longest {
    (re"^[^\"(); \t\r\n]+" as atom, after=_) => {
      self.pos += atom.length()
      if atom == "$" {
        raise ParseError("empty identifier")
      }
      atom.to_owned()
    }
    _ => raise ParseError("expected atom")
  }
}

///|
/// Recognize a component root without parsing its body.
pub fn is_component_wat(input : String) -> Bool raise ComponentTextError {
  let reader = TextReader(input)
  reader.skip_ws_and_comments()
  guard reader.next_unit() == Some('(') else { return false }
  reader.skip_ws_and_comments()
  guard reader.peek_unit() is Some(cu) && cu != '(' && cu != ')' && cu != '"' else {
    return false
  }
  reader.read_atom() == "component"
}

///|
fn parse_sexpr(reader : TextReader) -> SExpr raise ComponentTextError {
  reader.skip_ws_and_comments()
  let first = reader.peek_unit()
  if first is None {
    raise ParseError("unexpected end of input")
  }
  if first == Some('(') {
    reader.next_unit() |> ignore
    let list : Array[SExpr] = []
    while true {
      reader.skip_ws_and_comments()
      let next = reader.peek_unit()
      if next is None {
        raise ParseError("unterminated list")
      }
      if next == Some(')') {
        reader.next_unit() |> ignore
        return List(list)
      }
      list.push(parse_sexpr(reader))
    }
  }
  if first == Some(')') {
    raise ParseError("unexpected ')'")
  }
  if first == Some('$') && reader.peek_next_unit() == Some('"') {
    reader.next_unit() |> ignore
    let bytes = reader.read_string()
    if bytes.is_empty() {
      raise ParseError("empty identifier")
    }
    let decoded = @utf8.decode(bytes, ignore_bom=false) catch {
      _ => raise ParseError("quoted identifier must be valid UTF-8")
    }
    return Atom("$" + decoded)
  }
  if first == Some('"') {
    let start = reader.pos
    let text = reader.read_string()
    return Str(text, reader.input[start:reader.pos].to_owned())
  }
  Atom(reader.read_atom())
}

///|
fn expr_head_atom(expr : SExpr) -> String? {
  if expr is List(items) && items.length() > 0 && items[0] is Atom(name) {
    Some(name)
  } else {
    None
  }
}

///|
fn is_bare_wat_idchar(c : Char) -> Bool {
  let code = c.to_int()
  code >= 0x21 &&
  code <= 0x7e &&
  c != '"' &&
  c != '(' &&
  c != ')' &&
  c != ';' &&
  c != ',' &&
  c != '[' &&
  c != ']' &&
  c != '{' &&
  c != '}'
}

///|
fn format_wat_atom(text : String) -> String {
  if !text.has_prefix("$") {
    return text
  }
  let mut needs_quote = text.length() <= 1
  for c in text[1:] {
    if !is_bare_wat_idchar(c) {
      needs_quote = true
      break
    }
  }
  if !needs_quote {
    return text
  }
  let sb = StringBuilder::StringBuilder()
  sb.write_string("$\"")
  for c in text[1:] {
    match c {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => sb.write_char(c)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn sexpr_to_wat(expr : SExpr) -> String {
  match expr {
    Atom(text) => format_wat_atom(text)
    // Core strings are byte strings. Re-emitting decoded text would change
    // byte escapes (and allow invalid escapes to disappear before validation).
    Str(_, spelling) => spelling
    List(items) => {
      let out = StringBuilder::StringBuilder()
      out.write_char('(')
      for i in 0..<items.length() {
        if i > 0 {
          out.write_char(' ')
        }
        out.write_string(sexpr_to_wat(items[i]))
      }
      out.write_char(')')
      out.to_string()
    }
  }
}
