///|
fn wrapper(
  full : String,
  ty~ : @component.TypeDef = InstanceTypeEmpty,
) -> @component.ComponentSection {
  Type([ComponentType([Type(ty), Export(full, [], InstanceType(0))])])
}

///|
fn wrapper_export(name : Bytes, idx : Int32) -> @component.ComponentSection {
  Export([
    {
      name: Plain(name),
      attributes: [],
      sortidx: { sort: Type, idx, },
      desc: None,
    },
  ])
}

///|
fn rejects(
  sections : Array[@component.ComponentSection],
  reason : String,
) -> Unit raise {
  let bytes = @component.encode_component_sections(sections)
  try @wit.decode_wit_package_from_component_strict(bytes) catch {
    DecodeError(message) => assert_true(message.contains(reason), msg=message)
    err => fail("expected DecodeError, got \{err}")
  } noraise {
    _ => fail("expected strict decoding to reject this component")
  }
}

///|
test "strict decoding requires a type export for each wrapper in index order" {
  let a = wrapper("example:pkg/a")
  let b = wrapper("example:pkg/b")
  let first = wrapper_export(b"a", 0)
  rejects([], "at least one")
  rejects([a], "plain type export")
  for idx in [0, 1, 4, 99] {
    rejects([a, first, b, wrapper_export(b"b", idx)], "expected wrapper type 2")
  }
  rejects([a, b, first], "plain type export")
  rejects([Type([DefValType(U32)]), first], "single WIT package wrapper")
  let non_type : @component.ComponentSection = Export([
    {
      name: Plain(b"f"),
      attributes: [],
      sortidx: { sort: Func, idx: 0, },
      desc: None,
    },
  ])
  rejects([a, first, b, non_type], "plain type export")
  rejects([a, first, Custom(b"\x01x")], "single WIT package wrapper")
  rejects([Type([ComponentType([])]), first], "named instance or component")
  let partial = @wit.decode_wit_package_from_component(
    @component.encode_component_sections([a, first, b, wrapper_export(b"b", 99)]),
  )
  inspect(partial.items.length(), content="1")
}

///|
test "strict decoding requires unique qualified declarations with a single identity" {
  let first = wrapper_export(b"a", 0)
  let second = wrapper_export(b"b", 2)
  let a = wrapper("example:pkg/a")
  rejects([wrapper("a"), first], "qualified name")
  rejects([wrapper("example:pkg/b"), first], "qualified name")
  rejects([a, first, a, wrapper_export(b"a", 2)], "duplicate")
  for full in ["example:other/b", "example:pkg/b@1.0.0"] {
    rejects([a, first, wrapper(full), second], "package name or version")
  }
  rejects(
    [
      wrapper("example:pkg/a@1.0.0"),
      first,
      wrapper("example:pkg/b@2.0.0"),
      second,
    ],
    "package name or version",
  )
}

///|
test "strict decoding rejects unresolved and opaque types while display decoding preserves its placeholder" {
  let full = "example:pkg/a"
  let exp = wrapper_export(b"a", 0)
  let unresolved = wrapper(
    full,
    ty=InstanceType([Export("broken", [], FuncType(2))]),
  )
  rejects([unresolved, exp], "validating WIT package component")
  let outer : @component.ComponentSection = Type([
    ComponentType([
      Type(DefValType(U32)),
      Type(
        InstanceType([AliasOuter(0x03, 1, 0), Export("number", [], Type(Eq(0)))]),
      ),
      Export(full, [], InstanceType(1)),
    ]),
  ])
  let inline_variant = wrapper(
    full,
    ty=InstanceType([
      Type(Variant([{ label: "x", ty: None, refines: None, }])),
      Type(List(TypeIdx(0))),
      Export("values", [], Type(Eq(1))),
    ]),
  )
  for
    (section, reason) in [
      (outer, "outer 1 0"),
      (inline_variant, "validating WIT package component"),
    ] {
    let sections = [section, exp]
    let recovered = @wit.decode_wit_package_from_component(
      @component.encode_component_sections(sections),
    )
    assert_true(@wit.format_package(recovered).contains("other"))
    rejects(sections, reason)
  }
}

///|
test "strict decoding compares world interface signatures against the recovered declarations" {
  let a = wrapper("example:pkg/a")
  let w : @component.ComponentSection = Type([
    ComponentType([
      Type(
        ComponentType([
          Type(InstanceType([Export("ghost", [], Type(SubResource))])),
          Export("example:pkg/a", [], InstanceType(0)),
        ]),
      ),
      Export("example:pkg/w", [], ComponentType(0)),
    ]),
  ])
  let sections = [a, wrapper_export(b"a", 0), w, wrapper_export(b"w", 2)]
  @validator.validate_component(
    @component.parse_component(@component.encode_component_sections(sections)),
  )
  rejects(sections, "wrapper `w`")
}

///|
test "strict decoding accepts real types named other and preserves top-level wrapper order" {
  let b = wrapper(
    "example:pkg/b",
    ty=InstanceType([Type(DefValType(U32)), Export("other", [], Type(Eq(0)))]),
  )
  let bytes = @component.encode_component_sections([
    b,
    wrapper_export(b"b", 0),
    wrapper("example:pkg/a"),
    wrapper_export(b"a", 2),
  ])
  let strict = @wit.decode_wit_package_from_component_strict(bytes)
  let display = @wit.decode_wit_package_from_component(bytes)
  assert_eq(@wit.format_package(strict), @wit.format_package(display))
  assert_true(@wit.format_package(strict).contains("type other = u32"))
}

///|
test "strict decoding rejects interface dependencies absent from the binary package" {
  let root = @wit.parse_package(
    (
      #|package example:app;
      #|interface api { use dep:base/types@1.0.0.{counter}; }
    ),
  )
  let dep = @wit.parse_package(
    (
      #|package dep:base@1.0.0;
      #|interface types { type counter = u32; }
    ),
  )
  let bytes = @wit.encode_wit_component_wasm(@wit.resolve_package(root, [dep]))
  let component = @component.parse_component(bytes)
  @validator.validate_component(component)
  rejects(component.sections, "dep:base")
}

///|
test "strict decoding rejects a static resource function displayed as a freestanding function" {
  let api = wrapper(
    "example:pkg/api",
    ty=InstanceType([
      Export("stream", [], Type(SubResource)),
      Type(FuncType({ is_async: false, params: [], result: None, })),
      Export("[static]stream.reset", [], FuncType(1)),
    ]),
  )
  let sections = [api, wrapper_export(b"api", 0)]
  @validator.validate_component(
    @component.parse_component(@component.encode_component_sections(sections)),
  )
  rejects(sections, "recovered WIT package")
}

///|
test "strict world imports and exports require every interface function" {
  let file : @component.InstanceDecl = Export("file", [], Type(SubResource))
  let api : @component.TypeDef = InstanceType([
    file,
    Type(Borrow(0)),
    Type(
      FuncType({
        is_async: false,
        params: [{ label: "self", ty: TypeIdx(1), }],
        result: None,
      }),
    ),
    Export("[method]file.read", [], FuncType(2)),
    Type(FuncType({ is_async: false, params: [], result: None, })),
    Export("ping", [], FuncType(3)),
  ])
  for
    direction in [
      @component.ComponentDecl::Import("example:pkg/api", [], InstanceType(0)),
      Export("example:pkg/api", [], InstanceType(0)),
    ] {
    fn package_with_signature(
      signature : @component.TypeDef,
    ) -> Array[@component.ComponentSection] {
      [
        wrapper("example:pkg/api", ty=api),
        wrapper_export(b"api", 0),
        Type([
          ComponentType([
            Type(ComponentType([Type(signature), direction])),
            Export("example:pkg/w", [], ComponentType(0)),
          ]),
        ]),
        wrapper_export(b"w", 2),
      ]
    }
    let complete = @component.encode_component_sections(
      package_with_signature(api),
    )
    let decoded = @wit.decode_wit_package_from_component_strict(complete)
    assert_eq(
      @wit.format_package(decoded),
      @wit.format_package(@wit.decode_wit_package_from_component(complete)),
    )
    rejects(package_with_signature(InstanceTypeEmpty), "wrapper `w`")
    let missing_method : @component.TypeDef = InstanceType([
      file,
      Type(FuncType({ is_async: false, params: [], result: None, })),
      Export("ping", [], FuncType(1)),
    ])
    rejects(package_with_signature(missing_method), "wrapper `w`")
  }
}

///|
test "strict package identity accepts only complete semantic versions" {
  let exp = wrapper_export(b"a", 0)
  for ver in ["1", "0.1", "01.2.3", "1.2.3-01", "1.2.3-rc..1", "1.2.3+"] {
    rejects([wrapper("example:pkg/a@" + ver), exp], "version")
  }
  for ver in ["1.0.0", "1.2.3-rc.1+001"] {
    let bytes = @component.encode_component_sections([
      wrapper("example:pkg/a@" + ver),
      exp,
    ])
    assert_eq(
      @wit.decode_wit_package_from_component_strict(bytes).version,
      Some(ver),
    )
  }
}

///|
test "strict decoding verifies either order of functions and resource methods" {
  let resource = "resource file { read: func(); }"
  let func = "ping: func();"
  for
    body in [
      func + resource,
      resource + func,
      "resource empty;" +
      func +
      resource +
      "resource tail; resource dir { open: func(); }",
    ] {
    let src = "package example:pkg; interface api { " +
      body +
      " } world w { export api; }"
    let bytes = @wit.encode_wit_component_wasm(
      @wit.resolve_package(@wit.parse_package(src), []),
    )
    let pkg = @wit.decode_wit_package_from_component_strict(bytes)
    assert_eq(
      @wit.encode_wit_component_wasm(@wit.resolve_package(pkg, [])),
      bytes,
    )
  }
}

///|
test "strict decoding validates WIT map keys" {
  fn map_sections(
    key : @component.PrimValType,
  ) -> Array[@component.ComponentSection] {
    [
      wrapper(
        "example:pkg/api",
        ty=InstanceType([
          Type(MapType(Prim(key), Prim(F32))),
          Export("prices", [], Type(Eq(0))),
        ]),
      ),
      wrapper_export(b"api", 0),
    ]
  }
  let invalid_keys : Array[@component.PrimValType] = [F32, F64]
  for key in invalid_keys {
    rejects(map_sections(key), "map key")
  }
  let valid_keys : Array[@component.PrimValType] = [
    Bool,
    U8,
    U16,
    U32,
    U64,
    S8,
    S16,
    S32,
    S64,
    Char,
    String,
  ]
  for key in valid_keys {
    let bytes = @component.encode_component_sections(map_sections(key))
    let pkg = @wit.decode_wit_package_from_component_strict(bytes)
    assert_eq(
      @wit.encode_wit_component_wasm(@wit.resolve_package(pkg, [])),
      bytes,
    )
  }
}

///|
test "strict decoding distinguishes owned handle aliases from resource aliases" {
  for rhs in ["own<file>", "file"] {
    let decl = "type held = " + rhs + ";"
    let src = "package example:pkg; interface api { resource file; " +
      decl +
      " send: func(x: held); }"
    let bytes = @wit.encode_wit_component_wasm(
      @wit.resolve_package(@wit.parse_package(src), []),
    )
    let pkg = @wit.decode_wit_package_from_component_strict(bytes)
    assert_true(@wit.format_package(pkg).contains(decl))
    assert_eq(
      @wit.encode_wit_component_wasm(@wit.resolve_package(pkg, [])),
      bytes,
    )
  }
}

///|
test "strict decoding rejects handles nested in map values" {
  for
    payload in [
      "file", "own<file>", "borrow<file>", "future<u32>", "stream<u32>", "error-context",
      "s64",
    ] {
    let src =
      #|package example:pkg;
      #|interface base {
      $|  resource file; variant cell { empty, data(\{payload}) } record entry { value: option<cell> }
      #|}
      #|interface api { use base.{entry as row}; type table = map<string, row>; }
    let pkg = @wit.parse_package(src)
    let bytes = @wit.encode_wit_component_wasm({ root: pkg, deps: [], })
    if payload == "s64" {
      let decoded = @wit.decode_wit_package_from_component_strict(bytes)
      assert_eq(
        @wit.encode_wit_component_wasm(@wit.resolve_package(decoded, [])),
        bytes,
      )
    } else {
      rejects(@component.parse_component(bytes).sections, "map value")
    }
  }
}

///|
test "strict decoding preserves reserved WIT names and error-context types" {
  let src =
    #|package %from:example;
    #|interface %map {
    #|  type %error-context = u32;
    #|  type %own = error-context;
    #|  %static: func(%constructor: %error-context) -> %own;
    #|}
  let resolved = @wit.resolve_package(@wit.parse_package(src), [])
  let bytes = @wit.encode_wit_component_wasm(resolved)
  let pkg = @wit.decode_wit_package_from_component_strict(bytes)
  let formatted = @wit.format_package(pkg)
  assert_eq(formatted, @wit.format_package(resolved.root))
  for
    expected in [
      "package %from:example;", "interface %map {", "type %error-context = u32;",
      "type %own = error-context;", "%static: func(%constructor: %error-context) -> %own;",
    ] {
    assert_true(formatted.contains(expected), msg=formatted)
  }
  assert_eq(
    @wit.encode_wit_component_wasm(
      @wit.resolve_package(@wit.parse_package(formatted), []),
    ),
    bytes,
  )
}

///|
test "borrow and char restrictions survive interface type aliases" {
  for
    (use_site, reason) in [
      ("get: func() -> ref;", "borrow"),
      ("get: func() -> option<ref>;", "borrow"),
      ("type letters = stream<letter>;", "stream<char>"),
      ("type pending = future<option<ref>>;", "borrow"),
      ("type chunks = stream<list<ref>>;", "borrow"),
    ] {
    let src =
      #|package example:pkg;
      #|interface base { resource file; type loan = borrow<file>; type ch = char; }
      #|interface mid { use base.{loan as ref, ch as letter}; }
      $|interface api { use mid.{ref, letter}; \{use_site} }
    let pkg = @wit.parse_package(src)
    let bytes = @wit.encode_wit_component_wasm({ root: pkg, deps: [], })
    let component = @component.parse_component(bytes)
    try @validator.validate_component(component) catch {
      err => assert_true(err.to_string().contains(reason), msg=err.to_string())
    } noraise {
      _ => fail("expected component validation to reject " + use_site)
    }
    rejects(component.sections, reason)
    try @wit.resolve_package(pkg, []) catch {
      ResolveError(message) =>
        assert_true(message.contains(reason), msg=message)
      err => fail(err.to_string())
    } noraise {
      _ => fail("expected resolve to reject " + use_site)
    }
  }
}

///|
test "owned async payloads and composite char payloads round trip" {
  let src =
    #|package example:pkg;
    #|interface base { resource file; type held = own<file>; type letter = char; }
    #|interface api {
    #|  use base.{held, letter};
    #|  type later = future<held>;
    #|  type batch = stream<option<letter>>;
    #|  type files = stream<held>;
    #|  send: func(x: held) -> later;
    #|}
  let resolved = @wit.resolve_package(@wit.parse_package(src), [])
  let bytes = @wit.encode_wit_component_wasm(resolved)
  let pkg = @wit.decode_wit_package_from_component_strict(bytes)
  assert_eq(
    @wit.encode_wit_component_wasm(@wit.resolve_package(pkg, [])),
    bytes,
  )
}

///|
test "world imports dependencies even when they are also exported" {
  let src =
    #|package example:pkg;
    #|interface a { resource r; }
    #|interface b {}
    #|interface z { use a.{r}; }
    #|world w { import b; import z; export a; }
  let resolved = @wit.resolve_package(@wit.parse_package(src), [])
  let bytes = @wit.encode_wit_component_wasm(resolved)
  let pkg = @wit.decode_wit_package_from_component_strict(bytes)
  assert_eq(@wit.format_package(pkg), @wit.format_package(resolved.root))
  assert_eq(
    @wit.encode_wit_component_wasm(@wit.resolve_package(pkg, [])),
    bytes,
  )
}

///|
test "an exported interface cannot inherit both instances of a dependency" {
  let interfaces =
    #|package example:pkg;
    #|interface a { resource r; }
    #|interface b { use a.{r}; }
    #|interface c { use a.{r}; use b.{r as x}; }
  for
    world in [
      "world w { export a; export c; }", "world w { export c; export a; }", "world w { export a; export c-inline: interface { use b.{r}; } }",
    ] {
    let pkg = @wit.parse_package(interfaces + "\n" + world)
    try @wit.resolve_package(pkg, []) catch {
      ResolveError(msg) => assert_true(msg.contains("example:pkg/a"), msg~)
      err => fail(err.to_string())
    } noraise {
      _ => fail("expected conflicting dependency sources")
    }
  }
  // Build the elaborated binary directly so strict decoding exercises its own
  // resolution step on the conflicting world.
  let pkg = @wit.parse_package(
    interfaces + "\nworld w { import a; import b; export a; export c; }",
  )
  let bytes = @wit.encode_wit_component_wasm({ root: pkg, deps: [], })
  rejects(@component.parse_component(bytes).sections, "example:pkg/a")
  for
    world in [
      "world w { use a.{r}; export a; }", "world w { import i: interface { use a.{r}; } export a; }",
    ] {
    let resolved = @wit.resolve_package(
      @wit.parse_package(interfaces + "\n" + world),
      [],
    )
    assert_true(@wit.format_package(resolved.root).contains("import a;"))
  }
  for
    world in [
      "world w { export c; }", "world w { export a; export b; export c; }",
    ] {
    let resolved = @wit.resolve_package(
      @wit.parse_package(interfaces + "\n" + world),
      [],
    )
    let encoded = @wit.encode_wit_component_wasm(resolved)
    let decoded = @wit.decode_wit_package_from_component_strict(encoded)
    assert_eq(@wit.format_package(decoded), @wit.format_package(resolved.root))
  }
}
