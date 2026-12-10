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
        (
          #|package test:handles;
          #|interface handles {
          #|  resource file;
          $|  f: func(x: \{name}<\{args}>);
          #|}
        ),
      )
      try @wit.encode_wit_component_wasm({ root: pkg, deps: [], }) catch {
        EncodeError(message) => assert_eq(message, expected)
        err => fail(err.to_string())
      } noraise {
        _ => fail("accepted \{name}<\{args}>")
      }
    }
  }
}

///|
test "local definition order includes a referenced bare alias before its users" {
  let src =
    #|package example:order;
    #|interface data {
    #|  type messages = list<message>;
    #|  variant message { packet(packet), end }
    #|  record packet { payload: element }
    #|  type element = u32;
    #|  send: func(items: messages);
    #|}
  let wat = @wit.format_wit_component_wat({
    root: @wit.parse_package(src),
    deps: [],
  })
  let definitions =
    #|  (type u32)
    #|  (export "element" (type (eq 0)))
    #|  (type (record (field "payload" 1)))
    #|  (export "packet" (type (eq 2)))
    #|  (type (variant (case "packet" 3) (case "end")))
    #|  (export "message" (type (eq 4)))
    #|  (type (list 5))
    #|  (export "messages" (type (eq 6)))
  assert_true(wat.contains(definitions), msg=wat)
}

///|
test "owned and borrowed resources survive two renamed use declarations" {
  let src =
    #|package example:lib;
    #|interface base { resource file; }
    #|interface middle { use base.{file as handle}; }
    #|interface client {
    #|  use middle.{handle as entry};
    #|  exchange: func(x: borrow<entry>) -> entry;
    #|}
  let lib = @wit.parse_package(src)
  let root = @wit.parse_package(
    "package example:app; world service { export example:lib/client; }",
  )
  let world = @wit.resolve_package(root, [lib])
  let world_bytes = @wit.encode_wit_component_wasm(world)
  @validator.validate_component(@component.parse_component(world_bytes))
  let wat = @wit.format_wit_component_wat(world)
  assert_true(wat.contains("(own "), msg=wat)
  assert_true(wat.contains("(borrow "), msg=wat)

  let package_bytes = @wit.encode_wit_component_wasm(
    @wit.resolve_package(lib, []),
  )
  let decoded = @wit.decode_wit_package_from_component_strict(package_bytes)
  assert_true(
    @wit.format_package(decoded).contains(
      "exchange: func(x: borrow<entry>) -> entry",
    ),
  )
}
