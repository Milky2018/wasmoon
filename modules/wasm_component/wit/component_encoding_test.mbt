///|
test "owned and borrowed handles for the same resource have distinct encodings" {
  let src =
    #|package test:handles;
    #|interface handles {
    #|  resource file;
    #|  exchange: func(input: borrow<file>) -> own<file>;
    #|}
  let pkg = @wit.parse_package(src)
  let wat = @wit.format_wit_component_wat({ root: pkg, deps: [], })
  assert_true(wat.contains("(borrow 0)"))
  assert_true(wat.contains("(own 0)"))
}

///|
test "resource handle constructors distinguish invalid arguments" {
  for name in ["borrow", "own"] {
    for
      (args, expected) in [
        ("", "\{name}<T> requires exactly one type argument"),
        ("file, file", "\{name}<T> requires exactly one type argument"),
        ("list<u8>", "\{name}<> expects a type identifier"),
        ("missing", "unknown type `missing` in \{name}<>"),
      ] {
      let pkg = @wit.parse_package(
        "package test:handles; interface handles { resource file; f: func(x: \{name}<\{args}>); }",
      )
      try @wit.encode_wit_component_wasm({ root: pkg, deps: [], }) catch {
        Error(message) => assert_eq(message, expected)
      } noraise {
        _ => fail("accepted \{name}<\{args}>")
      }
    }
  }
}
