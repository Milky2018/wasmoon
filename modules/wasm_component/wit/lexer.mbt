///|
/// Internal WIT lexical token representation and scanner.

///|
#derive(Eq)
priv enum TokenKind {
  Ident(String)
  IntLit(Int32)
  StrLit(String)
  KwPackage
  KwInterface
  KwWorld
  KwUse
  KwAs
  KwWith
  KwInclude
  KwType
  KwFunc
  KwImport
  KwExport
  KwRecord
  KwResource
  KwEnum
  KwFlags
  KwVariant
  KwTuple
  KwList
  KwOption
  KwResult
  KwBorrow
  KwFuture
  KwStream
  KwAsync
  LBrace
  RBrace
  LParen
  RParen
  LAngle
  RAngle
  Colon
  Semi
  Comma
  Dot
  Slash
  At
  Dash
  Plus
  Eq
  Arrow
}

///|
priv struct Token {
  kind : TokenKind
  escaped : Bool
  line : Int32
  col : Int32
}

///|
fn lex_tokens(src : String) -> Array[Token] raise WitError {
  let scanner = @lexbuf.StringScanner(src[:])
  let tokens : Array[Token] = []
  let mut line = 1
  let mut line_start = 0
  while scanner.cursor < src.length() {
    let start = scanner.cursor
    let col = start - line_start + 1
    let kind : TokenKind? = lexscan scanner with longest {
      re"^[ \t\r\n]+" => None
      re"^//[^\n]*" => None
      // WIT block comments terminate at the first closing delimiter.
      re"^/\*([^*]|\*+[^*/])*\*+/" => None
      re"^/\*" =>
        raise LexError(line~, col~, message="unterminated block comment")
      re"^%[A-Za-z_][A-Za-z_0-9\-]*" as raw => Some(Ident(raw[1:].to_owned()))
      re"^[A-Za-z_][A-Za-z_0-9\-]*" as name => Some(keyword_or_ident(name))
      re"^[0-9]+" as digits => {
        let mut value = 0
        for digit in digits {
          value = value * 10 + (digit.to_int() - '0'.to_int())
        }
        Some(IntLit(value))
      }
      re"^\"" => Some(StrLit(lex_string(scanner, line, col)))
      re"^[{]" => Some(LBrace)
      re"^[}]" => Some(RBrace)
      re"^\(" => Some(LParen)
      re"^\)" => Some(RParen)
      re"^<" => Some(LAngle)
      re"^>" => Some(RAngle)
      re"^:" => Some(Colon)
      re"^;" => Some(Semi)
      re"^," => Some(Comma)
      re"^\." => Some(Dot)
      re"^/" => Some(Slash)
      re"^@" => Some(At)
      re"^=" => Some(Eq)
      re"^\+" => Some(Plus)
      re"^->" => Some(Arrow)
      re"^-" => Some(Dash)
      _ => raise LexError(line~, col~, message="unexpected character")
    }
    if kind is Some(kind) {
      tokens.push({ kind, line, col, escaped: src.code_unit_at(start) == '%', })
    }
    for i in start..<scanner.cursor {
      if src.code_unit_at(i) == '\n' {
        line += 1
        line_start = i + 1
      }
    }
  }
  tokens
}

///|
fn keyword_or_ident(name : StringView) -> TokenKind {
  match name {
    "package" => KwPackage
    "interface" => KwInterface
    "world" => KwWorld
    "use" => KwUse
    "as" => KwAs
    "with" => KwWith
    "include" => KwInclude
    "type" => KwType
    "resource" => KwResource
    "enum" => KwEnum
    "flags" => KwFlags
    "variant" => KwVariant
    "func" => KwFunc
    "import" => KwImport
    "export" => KwExport
    "record" => KwRecord
    "tuple" => KwTuple
    "list" => KwList
    "option" => KwOption
    "result" => KwResult
    "borrow" => KwBorrow
    "future" => KwFuture
    "stream" => KwStream
    "async" => KwAsync
    _ => Ident(name.to_owned())
  }
}

///|
fn lex_string(
  scanner : @lexbuf.StringScanner,
  line : Int32,
  col : Int32,
) -> String raise WitError {
  let text = StringBuilder()
  while true {
    lexscan scanner {
      re"^\"" => break
      re"^[^\"\\]+" as chunk => text.write_view(chunk)
      re"^\\\"" => text.write_char('"')
      re"^\\\\" => text.write_char('\\')
      re"^\\n" => text.write_char('\n')
      re"^\\r" => text.write_char('\r')
      re"^\\t" => text.write_char('\t')
      re"^\\" =>
        raise LexError(line~, col~, message="unsupported string escape")
      _ => raise LexError(line~, col~, message="unterminated string literal")
    }
  }
  text.to_string()
}
