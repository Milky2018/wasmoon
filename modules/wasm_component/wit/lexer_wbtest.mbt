///|
test "token positions after multiline trivia and strings use UTF-16 columns" {
  let tokens = lex_tokens(
    "/* one\n**/\tpackage-x -> - \"😺\n😀\" / // tail\r\nworld",
  )
  assert_eq(tokens.map(t => (t.line, t.col)), [
    (2, 5),
    (2, 15),
    (2, 18),
    (2, 20),
    (3, 5),
    (4, 1),
  ])
  assert_true(tokens[0].kind is Ident("package-x"))
  assert_true(tokens[1].kind is Arrow)
  assert_true(tokens[2].kind is Dash)
  assert_true(tokens[3].kind is StrLit("😺\n😀"))
  assert_true(tokens[4].kind is Slash)
  assert_true(tokens[5].kind is KwWorld)
}

///|
test "lexer distinguishes truncated strings, escapes and block comments" {
  for
    (source, expected) in [
      ("\"abc", "unterminated string literal"),
      ("\"abc\\", "unsupported string escape"),
      ("/*/", "unterminated block comment"),
    ] {
    let message = try {
      lex_tokens(source) |> ignore
      ""
    } catch {
      LexError(message~, ..) => message
      err => fail(err.to_string())
    }
    assert_eq(message, expected)
  }
}
