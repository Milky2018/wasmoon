///|
fn[T] wit_succeeds(body : () -> T raise) -> Bool {
  try body() catch {
    _ => false
  } noraise {
    _ => true
  }
}

///|
test "wit: resolve use from dependency interface" {
  let dep_src =
    #|package dep:types@1.0.0;
    #|
    #|interface t {
    #|  type a = u32;
    #|}
    #|
  let root_src =
    #|package root:pkg@0.1.0;
    #|
    #|interface i {
    #|  use dep:types/t@1.0.0.{a};
    #|  f: func(x: a);
    #|}
    #|
  let dep = @wit.parse_package(dep_src) catch { _ => panic() }
  let root = @wit.parse_package(root_src) catch { _ => panic() }
  (@wit.resolve_package(root, [dep]) catch { _ => panic() }) |> ignore
}

///|
test "wit: toplevel-use alias participates in resolve" {
  let dep_src =
    #|package dep:types@1.0.0;
    #|
    #|interface t {
    #|  type a = u32;
    #|}
    #|
  let root_src =
    #|package root:pkg@0.1.0;
    #|
    #|use dep:types/t@1.0.0;
    #|
    #|interface i {
    #|  use t.{a};
    #|  f: func(x: a);
    #|}
    #|
  let dep = @wit.parse_package(dep_src) catch { _ => panic() }
  let root = @wit.parse_package(root_src) catch { _ => panic() }
  (@wit.resolve_package(root, [dep]) catch { _ => panic() }) |> ignore
}

///|
test "wit: resolve fails when dependency package missing" {
  let root_src =
    #|package root:pkg@0.1.0;
    #|
    #|interface i {
    #|  use dep:types/t@1.0.0.{a};
    #|  f: func(x: a);
    #|}
    #|
  let root = @wit.parse_package(root_src) catch { _ => panic() }
  if wit_succeeds(() => @wit.resolve_package(root, [])) {
    fail("expected resolve failure")
  }
}

///|
test "wit: toplevel-use is file-scoped (no leakage across merged docs)" {
  let dep_src =
    #|package dep:types@1.0.0;
    #|
    #|interface t {
    #|  type x = u32;
    #|}
    #|
  let a_src =
    #|package root:pkg@0.1.0;
    #|
    #|use dep:types/t@1.0.0;
    #|
    #|interface a {
    #|  use t.{x};
    #|}
    #|
  let b_src =
    #|package root:pkg@0.1.0;
    #|
    #|interface b {
    #|  use t.{x};
    #|}
    #|
  let dep = @wit.parse_package(dep_src) catch { _ => panic() }
  let a = @wit.parse_package(a_src) catch { _ => panic() }
  let b = @wit.parse_package(b_src) catch { _ => panic() }
  let root = @wit.merge_package_files([a, b]) catch { _ => panic() }
  if wit_succeeds(() => @wit.resolve_package(root, [dep])) {
    fail("expected resolve failure due to missing file-scoped alias")
  }
}

///|
test "wit: resolve flattens world include + adds transitive interface imports" {
  let src =
    #|package local:demo;
    #|
    #|interface a {
    #|  resource r;
    #|}
    #|
    #|interface b {
    #|  use a.{r};
    #|  foo: func() -> r;
    #|}
    #|
    #|world w1 {
    #|  export b;
    #|}
    #|
    #|world w2 {
    #|  include w1;
    #|}
    #|
  let pkg = @wit.parse_package(src) catch { _ => panic() }
  let res = @wit.resolve_package(pkg, []) catch { _ => panic() }
  let out_pkg : @wit.Package = {
    name: res.root.name,
    version: res.root.version,
    items: res.root.items,
    nested: res.deps,
  }
  inspect(
    @wit.format_package(out_pkg),
    content=(
      #|package local:demo;
      #|
      #|interface a {
      #|  resource r;
      #|}
      #|
      #|interface b {
      #|  use a.{r};
      #|
      #|  foo: func() -> r;
      #|}
      #|
      #|world w1 {
      #|  import a;
      #|
      #|  export b;
      #|}
      #|world w2 {
      #|  import a;
      #|
      #|  export b;
      #|}
      #|
    ),
  )
}

///|
test "wit: inline interfaces and worlds enforce declaration namespaces" {
  for
    body in [
      "world w { export x: interface { type t = u32; type t = u64; } }", "world w { import x: interface { f: func(); f: func(); } }",
      "world w { type t = u32; record t { x: u32 } }", "world w { export x: interface { type t = list<t>; } }",
    ] {
    let package_ = @wit.parse_package("package sample:namespace; " + body)
    assert_false(wit_succeeds(() => @wit.resolve_package(package_, [])))
  }
  let valid = @wit.parse_package(
    (
      #|package sample:namespace;
      #|world w {
      #|  export x: interface {
      #|    type t = u32;
      #|    type u = u64;
      #|    f: func(a: t) -> u;
      #|  }
      #|}
    ),
  )
  @wit.resolve_package(valid, []) |> ignore
}

///|
test "wit: world imports and exports have separate checked namespaces" {
  for
    body in [
      "import f: func(); import f: func();", "export f: func(); export f: func();",
      "type t = u32; import t: func();", "import f: interface {} import f: func();",
      "export f: interface {} export f: func();",
    ] {
    let package_ = @wit.parse_package(
      "package sample:namespace; world w { " + body + " }",
    )
    assert_false(wit_succeeds(() => @wit.resolve_package(package_, [])))
  }
  for
    body in [
      "import f: func(); export f: func();", "type t = u32; export t: func();", "import f: interface {} export f: func();",
    ] {
    let package_ = @wit.parse_package(
      "package sample:namespace; world w { " + body + " }",
    )
    @wit.resolve_package(package_, []) |> ignore
  }
}

///|
test "primitive names can be escaped type references" {
  for
    (body, reason) in [
      ("type %u32 = %u32;", "recursive type"),
      ("type %u32 = a; type a = %u32;", "recursive type"),
      ("resource %string; type tab = map<u32, %string>;", "map value"),
      ("type %string = string; type tab = map<%string, u64>;", "map key"),
    ] {
    let pkg = @wit.parse_package(
      "package example:pkg; interface api { " + body + " }",
    )
    try @wit.resolve_package(pkg, []) catch {
      ResolveError(msg) => assert_true(msg.contains(reason), msg~)
      err => fail(err.to_string())
    } noraise {
      _ => fail("expected resolution to reject " + body)
    }
  }
  let src =
    #|package example:pkg;
    #|interface api {
    #|  type %u32 = u32;
    #|  resource %string;
    #|  type held = own<%string>;
    #|  take: func(number: %u32, text: string, file: %string, loan: borrow<%string>);
    #|}
  let pkg = @wit.resolve_package(@wit.parse_package(src), [])
  let bytes = @wit.encode_wit_component_wasm(pkg)
  let decoded = @wit.decode_wit_package_from_component_strict(bytes)
  let formatted = @wit.format_package(decoded)
  assert_true(formatted.contains("type %u32 = u32;"))
  assert_true(formatted.contains("type held = own<%string>;"))
  assert_true(
    formatted.contains(
      "number: %u32, text: string, file: %string, loan: borrow<%string>",
    ),
  )
  assert_eq(
    @wit.encode_wit_component_wasm(
      @wit.resolve_package(@wit.parse_package(formatted), []),
    ),
    bytes,
  )
}
