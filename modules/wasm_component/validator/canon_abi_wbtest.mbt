///|
test "canon lift only requires realloc for values written into core memory" {
  let scalar_params : Array[@component.Param] = []
  for i in 0..<17 {
    scalar_params.push({ label: "p\{i}", ty: Prim(U32), })
  }
  let cases : Array[(String, @component.FuncType)] = [
    (
      "string-result",
      { is_async: false, params: [], result: Some(Prim(String)), },
    ),
    (
      "string-parameter",
      {
        is_async: false,
        params: [{ label: "value", ty: Prim(String), }],
        result: None,
      },
    ),
    (
      "indirect-parameters",
      { is_async: false, params: scalar_params, result: None, },
    ),
  ]
  let results = []
  for (label, func_type) in cases {
    results.push((label, functype_needs_realloc_for_lift(func_type, [])))
  }
  debug_inspect(
    results,
    content=(
      #|[
      #|  ("string-result", false),
      #|  ("string-parameter", true),
      #|  ("indirect-parameters", true),
      #|]
    ),
  )
}

///|
test "canon lower only requires realloc for values written into core memory" {
  let cases : Array[(String, @component.FuncType)] = [
    (
      "string-parameter",
      {
        is_async: false,
        params: [{ label: "value", ty: Prim(String), }],
        result: None,
      },
    ),
    (
      "string-result",
      { is_async: false, params: [], result: Some(Prim(String)), },
    ),
  ]
  let results = []
  for (label, func_type) in cases {
    results.push((label, functype_needs_realloc_for_lower(func_type, [])))
  }
  debug_inspect(
    results,
    content="[(\"string-parameter\", false), (\"string-result\", true)]",
  )
}

///|
test "canonical memory address type follows the selected memory" {
  let memory32 : @types.MemoryType = {
    limits: { min: 1L, max: None, },
    is_memory64: false,
    is_shared: false,
    page_size_log2: 16,
  }
  let memory64 : @types.MemoryType = {
    limits: { min: 1L, max: None, },
    is_memory64: true,
    is_shared: false,
    page_size_log2: 16,
  }
  debug_inspect(
    [
      canon_address_type([Memory(0)], [Some(memory32)]),
      canon_address_type([Memory(0)], [Some(memory64)]),
    ],
    content="[I32, I64]",
  )
}

///|
test "memory64 canonical realloc requires an i64 address signature" {
  let memory64 : @types.MemoryType = {
    limits: { min: 1L, max: None, },
    is_memory64: true,
    is_shared: false,
    page_size_log2: 16,
  }
  let func_type : @component.FuncType = {
    is_async: false,
    params: [{ label: "value", ty: Prim(String), }],
    result: None,
  }
  let invalid_realloc : @types.FuncType = {
    params: [I32, I32, I32, I32],
    results: [I32],
  }
  let scope = ComponentScope::root(ComponentValidationConfig::default())
  let func_tyidx = scope.push_type_slot(Some(FuncType(func_type)))
  scope.core.memory_types.push(Some(memory64))
  scope.core.func_types.push(Some(CoreFuncEntry::plain(invalid_realloc)))
  scope.items.func_slots.push(scope.get_local_slot(func_tyidx))
  let result = try {
    scope.validate_canon(Lower(0, [Memory(0), Realloc(0)]))
    "accepted"
  } catch {
    error => error.to_string()
  }
  inspect(
    result,
    content=(
      #|CanonCoreFuncTypeMismatch("canonical option `realloc` uses a core function with an incorrect signature")
    ),
  )
}

///|
test "task return validates descriptor memory and result type" {
  let cases : Array[@component.Canon] = [
    TaskReturn(Some(Prim(String)), []),
    TaskReturn(None, [Memory(0)]),
    TaskReturn(Some(TypeIdx(0)), []),
  ]
  for canon in cases {
    let scope = ComponentScope::root(ComponentValidationConfig::default())
    let error = try {
      scope.validate_canon(canon)
      "accepted"
    } catch {
      error => error.to_string()
    }
    inspect(
      error,
      content=match canon {
        TaskReturn(Some(Prim(String)), _) => "MissingCanonOption(\"memory\")"
        TaskReturn(None, _) => "InvalidCoreMemoryIndex(0)"
        _ => "InvalidTypeIndex(0)"
      },
    )
  }
}

///|
test "independent core type declarations share per-scope subtype storage" {
  let scope = ComponentScope::root(ComponentValidationConfig::default())
  // 1-entry core type section encoding `(core type (func))`: count=1, 0x60, 0 params, 0 results.
  let one_func_section = Bytes::from_array([b'\x01', b'\x60', b'\x00', b'\x00'])
  let count = 512
  for _ in 0..<count {
    scope.validate_core_types(one_func_section)
  }
  inspect(scope.core.types.length(), content="512")
  guard scope.core.types[0] is Some(Sub(_, idx0, shared_subtypes, shared_recs)) else {
    fail("expected Sub entry at index 0")
  }
  inspect(idx0, content="0")
  inspect(shared_subtypes.length(), content="512")
  inspect(shared_recs.length(), content="512")
  for i in 1..<count {
    guard scope.core.types[i] is Some(Sub(_, idx, subtypes, recs)) else {
      fail("expected Sub entry at index \{i}")
    }
    assert_eq(idx, i)
    assert_true(physical_equal(subtypes, shared_subtypes))
    assert_true(physical_equal(recs, shared_recs))
  }
}
