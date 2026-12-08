///|
/// Negative validation error matrix covering `ComponentValidationError`
/// variants and Component Model invariants.

///|
fn expect_sections_invalid(
  sections : Array[@model.ComponentSection],
) -> @validator.ComponentValidationError raise {
  let bytes = @encoder.encode_component_sections(sections)
  let comp = @model.parse_component(bytes) catch {
    e => fail("unexpected binary parse failure: \{e}")
  }
  try @validator.validate_component(comp) catch {
    err => err
  } noraise {
    _ => fail("expected component validation to fail")
  }
}

///|
fn expect_wat_invalid(
  wat : String,
) -> @validator.ComponentValidationError raise {
  let bytes = @text.parse_component_wat(wat) catch {
    e => fail("unexpected WAT parse failure: \{e}")
  }
  let comp = @model.parse_component(bytes) catch {
    e => fail("unexpected binary parse failure: \{e}")
  }
  try @validator.validate_component(comp) catch {
    err => err
  } noraise {
    _ => fail("expected component validation to fail for WAT:\n\{wat}")
  }
}

///|
test "validator rejects out-of-bounds indices across component and core spaces" {
  debug_inspect(
    expect_sections_invalid([
      Import([{ name: Plain(b"f"), attributes: [], desc: FuncType(9), }]),
    ]),
    content="InvalidTypeIndex(9)",
  )
  debug_inspect(
    expect_sections_invalid([
      Export([
        {
          name: Plain(b"f"),
          attributes: [],
          sortidx: { sort: Func, idx: 4, },
          desc: None,
        },
      ]),
    ]),
    content="InvalidFuncIndex(4)",
  )
  debug_inspect(
    expect_sections_invalid([Instance([{ expr: Instantiate(3, []), }])]),
    content="InvalidComponentIndex(3)",
  )
  debug_inspect(
    expect_sections_invalid([Alias([{ sort: Func, target: Export(2, "x"), }])]),
    content="InvalidInstanceIndex(2)",
  )
  debug_inspect(
    expect_sections_invalid([CoreInstance([{ expr: Instantiate(5, []), }])]),
    content="InvalidCoreModuleIndex(5)",
  )
  debug_inspect(
    expect_sections_invalid([
      Alias([{ sort: Core(@model.CORE_SORT_FUNC), target: CoreExport(7, "f"), }]),
    ]),
    content="InvalidCoreInstanceIndex(7)",
  )
  debug_inspect(
    expect_sections_invalid([
      Type([FuncType({ is_async: false, params: [], result: None, })]),
      Canon([Lift(11, [], 0)]),
    ]),
    content="InvalidCoreFuncIndex(11)",
  )
  debug_inspect(
    expect_sections_invalid([Canon([WaitableSetWait(false, 6)])]),
    content="InvalidCoreMemoryIndex(6)",
  )
  debug_inspect(
    expect_sections_invalid([
      CoreType(
        @encoder.encode_core_type_section([
          Func({ params: [I32], results: [], }),
        ]),
      ),
      Canon([ThreadNewIndirect(0, 8)]),
    ]),
    content="InvalidCoreTableIndex(8)",
  )
  debug_inspect(
    expect_sections_invalid([Canon([ThreadNewIndirect(5, 0)])]),
    content="InvalidCoreTypeIndex(5)",
  )
  debug_inspect(
    expect_sections_invalid([
      Type([
        FuncType({
          is_async: false,
          params: [{ label: "x", ty: Prim(U32), }],
          result: None,
        }),
      ]),
      Import([{ name: Plain(b"init"), attributes: [], desc: FuncType(0), }]),
      Start({ func_idx: 0, args: [3], results: 0, }),
    ]),
    content="InvalidValueIndex(3)",
  )
}

///|
test "validator enforces canonical ABI memory, realloc, callback, and duplicate option rules" {
  // Lifting a string-returning function without memory fails.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $M
        #|    (func (export "f") (result i32) (i32.const 0))
        #|  )
        #|  (core instance $m (instantiate $M))
        #|  (func (result string) (canon lift (core func $m "f")))
        #|)
      ),
    ),
    content="MissingCanonOption(\"memory\")",
  )

  // Lowering a string-returning function without realloc fails.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "host-fn" (func $hf (result string)))
        #|  (core module $M (memory (export "mem") 1))
        #|  (core instance $m (instantiate $M))
        #|  (core func (canon lower (func $hf) (memory $m "mem")))
        #|)
      ),
    ),
    content="MissingCanonOption(\"realloc\")",
  )

  // Duplicate memory option in canonical lift fails.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $M
        #|    (memory (export "mem") 1)
        #|    (func (export "f") (param i32 i32))
        #|  )
        #|  (core instance $m (instantiate $M))
        #|  (func (param "s" string)
        #|    (canon lift (core func $m "f") (memory $m "mem") (memory $m "mem")))
        #|)
      ),
    ),
    content="DuplicateCanonOption(\"memory\")",
  )

  // Callback without async option fails.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $M
        #|    (func (export "f") (result i32) (i32.const 0))
        #|    (func (export "cb") (param i32 i32 i32) (result i32) (i32.const 0))
        #|  )
        #|  (core instance $m (instantiate $M))
        #|  (func (canon lift (core func $m "f") (callback (core func $m "cb"))))
        #|)
      ),
    ),
    content="CanonOptionNotAllowed(\"callback\")",
  )
}

///|
test "validator checks WIT kebab-names, bracketed resource methods, and duplicate extern names" {
  // Invalid kebab name with leading hyphen.
  debug_inspect(
    expect_wat_invalid("(component (import \"-bad\" (func)))"),
    content="InvalidKebabName(\"b\\\"-bad\\\"\")",
  )

  // Duplicate import names.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "foo-bar" (func))
        #|  (import "foo-bar" (func))
        #|)
      ),
    ),
    content="DuplicateImportName(\"foo-bar\")",
  )

  // `[method]res.act` where first param `self` is missing.
  let bad_method = expect_wat_invalid(
    (
      #|(component
      #|  (import "res" (type $R (sub resource)))
      #|  (import "[method]res.act" (func (param "x" u32)))
      #|)
    ),
  )
  assert_true(bad_method.to_string().contains("method"))

  // `[constructor]res` whose result is not `(own $R)`.
  let bad_ctor = expect_wat_invalid(
    (
      #|(component
      #|  (import "res" (type $R (sub resource)))
      #|  (import "[constructor]res" (func (result u32)))
      #|)
    ),
  )
  assert_true(bad_ctor.to_string().contains("constructor"))
}

///|
test "validator checks core module instantiation arguments and start value consumption" {
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $M (import "env" "f" (func)))
        #|  (core instance (instantiate $M))
        #|)
      ),
    ),
    content="CoreModuleError(\"module import `env::f` not defined\")",
  )

  // Start section consuming the same value twice must fail (values are affine).
  debug_inspect(
    expect_sections_invalid([
      Type([
        FuncType({
          is_async: false,
          params: [
            { label: "a", ty: Prim(U32), },
            { label: "b", ty: Prim(U32), },
          ],
          result: None,
        }),
      ]),
      Import([
        { name: Plain(b"v"), attributes: [], desc: Value(Type(Prim(U32))), },
        { name: Plain(b"start-fn"), attributes: [], desc: FuncType(0), },
      ]),
      Start({ func_idx: 0, args: [0, 0], results: 0, }),
    ]),
    content="SectionParseError(9, \"value index 0 already used\")",
  )

  // A start function with no return value must reject `results = 1` at the
  // start declaration rather than extending the value index space.
  debug_inspect(
    expect_sections_invalid([
      Type([FuncType({ is_async: false, params: [], result: None, })]),
      Import([{ name: Plain(b"start-fn"), attributes: [], desc: FuncType(0), }]),
      Start({ func_idx: 0, args: [], results: 1, }),
      Export([
        {
          name: Plain(b"leaked-val"),
          attributes: [],
          sortidx: { sort: Value, idx: 0, },
          desc: None,
        },
      ]),
    ]),
    content="SectionParseError(9, \"start function produces 0 results, found 1\")",
  )

  // Argument count mismatch on Start must also be rejected at Section 9.
  debug_inspect(
    expect_sections_invalid([
      Type([
        FuncType({
          is_async: false,
          params: [{ label: "a", ty: Prim(U32), }],
          result: None,
        }),
      ]),
      Import([{ name: Plain(b"start-fn"), attributes: [], desc: FuncType(0), }]),
      Start({ func_idx: 0, args: [], results: 0, }),
    ]),
    content="SectionParseError(9, \"start function expects 1 arguments, found 0\")",
  )

  // Start function aliased from an imported instance whose function type is an
  // outer alias must still reject result-count mismatches at Section 9.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component $c
        #|  (type $ft (func))
        #|  (type $it (instance
        #|    (alias outer $c $ft (type $a))
        #|    (export "f" (func (type $a)))))
        #|  (import "i" (instance $i (type $it)))
        #|  (alias export $i "f" (func $f))
        #|  (start $f (result (value)))
        #|  (export "x" (value 0)))
      ),
    ),
    content="SectionParseError(9, \"start function produces 0 results, found 1\")",
  )

  // Matching `results = 0` on the same indirect start function succeeds.
  let valid_indirect_start = @text.parse_component_wat(
    (
      #|(component $c
      #|  (type $ft (func))
      #|  (type $it (instance
      #|    (alias outer $c $ft (type $a))
      #|    (export "f" (func (type $a)))))
      #|  (import "i" (instance $i (type $it)))
      #|  (alias export $i "f" (func $f))
      #|  (start $f))
    ),
  ) catch {
    e => fail("unexpected WAT parse error: \{e}")
  }
  let parsed_valid_start = @model.parse_component(valid_indirect_start) catch {
    e => fail("unexpected binary parse error: \{e}")
  }
  @validator.validate_component(parsed_valid_start) catch {
    e => fail("valid indirect start should pass validation, got \{e}")
  }

  // Nested instance exports and imported components using outer type aliases
  // must also preserve function arity and async flags through to `Start`.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component $c
        #|  (type $ft (func))
        #|  (type $sub_it (instance
        #|    (alias outer $c $ft (type $a))
        #|    (export "f" (func (type $a)))))
        #|  (type $outer_it (instance
        #|    (alias outer $c $sub_it (type $s))
        #|    (export "sub" (instance (type $s)))))
        #|  (import "i" (instance $i (type $outer_it)))
        #|  (alias export $i "sub" (instance $sub))
        #|  (alias export $sub "f" (func $f))
        #|  (start $f (result (value)))
        #|  (export "x" (value 0)))
      ),
    ),
    content="SectionParseError(9, \"start function produces 0 results, found 1\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component $root
        #|  (type $ft (func))
        #|  (component $c
        #|    (type $ct (component
        #|      (alias outer $root $ft (type $a))
        #|      (export "f" (func (type $a)))))
        #|    (import "child" (component $k (type $ct)))
        #|    (instance $i (instantiate $k))
        #|    (alias export $i "f" (func $f))
        #|    (start $f (result (value)))
        #|    (export "x" (value 0))))
      ),
    ),
    content="SectionParseError(9, \"start function produces 0 results, found 1\")",
  )

  // Instantiating a component and projecting through two or more exported
  // instances must also preserve the function signature.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $C
        #|    (type $ct (component
        #|      (export "one" (instance
        #|        (export "two" (instance
        #|          (export "f" (func))))))))
        #|    (import "child" (component $child (type $ct)))
        #|    (instance $chosen (instantiate $child))
        #|    (alias export $chosen "one" (instance $one))
        #|    (alias export $one "two" (instance $two))
        #|    (alias export $two "f" (func $f))
        #|    (start $f (result (value)))
        #|    (export "x" (value 0))))
      ),
    ),
    content="SectionParseError(9, \"start function produces 0 results, found 1\")",
  )

  // Async start functions (both direct imports and outer-aliased instance
  // exports) are structurally valid in the Component Model.
  for
    async_wat in [
      "(component (import \"f\" (func $f async)) (start $f))",
      (
        #|(component $c
        #|  (type $ft (func async))
        #|  (type $it (instance
        #|    (alias outer $c $ft (type $a))
        #|    (export "f" (func (type $a)))))
        #|  (import "i" (instance $i (type $it)))
        #|  (alias export $i "f" (func $f))
        #|  (start $f))
      ),
    ] {
    let bytes = @text.parse_component_wat(async_wat) catch {
      e => fail("unexpected WAT parse error: \{e}")
    }
    let comp = @model.parse_component(bytes) catch {
      e => fail("unexpected binary parse error: \{e}")
    }
    @validator.validate_component(comp) catch {
      e => fail("async start should pass structural validation, got \{e}")
    }
  }
}

///|
test "validator preserves defining scope of outer-aliased function types and checks value linearity and types" {
  // Type index 0 is `string` at `$root` and `u32` inside `$inner`. Outer-aliasing
  // `$ft` into `$inner` must resolve `$ft`'s `TypeIdx(0)` result against `$root`.
  let valid_outer_scope_bytes = @text.parse_component_wat(
    (
      #|(component $root
      #|  (type $t string)
      #|  (type $ft (func (result $t)))
      #|  (component $inner
      #|    (type $x u32)
      #|    (alias outer $root $ft (type $b))
      #|    (type $it (instance
      #|      (alias outer $inner $b (type $c))
      #|      (export "f" (func (type $c)))))
      #|    (import "i" (instance $i (type $it)))
      #|    (alias export $i "f" (func $f))
      #|    (component $callee (import "f" (func (result string))))
      #|    (instance (instantiate $callee (with "f" (func $f))))))
    ),
  ) catch {
    e => fail("unexpected WAT parse error: \{e}")
  }
  let valid_outer_scope_comp = @model.parse_component(valid_outer_scope_bytes) catch {
    e => fail("unexpected binary parse error: \{e}")
  }
  @validator.validate_component(valid_outer_scope_comp) catch {
    e => fail("expected outer-aliased func type to keep root scope, got \{e}")
  }

  // Conversely, passing `$f` (whose result resolves to `string` at `$root`) to a
  // callee expecting `(func (result u32))` must be rejected.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component $root
        #|  (type $t string)
        #|  (type $ft (func (result $t)))
        #|  (component $inner
        #|    (type $x u32)
        #|    (alias outer $root $ft (type $b))
        #|    (type $it (instance
        #|      (alias outer $inner $b (type $c))
        #|      (export "f" (func (type $c)))))
        #|    (import "i" (instance $i (type $it)))
        #|    (alias export $i "f" (func $f))
        #|    (component $callee (import "f" (func (result u32))))
        #|    (instance (instantiate $callee (with "f" (func $f))))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"function\")",
  )

  // Start argument value type must match the start function's parameter type.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "x" (value $x string))
        #|  (import "f" (func $f (param "n" u32)))
        #|  (start $f (value $x)))
      ),
    ),
    content=(
      #|SectionParseError(
      #|  9,
      #|  "value type mismatch for component start function argument 0",
      #|)
    ),
  )

  // Unconsumed values at component finish must be rejected.
  debug_inspect(
    expect_wat_invalid("(component (import \"x\" (value $x u32)))"),
    content=(
      #|SectionParseError(
      #|  11,
      #|  "value index 0 was not used as part of an instantiation, start function, or export",
      #|)
    ),
  )

  // Consuming a value via instantiation satisfies linearity, while re-using it
  // or passing the wrong value type fails.
  let consumed_by_inst = @text.parse_component_wat(
    (
      #|(component
      #|  (component $c (import "x" (value $x u32)) (export "y" (value $x)))
      #|  (import "x" (value $v u32))
      #|  (instance (instantiate $c (with "x" (value $v)))))
    ),
  ) catch {
    e => fail("unexpected WAT parse error: \{e}")
  }
  let parsed_consumed = @model.parse_component(consumed_by_inst) catch {
    e => fail("unexpected binary parse error: \{e}")
  }
  @validator.validate_component(parsed_consumed) catch {
    e => fail("value consumed by instantiation should pass, got \{e}")
  }

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $c (import "x" (value $x u32)) (export "y" (value $x)))
        #|  (import "x" (value $v string))
        #|  (instance (instantiate $c (with "x" (value $v)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"value x\")",
  )

  // Re-using the implicit value slot introduced by exporting a value must fail,
  // and incompatible value export type ascriptions must be rejected.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "x" (value $v u32))
        #|  (import "f" (func $f (param "n" u32)))
        #|  (export $w "y" (value $v) (value u32))
        #|  (start $f (value $w)))
      ),
    ),
    content="SectionParseError(9, \"value index 1 already used\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "x" (value $v string))
        #|  (export "y" (value $v) (value u32)))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Incompatible function export ascription must be rejected at the export
  // declaration before registering the exported alias signature.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m (func (export "f")))
        #|  (core instance $i (instantiate $m))
        #|  (func $nof (canon lift (core func $i "f")))
        #|  (type $ft (func (result u32)))
        #|  (export $f "f" (func $nof) (func (type $ft)))
        #|  (start $f (result (value)))
        #|  (export "v" (value 0)))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // `(eq $v)` value export bounds must check value identity, not only type.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "left" (value $left u32))
        #|  (import "right" (value $right u32))
        #|  (export "a" (value $left) (value (eq $right)))
        #|  (export "b" (value $right)))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  let same_val_identity = @text.parse_component_wat(
    (
      #|(component
      #|  (import "left" (value $left u32))
      #|  (import "right" (value $right (eq $left)))
      #|  (export "a" (value $left) (value (eq $right)))
      #|  (export "b" (value $right)))
    ),
  ) catch {
    e => fail("unexpected WAT parse error: \{e}")
  }
  let parsed_same_val = @model.parse_component(same_val_identity) catch {
    e => fail("unexpected binary parse error: \{e}")
  }
  @validator.validate_component(parsed_same_val) catch {
    e => fail("values sharing an eq bound should pass export check, got \{e}")
  }

  // `future` and `stream` value types must preserve their structure and payload
  // types when validating start arguments.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $t (future u32))
        #|  (import "x" (value $v (type $t)))
        #|  (import "f" (func $f (param "n" u32)))
        #|  (start $f (value $v)))
      ),
    ),
    content=(
      #|SectionParseError(
      #|  9,
      #|  "value type mismatch for component start function argument 0",
      #|)
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $t1 (future u32))
        #|  (type $t2 (future string))
        #|  (import "x" (value $v (type $t1)))
        #|  (import "f" (func $f (param "n" (type $t2))))
        #|  (start $f (value $v)))
      ),
    ),
    content=(
      #|SectionParseError(
      #|  9,
      #|  "value type mismatch for component start function argument 0",
      #|)
    ),
  )

  // Binary component/instance type descriptors must enforce local value bounds
  // on `Value(Eq(idx))`.
  debug_inspect(
    expect_sections_invalid([
      Type([ComponentType([Export("v", [], Value(Eq(99)))])]),
    ]),
    content="InvalidValueIndex(99)",
  )
  debug_inspect(
    expect_sections_invalid([
      Type([InstanceType([Export("v", [], Value(Eq(0)))])]),
    ]),
    content="InvalidValueIndex(0)",
  )
}

///|
test "validate_component_for_instantiation snapshots the validated sections AST" {
  let empty_bytes = @encoder.encode_component_sections([])
  let comp = @model.parse_component(empty_bytes) catch {
    e => fail("parse failed: \{e}")
  }
  // Mutate `sections` before validation; the instantiation snapshot must
  // reflect the exact ordered sections checked by the validator.
  comp.sections.push(Type([DefValType(U32)]))
  @validator.validate_component(comp) catch {
    e => fail("validate_component failed: \{e}")
  }
  let validated = @validator.validate_component_for_instantiation(comp) catch {
    e => fail("validate_component_for_instantiation failed: \{e}")
  }
  // Subsequent caller mutations must not affect the captured snapshot.
  comp.sections.clear()
  let reparsed = @model.parse_component(validated.component_bytes()) catch {
    e => fail("reparsing snapshot failed: \{e}")
  }
  inspect(reparsed.types.length(), content="1")
  assert_eq(reparsed.types[0], DefValType(U32))
}
