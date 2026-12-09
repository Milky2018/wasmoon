// Whitebox tests for WAT lexer

///|
test "numeric tokens preserve their spelling and stop at the separator" {
  for
    spelling in [
      "123", "-123", "0xff", "-0xff", "0x1.5p+3", "-0x1.921fb6p+2", "inf", "+inf",
      "-inf", "+nan", "-nan", "-nan:0x200000", "+nan:0x7fc00000", "3.14159", "-2.71828",
      "1.5e+10", "-0x0p+0", "nan", "nan:0x7f_ffff",
    ] {
    let lexer = Lexer::Lexer(spelling + " next")
    let token = lexer.next_token()
    assert_eq(token.token, Number(spelling))
    assert_eq(token.raw, spelling)
    assert_eq(lexer.next_token().token, Keyword("next"))
  }
  for spelling in ["nan:canonical", "nan:arithmetic", "nan:canonical-extra"] {
    assert_eq(Lexer::Lexer(spelling).next_token().token, Keyword(spelling))
  }
}

///|
test "next_token: nan without sign is Number" {
  let lexer = Lexer::Lexer("nan")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Number(\"nan\")")
}

///|
test "next_token: nan:payload without sign is Number" {
  let lexer = Lexer::Lexer("nan:0x1")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Number(\"nan:0x1\")")
}

///|
test "next_token: inf without sign is Number" {
  let lexer = Lexer::Lexer("inf")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Number(\"inf\")")
}

// ============================================================
// LocatedToken source position tests
// ============================================================

///|
test "LocatedToken: lparen position tracking" {
  let lexer = Lexer::Lexer("(module)")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="LParen")
  inspect(tok.span.start_line, content="1")
  inspect(tok.span.start_column, content="1")
  inspect(tok.span.end_line, content="1")
  inspect(tok.span.end_column, content="2")
  inspect(tok.raw, content="(")
}

///|
test "LocatedToken: keyword position tracking" {
  let lexer = Lexer::Lexer("(module)")
  (lexer.next_token() catch { _ => fail("unexpected error") }) |> ignore
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"module\")")
  inspect(tok.span.start_line, content="1")
  inspect(tok.span.start_column, content="2")
  inspect(tok.span.end_line, content="1")
  inspect(tok.span.end_column, content="8")
  inspect(tok.raw, content="module")
}

///|
test "LocatedToken: multiline position tracking" {
  let lexer = Lexer::Lexer(
    (
      #|(
      #|  module
      #|)
    ),
  )
  let lparen = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(lparen.span.start_line, content="1")
  inspect(lparen.span.start_column, content="1")
  let module_ = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(module_.span.start_line, content="2")
  inspect(module_.span.start_column, content="3")
  inspect(module_.span.end_line, content="2")
  inspect(module_.span.end_column, content="9")
  let rparen = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(rparen.span.start_line, content="3")
  inspect(rparen.span.start_column, content="1")
}

///|
test "LocatedToken: id position tracking" {
  let lexer = Lexer::Lexer("$myname")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Id(\"myname\")")
  inspect(tok.span.start_column, content="1")
  inspect(tok.span.end_column, content="8")
  inspect(tok.raw, content="$myname")
}

///|
test "LocatedToken: string position tracking" {
  let lexer = Lexer::Lexer("\"hello\"")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="String_(\"hello\")")
  inspect(tok.span.start_column, content="1")
  inspect(tok.span.end_column, content="8")
  inspect(tok.raw, content="\"hello\"")
}

///|
test "LocatedToken: number position tracking" {
  let lexer = Lexer::Lexer("12345")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Number(\"12345\")")
  inspect(tok.span.start_column, content="1")
  inspect(tok.span.end_column, content="6")
  inspect(tok.raw, content="12345")
}

///|
test "LocatedToken: to_loc conversion" {
  let lexer = Lexer::Lexer("  keyword")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  let loc = tok.to_loc()
  inspect(loc.line, content="1")
  inspect(loc.column, content="3")
}

// ============================================================
// Annotation skipping tests
// ============================================================

///|
test "annotation: simple annotation skipped" {
  let lexer = Lexer::Lexer("(@id) module")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  // The annotation should be skipped, next token is "module"
  inspect(tok.token, content="Keyword(\"module\")")
}

///|
test "annotation: annotation with content skipped" {
  let lexer = Lexer::Lexer("(@custom \"some content\") func")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"func\")")
}

///|
test "annotation: nested annotations skipped" {
  let lexer = Lexer::Lexer("(@outer (@inner)) keyword")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"keyword\")")
}

///|
test "annotation: multiple annotations skipped" {
  let lexer = Lexer::Lexer("(@a) (@b) (@c) global")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"global\")")
}

///|
test "annotation: annotation after lparen" {
  let lexer = Lexer::Lexer("((@a) module)")
  let lparen = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(lparen.token, content="LParen")
  let module_ = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(module_.token, content="Keyword(\"module\")")
}

///|
test "annotation: position after annotation" {
  let lexer = Lexer::Lexer("(@a) module")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  // After skipping annotation, position should be correct
  inspect(tok.span.start_column, content="6") // "module" starts at column 6
}

///|
test "annotation: annotation with string id" {
  let lexer = Lexer::Lexer("(@\"custom-id\") func")
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"func\")")
}

///|
test "annotation: annotation spanning multiple lines" {
  let lexer = Lexer::Lexer(
    (
      #|(@a
      #|  content
      #|) module
    ),
  )
  let tok = lexer.next_token() catch { _ => fail("unexpected error") }
  inspect(tok.token, content="Keyword(\"module\")")
  inspect(tok.span.start_line, content="3")
}
