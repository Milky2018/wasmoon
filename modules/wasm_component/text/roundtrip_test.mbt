///|
/// Round-trip and regression tests for `Milky2018/wasm_component/text`.

///|
fn assert_wat_roundtrip_and_valid(wat : String) -> @component.Component raise {
  let bytes = @text.parse_component_wat(wat)
  let parsed = @component.parse_component(bytes)
  @component_model.validate_component(parsed)
  let reencoded = @component.encode_component(parsed)
  assert_eq(reencoded, bytes)
  parsed
}

///|
test "WAT -> parse -> validate -> encode byte-identical round-trip across rich component features" {
  let wat =
    #|(component $Root
    #|  ;; Line comment and (; nested (; block ;) comment ;)
    #|  (core type $CoreFn (func (param i32) (result i32)))
    #|  (type $FlagsDef (flags "r" "w"))
    #|  (export $Flags "flags" (type $FlagsDef))
    #|  (type $ModeDef (enum "fast" "safe"))
    #|  (export $Mode "mode" (type $ModeDef))
    #|  (type $PairDef (tuple u32 string))
    #|  (export $Pair "pair" (type $PairDef))
    #|  (type $RecDef (record (field "pair" $Pair) (field "flags" $Flags)))
    #|  (export $Rec "rec" (type $RecDef))
    #|  (type $Var (variant (case $base "a") (case "b" $Mode (refines $base))))
    #|  (type $ResDef (result $Rec (error error-context)))
    #|  (export $Res "res" (type $ResDef))
    #|  (type $Fixed (list u8 4))
    #|  (core module $M
    #|    (memory (export "mem") 1)
    #|    (func (export "realloc") (param i32 i32 i32 i32) (result i32) (i32.const 0))
    #|    (func (export "work") (param i32 i32) (result i32) (i32.const 0))
    #|  )
    #|  (core instance $mi (instantiate $M))
    #|  (func $work (param "in" string) (result $Res)
    #|    (canon lift (core func $mi "work") (memory $mi "mem") (realloc (core func $mi "realloc"))))
    #|  (export "work" (func $work))
    #|)
  let parsed = assert_wat_roundtrip_and_valid(wat)
  inspect(parsed.core_modules.length(), content="1")
  inspect(parsed.core_instances.length(), content="1")
  inspect(parsed.canons.length(), content="1")
  inspect(parsed.exports.length(), content="6")
}

///|
test "regression: core module type tag declaration emits mandatory 0x00 attribute byte" {
  let wat =
    #|(component
    #|  (core type $ModWithTag (module
    #|    (type $t (func (param i32)))
    #|    (import "env" "on-err" (tag (type $t)))
    #|    (export "raised" (tag (param i64)))
    #|  ))
    #|  (import "m" (core module (type $ModWithTag)))
    #|)
  let parsed = assert_wat_roundtrip_and_valid(wat)
  inspect(parsed.core_types.length(), content="1")
  inspect(parsed.imports.length(), content="1")
}

///|
test "regression: inline component type outer alias resolves non-zero parent type index" {
  let wat =
    #|(component $C
    #|  (type $First u32)
    #|  (type $Second string)
    #|  (type $SubComp (component
    #|    (alias outer $C $Second (type $Second))
    #|    (export "out" (func (result $Second)))
    #|  ))
    #|)
  let parsed = assert_wat_roundtrip_and_valid(wat)
  match parsed.types[2] {
    ComponentType(decls) =>
      debug_inspect(decls[0], content="AliasOuter(3, 1, 1)")
    other => fail("expected ComponentType, got \{other}")
  }
}

///|
test "regression: multi-level named outer aliases resolve exact enclosing scope depth" {
  let wat =
    #|(component $Outer
    #|  (type $Shared u32)
    #|  (core type $CoreShared (func (param i32)))
    #|  (component $Middle
    #|    (type $Shared string)
    #|    (alias outer $Outer $Shared (type $FromOuter))
    #|    (alias outer $Outer $CoreShared (core type $CoreFromOuter))
    #|    (export "u" (type $FromOuter))
    #|  )
    #|)
  let parsed = assert_wat_roundtrip_and_valid(wat)
  assert_eq(parsed.components[0].aliases[0], {
    sort: Type,
    target: Outer(1, 0),
  })
  assert_eq(parsed.components[0].aliases[1], {
    sort: Core(@model.CORE_SORT_TYPE),
    target: Outer(1, 0),
  })
}

///|
test "parse_component_wat resolves named outer aliases across three-level nested descriptors" {
  let wat =
    #|(component $C
    #|  (type $T (record (field "x" u32)))
    #|  (core type $CT (func))
    #|  (type $OuterType (component
    #|    (type $MidT (record (field "y" u32)))
    #|    (export "a" (instance
    #|      (export "b" (instance
    #|        (alias outer $C $T (type $A0))
    #|        (alias outer $C $CT (core type $A1))
    #|        (alias outer $OuterType $MidT (type $A2))
    #|        (core type (module (alias outer $C $CT (type $A3))))
    #|      ))
    #|    ))
    #|  ))
    #|)
  let parsed = assert_wat_roundtrip_and_valid(wat)
  guard parsed.types[1] is ComponentType(comp_decls) else {
    fail("expected ComponentType at type index 1")
  }
  guard comp_decls[1] is Type(InstanceType(level2_decls)) else {
    fail("expected outer InstanceType in ComponentType")
  }
  guard level2_decls[0] is Type(InstanceType(level3_decls)) else {
    fail("expected inner InstanceType at level 3")
  }
  let core_type_kind = @model.Sort::Core(@model.CORE_SORT_TYPE).to_decl_alias_kind()
  assert_eq(level3_decls[0], AliasOuter(@model.SORT_TYPE, 3, 0))
  assert_eq(level3_decls[1], AliasOuter(core_type_kind, 3, 0))
  assert_eq(level3_decls[2], AliasOuter(@model.SORT_TYPE, 2, 0))
  let expected_core_mod = @encoder.encode_core_typedef(
    Module([OuterCoreTypeAlias(4, 0)]),
  )
  assert_eq(level3_decls[3], CoreType(expected_core_mod))
}

///|
test "component text error diagnostics distinguish parse errors and unsupported forms" {
  let parse_cases = [
    ("", "unexpected end of input"),
    (")", "unexpected ')'"),
    ("(component", "unterminated list"),
    ("(; unterminated", "unterminated block comment"),
    ("(component \"unterminated)", "unterminated string literal"),
    ("(component) (component)", "trailing tokens"),
    ("(module)", "expected (component ...)"),
    (
      "(component (import \"a\" (implements \"x\") (implements \"y\") (instance)))",
      "duplicate `implements`",
    ),
  ]
  for item in parse_cases {
    let (src, needle) = item
    try @text.parse_component_wat(src) catch {
      ParseError(msg) =>
        if !msg.contains(needle) {
          fail("expected '\{needle}' in ParseError, got '\{msg}'")
        }
      err => fail("expected ParseError for \{src}, got \{err}")
    } noraise {
      _ => fail("expected ParseError for \{src}")
    }
  }

  let unsupported_cases = [
    ("(component (unknown-decl))", "unsupported component field"),
    ("(component (type (func (result u32) (result u32))))", "multiple result"),
    (
      "(component (import \"f\" (func $f (result u32))) (start $f (result bogus)))",
      "start result must be `(result (value [$id]))`",
    ),
    (
      "(component (import \"f\" (func $f (result u32))) (start $f (result (value bogus))))",
      "operand must be an identifier",
    ),
    (
      "(component (import \"f\" (func $f (result u32))) (start $f (result)))", "start result must be `(result (value [$id]))`",
    ),
  ]
  for item in unsupported_cases {
    let (src, needle) = item
    try @text.parse_component_wat(src) catch {
      Unsupported(msg) =>
        if !msg.contains(needle) {
          fail("expected '\{needle}' in Unsupported, got '\{msg}'")
        }
      err => fail("expected Unsupported for \{src}, got \{err}")
    } noraise {
      _ => fail("expected Unsupported for \{src}")
    }
  }
}

///|
test "component text supports explicit value export type ascriptions" {
  let parsed = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (import "x" (value $v u32))
      #|  (export "y" (value $v) (value u32)))
    ),
  )
  inspect(parsed.exports.length(), content="1")
  assert_eq(parsed.exports[0].desc, Some(Value(Type(Prim(U32)))))

  let parsed_named = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (type $t string)
      #|  (import "x" (value $v (type $t)))
      #|  (export $w "y" (value $v) (value (type $t))))
    ),
  )
  inspect(parsed_named.exports.length(), content="1")
  assert_eq(parsed_named.exports[0].desc, Some(Value(Type(TypeIdx(0)))))

  let parsed_comp_ty_eq = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (type $a string)
      #|  (type (component
      #|    (import "a" (value $a u32))
      #|    (export "b" (value (eq $a))))))
    ),
  )
  guard parsed_comp_ty_eq.types[1] is ComponentType(decls) else {
    fail("expected ComponentType at index 1")
  }
  inspect(decls.length(), content="2")
  assert_eq(decls[1], Export("b", [], Value(Eq(0))))

  let parsed_start_shorthand = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (import "i" (instance $i (export "v" (value u32))))
      #|  (import "f" (func $f (param "v" u32)))
      #|  (start $f (value $i "v")))
    ),
  )
  assert_eq(parsed_start_shorthand.aliases, [
    { sort: Value, target: Export(0, "v"), },
  ])
  assert_eq(
    parsed_start_shorthand.start,
    Some({ func_idx: 0, args: [0], results: 0, }),
  )

  // Explicit wrapped sort-index syntax `(eq (value $a))`, `(eq (type $t))`,
  // `(own (type $r))`, `(alias export (instance $i) ...)`, bare type
  // identifiers in `(value $t)`, and core module export ascriptions.
  let parsed_wrapped = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (type (component
      #|    (import "a" (value $a u32))
      #|    (export "b" (value (eq (value $a))))))
      #|  (type (instance
      #|    (export "sub" (instance $sub (export "t" (type (sub resource)))))
      #|    (alias export (instance $sub) "t" (type $st))
      #|    (export "t2" (type (eq (type $st))))
      #|    (export "t3" (type (eq (type $sub "t"))))
      #|    (export "v" (value $v u32))
      #|    (export "v2" (value (eq (value $v))))))
      #|  (type (component
      #|    (import "r" (type $r (sub resource)))
      #|    (export "r2" (type (eq (type $r))))
      #|    (export "f" (func (param "h" (own (type $r)))))))
      #|  (import "v0" (value $v0 u32))
      #|  (import "v1" (value $v1 (eq (value $v0))))
      #|  (export "out0" (value $v0) (value (eq (value $v1))))
      #|  (export "out1" (value $v1))
      #|  (core module $m (func (export "f")))
      #|  (export "m" (core module $m) (core module (export "f" (func)))))
    ),
  )
  assert_eq(parsed_wrapped.imports, [
    { name: Plain(b"v0"), attributes: [], desc: Value(Type(Prim(U32))), },
    { name: Plain(b"v1"), attributes: [], desc: Value(Eq(0)), },
  ])
  inspect(parsed_wrapped.exports.length(), content="3")
  assert_eq(parsed_wrapped.exports[0].desc, Some(Value(Eq(1))))
  assert_eq(parsed_wrapped.exports[2].desc, Some(CoreModuleType(0)))

  // Bare type identifiers `$t` in `(value $t)` across imports, export
  // ascriptions, and inline component/instance descriptors.
  let parsed_bare_val_type = assert_wat_roundtrip_and_valid(
    (
      #|(component
      #|  (type $t u32)
      #|  (export "t" (type $t))
      #|  (type (instance
      #|    (type $u u32)
      #|    (export "u" (type (eq $u)))
      #|    (export "v" (value $u))))
      #|  (type (component
      #|    (type $u u32)
      #|    (import "u" (type $ui (eq $u)))
      #|    (import "in" (value $ui))
      #|    (export "u" (type $uo (eq $ui)))
      #|    (export "out" (value $uo))))
      #|  (import "v" (value $v (type $t)))
      #|  (import "v2" (value $t))
      #|  (export "x" (value $v) (value $t))
      #|  (export "y" (value 1) (value $t)))
    ),
  )
  assert_eq(parsed_bare_val_type.imports, [
    { name: Plain(b"v"), attributes: [], desc: Value(Type(TypeIdx(0))), },
    { name: Plain(b"v2"), attributes: [], desc: Value(Type(TypeIdx(0))), },
  ])
  assert_eq(parsed_bare_val_type.exports[1].desc, Some(Value(Type(TypeIdx(0)))))
  assert_eq(parsed_bare_val_type.exports[2].desc, Some(Value(Type(TypeIdx(0)))))
}

///|
test "WAT round-trip: fixed lists, maps, inline core rec groups, GC shorthands, 3-item callback, and distinct core types" {
  let wat =
    #|(component
    #|  (core type $cf0 (func))
    #|  (core type $cf1 (func))
    #|  (core rec
    #|    (type $node (struct (field (ref null $bytes)) (field anyref) (field i31ref) (field eqref)))
    #|    (type $bytes (array (mut i8))))
    #|  (type $fixed (list u32 4))
    #|  (export $fixed_out "fixed" (type $fixed))
    #|  (type $dict (map string $fixed_out))
    #|  (export $dict_out "dict" (type $dict))
    #|  (type $afn (func async (param "x" u32) (result u32)))
    #|  (core module $m
    #|    (func (export "start") (param i32) (result i32) (i32.const 0))
    #|    (func (export "cb") (param i32 i32 i32) (result i32) (i32.const 0)))
    #|  (core instance $mi (instantiate $m))
    #|  (canon lift (core func $mi "start") async (callback $mi "cb") (func $lifted (type $afn)))
    #|  (export "run" (func $lifted)))
  let parsed = assert_wat_roundtrip_and_valid(wat)
  // Explicit `(core type ...)` declarations are never silently deduplicated:
  // 2 standalone core func types + 1 rec group = 3 core type entries.
  inspect(parsed.core_types.length(), content="3")
  inspect(parsed.canons.length(), content="1")
  inspect(parsed.exports.length(), content="3")
}
