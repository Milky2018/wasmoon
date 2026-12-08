///|
/// Round-trip binary codec tests for `Milky2018/wasm_component/encoder` and
/// `Milky2018/wasm_component/model`.

///|
test "encoder round-trips all primitive and composite TypeDef variants" {
  let prims : Array[@model.PrimValType] = [
    Bool,
    S8,
    U8,
    S16,
    U16,
    S32,
    U32,
    S64,
    U64,
    F32,
    F64,
    Char,
    String,
    ErrorContext,
  ]
  let defs : Array[@model.TypeDef] = []
  for p in prims {
    defs.push(DefValType(p))
  }
  defs.push(
    FuncType({
      is_async: false,
      params: [{ label: "a", ty: Prim(U32), }, { label: "b", ty: TypeIdx(0), }],
      result: Some(Prim(String)),
    }),
  )
  defs.push(FuncType({ is_async: true, params: [], result: None, }))
  defs.push(List(Prim(U8)))
  defs.push(FixedList(Prim(F32), 16))
  defs.push(MapType(Prim(String), Prim(S64)))
  defs.push(
    Record([
      { label: "x", ty: Prim(F64), },
      { label: "nested", ty: TypeIdx(14), },
    ]),
  )
  defs.push(
    Variant([
      { label: "none", ty: None, refines: None, },
      { label: "some", ty: Some(Prim(U32)), refines: Some(0), },
    ]),
  )
  defs.push(Tuple([Prim(Bool), Prim(Char)]))
  defs.push(Flags(["read", "write", "exec"]))
  defs.push(Enum(["pending", "ready", "closed"]))
  defs.push(Option(Prim(U64)))
  defs.push(Result(Some(Prim(U32)), Some(Prim(String))))
  defs.push(Result(None, Some(Prim(ErrorContext))))
  defs.push(Result(Some(Prim(Bool)), None))
  defs.push(Result(None, None))
  defs.push(ResourceType(-1, @model.CORE_VALTYPE_I32, None, GuestDefined))
  defs.push(ResourceType(-1, @model.CORE_VALTYPE_I32, Some(2), GuestDefined))
  defs.push(Own(29))
  defs.push(Borrow(30))
  defs.push(Stream(Some(Prim(U8))))
  defs.push(Stream(None))
  defs.push(Future(Some(Prim(String))))
  defs.push(Future(None))
  defs.push(InstanceTypeEmpty)
  defs.push(
    InstanceType([
      Type(DefValType(U32)),
      AliasOuter(@model.SORT_TYPE, 1, 0),
      Export("id", [ExternalId(b"ext-1")], Type(Eq(0))),
    ]),
  )
  defs.push(
    ComponentType([
      CoreType(@encoder.encode_core_typedef(Module([]))),
      Type(DefValType(String)),
      AliasOuter(
        @model.Sort::Core(@model.CORE_SORT_TYPE).to_decl_alias_kind(),
        1,
        0,
      ),
      Import("in", [Implements(b"pkg:ns/iface")], InstanceType(0)),
      AliasInstanceExport(@model.SORT_TYPE, 0, "t"),
      Export("out", [VersionSuffix(b".1")], Type(SubResource)),
    ]),
  )

  let bytes = @encoder.encode_component_sections([Type(defs)])
  let parsed = @model.parse_component(bytes) catch {
    e => fail("failed to parse encoded component: \{e}")
  }
  assert_eq(parsed.types.length(), defs.length())
  // Re-encoding the parsed component must be byte-for-byte identical.
  assert_eq(@encoder.encode_component(parsed), bytes)
}

///|
test "encoder distinguishes signed s33 ValType::TypeIdx from unsigned Own/Borrow typeidx at 64" {
  let defs : Array[@model.TypeDef] = []
  for _ in 0..<64 {
    defs.push(DefValType(U32))
  }
  defs.push(ResourceType(-1, @model.CORE_VALTYPE_I32, None, GuestDefined)) // idx 64
  defs.push(List(TypeIdx(64))) // s33: 2-byte signed LEB (0xc0 0x00)
  defs.push(Own(64)) // u32: 1-byte unsigned LEB (0x40)
  defs.push(Borrow(64)) // u32: 1-byte unsigned LEB (0x40)

  let bytes = @encoder.encode_component_sections([Type(defs)])
  let parsed = @model.parse_component(bytes) catch {
    e => fail("parse failed at s33/u32 boundary 64: \{e}")
  }
  assert_eq(parsed.types[65], List(TypeIdx(64)))
  assert_eq(parsed.types[66], Own(64))
  assert_eq(parsed.types[67], Borrow(64))
  assert_eq(@encoder.encode_component(parsed), bytes)
}

///|
test "encoder round-trips all Canon and CanonOpt variants" {
  let opts : Array[@model.CanonOpt] = [
    StringEncoding(Utf8),
    StringEncoding(Utf16),
    StringEncoding(Latin1Utf16),
    Memory(0),
    Realloc(1),
    PostReturn(2),
    Async,
    Callback(3),
    CoreType(4),
    Gc,
  ]
  let canons : Array[@model.Canon] = [
    Lift(0, opts, 1),
    Lower(2, [Memory(0), Realloc(1)]),
    ResourceNew(3),
    ResourceDrop(3),
    ResourceRep(3),
    TaskCancel,
    SubtaskCancel(false),
    SubtaskCancel(true),
    TaskReturn(Some(Prim(U32)), [Memory(0)]),
    TaskReturn(None, []),
    ContextGet(I32, 0),
    ContextSet(I32, 1),
    ThreadYield(false),
    ThreadYield(true),
    SubtaskDrop,
    StreamNew(4),
    StreamRead(4, [Memory(0), Async]),
    StreamWrite(4, [Memory(0)]),
    StreamCancelRead(4, true),
    StreamCancelWrite(4, false),
    StreamDropReadable(4),
    StreamDropWritable(4),
    FutureNew(5),
    FutureRead(5, [Memory(0)]),
    FutureWrite(5, [Memory(0)]),
    FutureCancelRead(5, false),
    FutureCancelWrite(5, true),
    FutureDropReadable(5),
    FutureDropWritable(5),
    ErrorContextNew([StringEncoding(Utf8), Memory(0)]),
    ErrorContextDebugMessage([StringEncoding(Utf16), Memory(0), Realloc(1)]),
    ErrorContextDrop,
    WaitableSetNew,
    WaitableSetWait(true, 0),
    WaitableSetPoll(false, 0),
    WaitableSetDrop,
    WaitableJoin,
    BackpressureInc,
    BackpressureDec,
    ThreadIndex,
    ThreadNewIndirect(0, 1),
    ThreadResumeLater,
    ThreadSuspend(true),
    ThreadSuspendThenResume(false),
    ThreadYieldThenResume(true),
    ThreadSuspendThenPromote(false),
    ThreadYieldThenPromote(true),
  ]
  let bytes = @encoder.encode_component_sections([Canon(canons)])
  let parsed = @model.parse_component(bytes) catch {
    e => fail("failed to parse encoded canon section: \{e}")
  }
  assert_eq(parsed.canons, canons)
  assert_eq(@encoder.encode_component(parsed), bytes)
}

///|
test "encoder round-trips sections, core module types with exception tags, and nested components" {
  let core_mod_td : @encoder.CoreTypeDef = Module([
    Type({ params: [I32, Ref(true, Func)], results: [I64], }),
    OuterCoreTypeAlias(1, 0),
    Import(
      "env",
      "mem",
      Memory({ min: 1, max: Some(4), is_shared: true, is_64: false, }),
    ),
    Import(
      "env",
      "tbl",
      Table(FuncRef, { min: 2, max: None, is_shared: false, is_64: false, }),
    ),
    Export("g", Global(V128, true)),
    Export("exn", Tag(0)),
    Export("run", Func(0)),
  ])
  let inner_bytes = @encoder.encode_component_sections([
    Type([DefValType(Bool)]),
  ])
  let inner = @model.parse_component(inner_bytes) catch {
    e => fail("inner parse failed: \{e}")
  }
  let sections : Array[@model.ComponentSection] = [
    Custom(b"\x04demo\x01\x02"),
    CoreType(@encoder.encode_core_type_section([core_mod_td])),
    CoreInstance([
      {
        expr: InlineExports([
          {
            name: "f",
            sortidx: { sort: Core(@model.CORE_SORT_FUNC), idx: 0, },
          },
        ]),
      },
      {
        expr: Instantiate(0, [
          {
            name: "env",
            sortidx: { sort: Core(@model.CORE_SORT_INSTANCE), idx: 0, },
          },
        ]),
      },
    ]),
    Component(inner),
    Import([
      {
        name: Plain(b"host"),
        attributes: [Implements(b"a:b/c")],
        desc: InstanceType(0),
      },
      { name: Plain(b"cfg"), attributes: [], desc: Value(Type(Prim(U32))), },
    ]),
    Instance([
      {
        expr: Instantiate(0, [{ name: "x", sortidx: { sort: Func, idx: 0, }, }]),
      },
      {
        expr: InlineExports([
          {
            name: "sub",
            attributes: [ExternalId(b"id0")],
            sortidx: { sort: Instance, idx: 0, },
          },
        ]),
      },
    ]),
    Alias([
      { sort: Func, target: Export(0, "f"), },
      { sort: Core(@model.CORE_SORT_MEMORY), target: CoreExport(0, "mem"), },
      { sort: Type, target: Outer(1, 0), },
    ]),
    Start({ func_idx: 0, args: [0], results: 1, }),
    Export([
      {
        name: Plain(b"out-fn"),
        attributes: [],
        sortidx: { sort: Func, idx: 0, },
        desc: Some(FuncType(0)),
      },
    ]),
    Value(b"\x00"),
  ]

  let bytes = @encoder.encode_component_sections(sections)
  let parsed = @model.parse_component(bytes) catch {
    e => fail("parse failed: \{e}")
  }
  assert_eq(parsed.sections, sections)
  assert_eq(@encoder.encode_component(parsed), bytes)
}

///|
test "encoder preserves version suffixes on WithVersion import and export names" {
  let bytes = @encoder.encode_component_sections([
    Type([InstanceTypeEmpty]),
    Import([
      {
        name: WithVersion(b"acme:api/types", b"1.0.0"),
        attributes: [],
        desc: InstanceType(0),
      },
    ]),
    Export([
      {
        name: WithVersion(b"acme:api/handler", b"2.3.4"),
        attributes: [],
        sortidx: { sort: Instance, idx: 0, },
        desc: None,
      },
    ]),
  ])
  let parsed = @model.parse_component(bytes) catch {
    e => fail("parse failed: \{e}")
  }
  assert_eq(parsed.imports[0].name, Plain(b"acme:api/types@1.0.0"))
  assert_eq(parsed.exports[0].name, Plain(b"acme:api/handler@2.3.4"))
  assert_eq(@encoder.encode_component(parsed), bytes)
}

///|
test "Component Debug and Show render each nested component once" {
  let leaf = @model.parse_component(
    @encoder.encode_component_sections([Type([Enum(["unique-leaf-marker"])])]),
  ) catch {
    e => fail("leaf parse failed: \{e}")
  }
  let mid = @model.parse_component(
    @encoder.encode_component_sections([Component(leaf)]),
  ) catch {
    e => fail("mid parse failed: \{e}")
  }
  let outer = @model.parse_component(
    @encoder.encode_component_sections([Component(mid)]),
  ) catch {
    e => fail("outer parse failed: \{e}")
  }
  let rendered = outer.to_string()
  let occurrences = rendered.split("unique-leaf-marker").collect().length() - 1
  inspect(occurrences, content="1")
}

///|
test "Component snapshot_bytes, isolated_copy, and linear-time Eq on deep chains" {
  let mut chain_bytes = @encoder.encode_component_sections([
    Type([DefValType(U32)]),
  ])
  for _ in 0..<32 {
    let child = @model.parse_component(chain_bytes) catch {
      e => fail("child parse failed: \{e}")
    }
    chain_bytes = @encoder.encode_component_sections([Component(child)])
  }
  let first = @model.parse_component(chain_bytes) catch {
    e => fail("first parse failed: \{e}")
  }
  let second = @model.parse_component(chain_bytes) catch {
    e => fail("second parse failed: \{e}")
  }
  // Independent parses of a 32-level nested chain would take 2^32 comparisons
  // if `Eq` traversed both `sections` and `components` at each level.
  assert_eq(first, second)
  assert_eq(first.snapshot_bytes(), chain_bytes)

  let copy = first.isolated_copy() catch {
    e => fail("isolated_copy failed: \{e}")
  }
  assert_eq(copy, first)

  // Raw binary snapshot retains `first.binary` even after in-memory AST edits,
  // whereas `encode_component` encodes `first.sections` and `Eq` observes edits.
  first.sections.push(Type([DefValType(String)]))
  assert_eq(first.snapshot_bytes(), chain_bytes)
  assert_true(first != second)
}
