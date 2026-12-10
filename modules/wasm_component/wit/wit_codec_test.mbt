///|
/// Structured `WitError` diagnostics and WIT <-> Component binary round-trip tests.

///|
test "WIT lexer and parser report structured line/col errors" {
  // Unterminated block comment reports exact starting line and column.
  try @wit.parse_package("package a:b;\n  /* open comment") catch {
    LexError(line~, col~, message~) => {
      inspect(line, content="2")
      inspect(col, content="3")
      assert_true(message.contains("unterminated block comment"))
    }
    err => fail("expected LexError, got \{err}")
  } noraise {
    _ => fail("expected LexError on unterminated block comment")
  }

  // Unexpected character reports exact line and column.
  try @wit.parse_package("package a:b;\ninterface i {\n  #\n}") catch {
    LexError(line~, col~, message~) => {
      inspect(line, content="3")
      inspect(col, content="3")
      assert_true(message.contains("unexpected character"))
    }
    err => fail("expected LexError, got \{err}")
  } noraise {
    _ => fail("expected LexError on '#'")
  }

  // Syntax error reports ParseError with line and column.
  try
    @wit.parse_package(
      "package a:b;\ninterface i {\n  record r {\n    x: \n  }\n}",
    )
  catch {
    ParseError(line~, col~, message~) => {
      debug_inspect(line, content="Some(5)")
      debug_inspect(col, content="Some(3)")
      assert_true(message.length() > 0)
    }
    err => fail("expected ParseError, got \{err}")
  } noraise {
    _ => fail("expected ParseError")
  }

  // Semantic resolution failure reports ResolveError.
  let unresolved_pkg = @wit.parse_package(
    "package a:b;\ninterface i { f: func(x: missing-type); }",
  )
  try @wit.resolve_package(unresolved_pkg, []) catch {
    ResolveError(msg) => assert_true(msg.contains("missing-type"))
    err => fail("expected ResolveError, got \{err}")
  } noraise {
    _ => fail("expected ResolveError")
  }
}

///|
test "WIT -> Component WASM -> validate -> WIT -> format round-trips resources, ADTs, and async types" {
  let src =
    #|package demo:storage@1.2.0;
    #|
    #|interface types {
    #|  flags perms {
    #|    read,
    #|    write,
    #|  }
    #|
    #|  enum status {
    #|    ok,
    #|    busy,
    #|  }
    #|
    #|  record meta {
    #|    size: u64,
    #|    perms: perms,
    #|  }
    #|
    #|  variant event {
    #|    opened(meta),
    #|    status-changed(status),
    #|    closed,
    #|  }
    #|
    #|  resource blob {
    #|    size: func() -> u64;
    #|    read-chunk: async func(max-bytes: u32) -> list<u8>;
    #|  }
    #|
    #|  open-blob: func(init: list<u8>) -> blob;
    #|  merge-blobs: func(a: borrow<blob>, b: borrow<blob>) -> result<blob, string>;
    #|}
    #|
    #|interface streams {
    #|  use types.{meta, event, blob};
    #|  watch: func(target: borrow<blob>) -> tuple<stream<event>, future<result<meta, string>>>;
    #|}
    #|
    #|world service {
    #|  import types;
    #|  export streams;
    #|}
  let resolved = @wit.resolve_package(@wit.parse_package(src), [])
  let wasm = @wit.encode_wit_component_wasm(resolved)
  let comp = @component.parse_component(wasm) catch {
    e => fail("encoded WIT component failed binary parse: \{e}")
  }
  @validator.validate_component(comp) catch {
    e => fail("encoded WIT component failed validation: \{e}")
  }

  let decoded = @wit.decode_wit_package_from_component(wasm)
  let formatted = @wit.format_package(decoded)
  let strict = @wit.decode_wit_package_from_component_strict(wasm)
  assert_eq(@wit.format_package(strict), formatted)
  let re_resolved = @wit.resolve_package(@wit.parse_package(formatted), [])
  let re_wasm = @wit.encode_wit_component_wasm(re_resolved)
  assert_eq(re_wasm, wasm)
}

///|
test "WIT %-escaped keywords, bare resource handles, topological type aliases, and unit results" {
  let src =
    #|package demo:%use@0.1.0;
    #|
    #|interface %interface {
    #|  resource %resource {
    #|    %type: func() -> result<_, string>;
    #|  }
    #|
    #|  type top-alias = mid-alias;
    #|  type mid-alias = list<u32>;
    #|
    #|  record %record {
    #|    %flags: top-alias,
    #|    owned: %resource,
    #|  }
    #|
    #|  bounce: func(%in: %resource) -> result<%record>;
    #|  ping: func() -> result;
    #|}
    #|
    #|world %world {
    #|  export %interface;
    #|}
  let resolved = @wit.resolve_package(@wit.parse_package(src), [])
  let wasm = @wit.encode_wit_component_wasm(resolved)
  let comp = @component.parse_component(wasm) catch {
    e => fail("encoded WIT component failed binary parse: \{e}")
  }
  @validator.validate_component(comp) catch {
    e => fail("encoded WIT component failed validation: \{e}")
  }

  let decoded = @wit.decode_wit_package_from_component(wasm)
  let formatted = @wit.format_package(decoded)
  assert_true(formatted.contains("%resource"))
  assert_true(formatted.contains("%record"))
  let re_resolved = @wit.resolve_package(@wit.parse_package(formatted), [])
  let re_wasm = @wit.encode_wit_component_wasm(re_resolved)
  let re_comp = @component.parse_component(re_wasm)
  @validator.validate_component(re_comp)

  // Cyclic type aliases must fail cleanly with ResolveError.
  let cyclic_pkg = @wit.parse_package(
    "package a:b;\ninterface i { type a = b; type b = a; }",
  )
  try @wit.resolve_package(cyclic_pkg, []) catch {
    ResolveError(msg) => assert_true(msg.contains("recursive type definition"))
    err => fail("expected ResolveError on cyclic alias, got \{err}")
  } noraise {
    _ => fail("expected ResolveError on cyclic alias")
  }
}
