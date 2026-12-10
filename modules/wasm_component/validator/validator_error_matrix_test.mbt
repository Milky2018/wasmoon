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

///|
fn expect_wat_valid(wat : String) -> Unit raise {
  let bytes = @text.parse_component_wat(wat) catch {
    e => fail("unexpected WAT parse error: \{e}")
  }
  let comp = @model.parse_component(bytes) catch {
    e => fail("unexpected binary parse error: \{e}")
  }
  @validator.validate_component(comp) catch {
    e => fail("expected component to validate, got \{e}")
  }
}

///|
test "validator checks instance, component, and core module export ascriptions and instance args" {
  // Instance export ascription: incompatible direct function signature (`future` vs `stream`).
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $src (instance (export "f" (func (result (future u32))))))
        #|  (type $dst (instance (export "f" (func (result (stream u32))))))
        #|  (import "i" (instance $i (type $src)))
        #|  (export "o" (instance $i) (instance (type $dst))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Instance export ascription: incompatible function signature inside nested sub-instance.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $src (instance (export "sub" (instance (export "f" (func (result u32)))))))
        #|  (type $dst (instance (export "sub" (instance (export "f" (func (result string)))))))
        #|  (import "i" (instance $i (type $src)))
        #|  (export "o" (instance $i) (instance (type $dst))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Instance export ascription: incompatible exported type and value members.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $src (instance (type $t u32) (export "t" (type (eq $t)))))
        #|  (type $dst (instance (type $t string) (export "t" (type (eq $t)))))
        #|  (import "i" (instance $i (type $src)))
        #|  (export "o" (instance $i) (instance (type $dst))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $src (instance (export "v" (value u32))))
        #|  (type $dst (instance (export "v" (value string))))
        #|  (import "i" (instance $i (type $src)))
        #|  (export "o" (instance $i) (instance (type $dst))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Instance export ascription: fresh `(sub resource)` in target instance type
  // cannot match a fixed concrete instance resource, whereas `(eq $ir)` passes.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "i" (instance $i (export "r" (type $r (sub resource)))))
        #|  (export "o" (instance $i) (instance (export "r" (type (sub resource))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (import "i" (instance $i
      #|    (export "r" (type $r (sub resource)))
      #|    (export "f" (func (param "x" (own $r))))
      #|    (export "extra" (func))))
      #|  (alias export $i "r" (type $ir))
      #|  (export "o" (instance $i) (instance
      #|    (export "r" (type $r2 (eq $ir)))
      #|    (export "f" (func (param "x" (own $r2)))))))
    ),
  )

  // Symmetric path: component instantiation with an incompatible instance arg.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $c
        #|    (import "i" (instance (export "f" (func (result (stream u32)))))))
        #|  (import "i" (instance $i (export "f" (func (result (future u32))))))
        #|  (instance (instantiate $c (with "i" (instance $i)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"function\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $c
        #|    (import "i" (instance (export "sub" (instance (export "f" (func (result string))))))))
        #|  (import "i" (instance $i (export "sub" (instance (export "f" (func (result u32)))))))
        #|  (instance (instantiate $c (with "i" (instance $i)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"function\")",
  )

  // Nested instance resource substitution during component instantiation.
  expect_wat_valid(
    (
      #|(component
      #|  (component $c
      #|    (import "i" (instance
      #|      (export "sub" (instance
      #|        (export "r" (type $r (sub resource)))
      #|        (export "f" (func (param "x" (own $r)))))))))
      #|  (import "i" (instance $i
      #|    (export "sub" (instance
      #|      (export "r" (type $r (sub resource)))
      #|      (export "f" (func (param "x" (own $r))))))))
      #|  (instance (instantiate $c (with "i" (instance $i)))))
    ),
  )

  // Component export ascription (in a nested component): covariant export
  // mismatch, contravariant import mismatch, and valid existential resource export.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $inner
        #|    (component $c
        #|      (core module $m (func (export "f") (result i32) i32.const 0))
        #|      (core instance $mi (instantiate $m))
        #|      (func $fn (result u32) (canon lift (core func $mi "f")))
        #|      (export "f" (func $fn)))
        #|    (export "c" (component $c) (component (export "f" (func (result string)))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $inner
        #|    (component $c (import "f" (func (result u32))))
        #|    (export "c" (component $c) (component (import "f" (func (result string)))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component $inner
      #|    (component $c
      #|      (type $r (resource (rep i32)))
      #|      (instance $i (export "r" (type $r)))
      #|      (export "o" (instance $i)))
      #|    (export "c" (component $c) (component
      #|      (export "o" (instance (export "r" (type (sub resource)))))))))
    ),
  )

  // Core module export ascription: incompatible signature must fail.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m (func (export "f") (result i32) i32.const 0))
        #|  (export "m" (core module $m) (core module (export "f" (func (result i64))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )
}

///|
test "validator preserves and checks value equality constraints across instance and component boundaries" {
  // Instantiating a component that requires `b == a` with two independent values must fail.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $c
        #|    (import "a" (value $a u32))
        #|    (import "b" (value $b (eq $a)))
        #|    (export "x" (value $a))
        #|    (export "y" (value $b)))
        #|  (import "left" (value $left u32))
        #|  (import "right" (value $right u32))
        #|  (instance (instantiate $c (with "a" (value $left)) (with "b" (value $right)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"value b\")",
  )

  // Supplying values declared equal satisfies the child component's `(eq $a)` import,
  // and projecting the child's equal exports preserves equality across instantiation.
  expect_wat_valid(
    (
      #|(component
      #|  (component $c
      #|    (import "a" (value $a u32))
      #|    (import "b" (value $b (eq $a)))
      #|    (export "x" (value $a))
      #|    (export "y" (value $b)))
      #|  (import "left" (value $left u32))
      #|  (import "right" (value $right (eq $left)))
      #|  (instance $inst (instantiate $c (with "a" (value $left)) (with "b" (value $right))))
      #|  (alias export $inst "x" (value $x))
      #|  (alias export $inst "y" (value $y))
      #|  (export "x" (value $x) (value (eq $y)))
      #|  (export "y" (value $y)))
    ),
  )

  // Projecting two exports declared equal on an imported instance preserves equality.
  expect_wat_valid(
    (
      #|(component
      #|  (import "i" (instance $i
      #|    (export "a" (value $a u32))
      #|    (export "b" (value (eq $a)))))
      #|  (alias export $i "a" (value $x))
      #|  (alias export $i "b" (value $y))
      #|  (export "x" (value $x) (value (eq $y)))
      #|  (export "y" (value $y)))
    ),
  )

  // Two distinct imported instances sharing the same `InstanceType` must NOT have
  // cross-instance value equality.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $it (instance
        #|    (export "a" (value $a u32))
        #|    (export "b" (value (eq $a)))))
        #|  (import "i1" (instance $i1 (type $it)))
        #|  (import "i2" (instance $i2 (type $it)))
        #|  (alias export $i1 "a" (value $x1))
        #|  (alias export $i2 "a" (value $x2))
        #|  (export "x1" (value $x1) (value (eq $x2)))
        #|  (export "x2" (value $x2)))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Instance export ascription cannot fabricate equality between independent value exports.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "i" (instance $i
        #|    (export "a" (value u32))
        #|    (export "b" (value u32))))
        #|  (export "o" (instance $i) (instance
        #|    (export "a" (value $a u32))
        #|    (export "b" (value (eq $a))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Instantiation with an instance arg whose exports are independent when child expects equal must fail.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $c
        #|    (import "i" (instance
        #|      (export "a" (value $a u32))
        #|      (export "b" (value (eq $a))))))
        #|  (import "i" (instance $i
        #|    (export "a" (value u32))
        #|    (export "b" (value u32))))
        #|  (instance (instantiate $c (with "i" (instance $i)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"value b\")",
  )

  // Explicit wrapped sort-index WAT forms validate end-to-end.
  expect_wat_valid(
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
      #|    (export "v2" (value (eq (value $v))))
      #|    (export "v3" (value (eq (value 0))))))
      #|  (type (component
      #|    (import "r" (type $r (sub resource)))
      #|    (export "r2" (type (eq (type $r))))
      #|    (export "f" (func (param "h" (own (type $r)))))))
      #|  (import "inst" (instance $inst (export "iv" (value u32))))
      #|  (alias export (instance $inst) "iv" (value $iv))
      #|  (import "v0" (value $v0 (eq (value $iv))))
      #|  (import "v1" (value $v1 (eq (value $v0))))
      #|  (export "out0" (value $v0) (value (eq (value $v1))))
      #|  (export "out1" (value $v1) (value (eq (value $iv))))
      #|  (export "out2" (value $iv))
      #|  (core module $m (func (export "f")))
      #|  (export "m" (core module $m) (core module (export "f" (func)))))
    ),
  )
}

///|
test "validator checks imported-instance resource correspondences, nested component subtyping, input-to-output value equality, and bare value type identifiers" {
  // Imported-instance `(sub resource)` correspondences must carry into later
  // `(eq $r)` import and export checks even when outer resources shift IDs.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "unrelated" (instance (export "r" (type (sub resource)))))
      #|    (type $ct (component
      #|      (import "i" (instance $i (export "r" (type (sub resource)))))
      #|      (alias export $i "r" (type $r))
      #|      (import "rr" (type (eq $r)))
      #|      (export "out" (type (eq $r)))))
      #|    (component $child
      #|      (import "i" (instance $i (export "r" (type (sub resource)))))
      #|      (alias export $i "r" (type $r))
      #|      (import "rr" (type $rr (eq $r)))
      #|      (export "out" (type $rr)))
      #|    (export "child" (component $child) (component (type $ct)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (type $ct (component
        #|      (import "i1" (instance $i1 (export "r" (type (sub resource)))))
        #|      (import "i2" (instance $i2 (export "r" (type (sub resource)))))
        #|      (alias export $i2 "r" (type $r2))
        #|      (import "rr" (type (eq $r2)))))
        #|    (component $child
        #|      (import "i1" (instance $i1 (export "r" (type (sub resource)))))
        #|      (import "i2" (instance $i2 (export "r" (type (sub resource)))))
        #|      (alias export $i1 "r" (type $r1))
        #|      (import "rr" (type (eq $r1))))
        #|    (export "child" (component $child) (component (type $ct)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Component export ascription must recursively check nested component and
  // core module interfaces, as well as component instantiation arguments.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (component $actual
        #|      (component $helper)
        #|      (export "helper" (component $helper)))
        #|    (type $expected (component
        #|      (export "helper" (component (export "required" (func))))))
        #|    (export "child" (component $actual) (component (type $expected)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (component $actual
        #|      (component $helper
        #|        (import "f" (func (result u32))))
        #|      (export "helper" (component $helper)))
        #|    (type $expected (component
        #|      (export "helper" (component
        #|        (import "f" (func (result string)))))))
        #|    (export "child" (component $actual) (component (type $expected)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (component $actual
      #|      (component $helper
      #|        (core module $m (func (export "f")))
      #|        (core instance $mi (instantiate $m))
      #|        (func $req (canon lift (core func $mi "f")))
      #|        (export "required" (func $req))
      #|        (export "extra" (func $req)))
      #|      (export "helper" (component $helper)))
      #|    (type $expected (component
      #|      (export "helper" (component (export "required" (func))))))
      #|    (export "child" (component $actual) (component (type $expected)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $consumer
        #|    (import "c" (component (export "required" (func)))))
        #|  (component $empty)
        #|  (instance (instantiate $consumer (with "c" (component $empty)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"c\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (component $empty)
        #|    (instance $i (export "c" (component $empty)))
        #|    (export "o" (instance $i) (instance
        #|      (export "c" (component (export "required" (func))))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Component export ascription must preserve input-to-output value identities.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $wrapper
        #|    (component $child
        #|      (import "a" (value $a u32))
        #|      (import "b" (value $b u32))
        #|      (export "out" (value $b))
        #|      (export "other" (value $a)))
        #|    (export "child" (component $child) (component
        #|      (import "a" (value $a u32))
        #|      (import "b" (value $b u32))
        #|      (export "out" (value (eq $a)))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component $wrapper
      #|    (component $child
      #|      (import "a" (value $a u32))
      #|      (import "b" (value $b u32))
      #|      (export "out" (value $b))
      #|      (export "other" (value $a)))
      #|    (export "child" (component $child) (component
      #|      (import "a" (value $a u32))
      #|      (import "b" (value $b u32))
      #|      (export "out" (value (eq $b)))))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component $wrapper
      #|    (component $child
      #|      (import "a" (value $a u32))
      #|      (import "b" (value $b u32))
      #|      (export "out" (value $b))
      #|      (export "other" (value $a)))
      #|    (export "child" (component $child) (component
      #|      (import "a" (value $a u32))
      #|      (import "b" (value (eq $a)))
      #|      (export "out" (value (eq $a)))))))
    ),
  )

  // Bare type identifiers in `(value $t)` export ascription and imports.
  expect_wat_valid(
    (
      #|(component
      #|  (type $t u32)
      #|  (export "t" (type $t))
      #|  (import "v" (value $v (type $t)))
      #|  (export "x" (value $v) (value $t)))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $t u32)
        #|  (type $s string)
        #|  (export "t" (type $t))
        #|  (export "s" (type $s))
        #|  (import "v" (value $v (type $t)))
        #|  (export "x" (value $v) (value $s)))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Outer-aliased core function types inside `(core type (module ...))` must
  // enforce signatures across export ascription, instantiation, and nested
  // component types.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft (func (result i64)))
        #|  (core type $mt (module
        #|    (alias outer 1 $ft (type $for-export))
        #|    (export "f" (func (type $for-export)))))
        #|  (core module $m (func (export "f") (result i32) i32.const 0))
        #|  (export "m" (core module $m) (core module (type $mt))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (core type $ft (func (result i64)))
      #|  (core type $mt (module
      #|    (alias outer 1 $ft (type $for-export))
      #|    (export "f" (func (type $for-export)))))
      #|  (core module $m (func (export "f") (result i64) i64.const 0))
      #|  (export "m" (core module $m) (core module (type $mt))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft (func (result i64)))
        #|  (component $consumer
        #|    (alias outer 1 $ft (core type $ft2))
        #|    (core type $mt (module
        #|      (alias outer 1 $ft2 (type $for-export))
        #|      (export "f" (func (type $for-export)))))
        #|    (import "m" (core module (type $mt))))
        #|  (core module $m (func (export "f") (result i32) i32.const 0))
        #|  (instance (instantiate $consumer (with "m" (core module $m)))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"export f\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft (func (result i64)))
        #|  (component
        #|    (type $ct (component
        #|      (core type $mt (module
        #|        (alias outer 3 0 (type $t))
        #|        (export "f" (func (type $t)))))
        #|      (export "m" (core module (type $mt)))))
        #|    (component $c
        #|      (core module $m (func (export "f") (result i32) i32.const 0))
        #|      (export "m" (core module $m)))
        #|    (export "c" (component $c) (component (type $ct)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Enclosing imported/instantiated resource correspondences must propagate
  // into nested component-type imports and instantiation arguments.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $ct (component
      #|      (import "r" (type $r (sub resource)))
      #|      (type $nested (component
      #|        (alias outer $ct $r (type $r))
      #|        (import "re" (type (eq $r)))))
      #|      (import "dep" (component (type $nested)))))
      #|    (component $child
      #|      (import "r" (type $r (sub resource)))
      #|      (type $nested (component
      #|        (alias outer $child $r (type $r))
      #|        (import "re" (type (eq $r)))))
      #|      (import "dep" (component (type $nested))))
      #|    (export "child" (component $child) (component (type $ct)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (type $ct (component
        #|      (import "r1" (type $r1 (sub resource)))
        #|      (import "r2" (type $r2 (sub resource)))
        #|      (type $nested (component
        #|        (alias outer $ct $r1 (type $r))
        #|        (import "re" (type (eq $r)))))
        #|      (import "dep" (component (type $nested)))))
        #|    (component $child
        #|      (import "r1" (type $r1 (sub resource)))
        #|      (import "r2" (type $r2 (sub resource)))
        #|      (type $nested (component
        #|        (alias outer $child $r2 (type $r))
        #|        (import "re" (type (eq $r)))))
        #|      (import "dep" (component (type $nested))))
        #|    (export "child" (component $child) (component (type $ct)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $ct (component
      #|      (import "r" (type $r (sub resource)))
      #|      (type $nested (component
      #|        (alias outer $ct $r (type $r0))
      #|        (import "r-named" (type $rn (eq $r0)))
      #|        (import "re" (type $re (sub resource)))
      #|        (export "f" (func (param "a" (own $re)) (param "b" (own $rn))))))
      #|      (import "dep" (component (type $nested)))))
      #|    (component $child
      #|      (import "r" (type $r (sub resource)))
      #|      (type $nested (component
      #|        (alias outer $child $r (type $r0))
      #|        (import "r-named" (type $rn (eq $r0)))
      #|        (import "re" (type (eq $rn)))
      #|        (export "f" (func (param "a" (own $rn)) (param "b" (own $rn))))))
      #|      (import "dep" (component (type $nested))))
      #|    (export "child" (component $child) (component (type $ct)))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component $host
      #|    (import "local-r" (type $local_r (sub resource)))
      #|    (component $parent
      #|      (import "r" (type $r (sub resource)))
      #|      (type $nested (component
      #|        (alias outer $parent $r (type $r))
      #|        (import "re" (type (eq $r)))))
      #|      (import "dep" (component (type $nested))))
      #|    (type $actual_dep_ty (component
      #|      (alias outer $host $local_r (type $lr))
      #|      (import "re" (type (eq $lr)))))
      #|    (import "dep-in" (component $actual_dep (type $actual_dep_ty)))
      #|    (instance (instantiate $parent
      #|      (with "r" (type $local_r))
      #|      (with "dep" (component $actual_dep))))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $host
        #|    (import "local-r1" (type $local_r1 (sub resource)))
        #|    (import "local-r2" (type $local_r2 (sub resource)))
        #|    (component $parent
        #|      (import "r" (type $r (sub resource)))
        #|      (type $nested (component
        #|        (alias outer $parent $r (type $r))
        #|        (import "re" (type (eq $r)))))
        #|      (import "dep" (component (type $nested))))
        #|    (type $actual_dep_ty (component
        #|      (alias outer $host $local_r2 (type $lr))
        #|      (import "re" (type (eq $lr)))))
        #|    (import "dep-in" (component $actual_dep (type $actual_dep_ty)))
        #|    (instance (instantiate $parent
        #|      (with "r" (type $local_r1))
        #|      (with "dep" (component $actual_dep))))))
      ),
    ),
    content="ComponentImportTypeMismatch(\"dep\")",
  )

  // Aliased `InstanceType` and `ComponentType` interfaces must resolve core
  // types in their defining lexical scope rather than the caller's scope.
  expect_wat_valid(
    (
      #|(component
      #|  (core type $ft64 (func (result i64)))
      #|  (type $it (instance
      #|    (core type $mt (module
      #|      (alias outer 2 $ft64 (type $t))
      #|      (export "f" (func (type $t)))))
      #|    (export "m" (core module (type $mt)))))
      #|  (component $child
      #|    (core type $ft32 (func (result i32)))
      #|    (alias outer 1 $it (type $it_local))
      #|    (type $wrapper (component
      #|      (alias outer 1 $it_local (type $it_inner))
      #|      (export "i" (instance (type $it_inner)))))
      #|    (component $impl
      #|      (core module $m (func (export "f") (result i64) i64.const 0))
      #|      (instance $i (export "m" (core module $m)))
      #|      (export "i" (instance $i)))
      #|    (export "c" (component $impl) (component (type $wrapper)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft64 (func (result i64)))
        #|  (type $it (instance
        #|    (core type $mt (module
        #|      (alias outer 2 $ft64 (type $t))
        #|      (export "f" (func (type $t)))))
        #|    (export "m" (core module (type $mt)))))
        #|  (component $child
        #|    (core type $ft32 (func (result i32)))
        #|    (alias outer 1 $it (type $it_local))
        #|    (type $wrapper (component
        #|      (alias outer 1 $it_local (type $it_inner))
        #|      (export "i" (instance (type $it_inner)))))
        #|    (component $impl
        #|      (core module $m (func (export "f") (result i32) i32.const 0))
        #|      (instance $i (export "m" (core module $m)))
        #|      (export "i" (instance $i)))
        #|    (export "c" (component $impl) (component (type $wrapper)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (core type $ft64 (func (result i64)))
      #|  (type $ct (component
      #|    (core type $mt (module
      #|      (alias outer 2 $ft64 (type $t))
      #|      (export "f" (func (type $t)))))
      #|    (export "m" (core module (type $mt)))))
      #|  (component $child
      #|    (core type $ft32 (func (result i32)))
      #|    (alias outer 1 $ct (type $ct_local))
      #|    (type $wrapper (component
      #|      (alias outer 1 $ct_local (type $ct_inner))
      #|      (export "sub" (component (type $ct_inner)))))
      #|    (component $impl
      #|      (component $sub
      #|        (core module $m (func (export "f") (result i64) i64.const 0))
      #|        (export "m" (core module $m)))
      #|      (export "sub" (component $sub)))
      #|    (export "c" (component $impl) (component (type $wrapper)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft64 (func (result i64)))
        #|  (type $ct (component
        #|    (core type $mt (module
        #|      (alias outer 2 $ft64 (type $t))
        #|      (export "f" (func (type $t)))))
        #|    (export "m" (core module (type $mt)))))
        #|  (component $child
        #|    (core type $ft32 (func (result i32)))
        #|    (alias outer 1 $ct (type $ct_local))
        #|    (type $wrapper (component
        #|      (alias outer 1 $ct_local (type $ct_inner))
        #|      (export "sub" (component (type $ct_inner)))))
        #|    (component $impl
        #|      (component $sub
        #|        (core module $m (func (export "f") (result i32) i32.const 0))
        #|        (export "m" (core module $m)))
        #|      (export "sub" (component $sub)))
        #|    (export "c" (component $impl) (component (type $wrapper)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (core type $ft64 (func (result i64)))
      #|  (type $it (instance
      #|    (core type $mt (module
      #|      (alias outer 2 $ft64 (type $t))
      #|      (export "f" (func (type $t)))))
      #|    (export "m" (core module (type $mt)))))
      #|  (component $child
      #|    (core type $ft32 (func (result i32)))
      #|    (alias outer 1 $it (type $it0))
      #|    (import "pkg" (instance $pkg
      #|      (alias outer 1 $it0 (type $it1))
      #|      (export "it" (type (eq $it1)))))
      #|    (alias export $pkg "it" (type $my-it))
      #|    (core module $m (func (export "f") (result i64) i64.const 0))
      #|    (instance $i (export "m" (core module $m)))
      #|    (export "out" (instance $i) (instance (type $my-it)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft64 (func (result i64)))
        #|  (type $it (instance
        #|    (core type $mt (module
        #|      (alias outer 2 $ft64 (type $t))
        #|      (export "f" (func (type $t)))))
        #|    (export "m" (core module (type $mt)))))
        #|  (component $child
        #|    (core type $ft32 (func (result i32)))
        #|    (alias outer 1 $it (type $it0))
        #|    (import "pkg" (instance $pkg
        #|      (alias outer 1 $it0 (type $it1))
        #|      (export "it" (type (eq $it1)))))
        #|    (alias export $pkg "it" (type $my-it))
        #|    (core module $m (func (export "f") (result i32) i32.const 0))
        #|    (instance $i (export "m" (core module $m)))
        #|    (export "out" (instance $i) (instance (type $my-it)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  // Outer core module aliases must preserve module export/import signatures
  // across depths and enforce outer index bounds.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m (func (export "f") (result i32) i32.const 0))
        #|  (component $nested
        #|    (alias outer 1 $m (core module $m_outer))
        #|    (export "m" (core module $m_outer)
        #|      (core module (export "f" (func (result i64)))))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (core module $m (func (export "f") (result i64) i64.const 0))
      #|  (component $nested
      #|    (alias outer 1 $m (core module $m_outer))
      #|    (export "m" (core module $m_outer)
      #|      (core module (export "f" (func (result i64)))))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (alias outer 1 0 (core module))))
      ),
    ),
    content="InvalidCoreModuleIndex(0)",
  )

  // Equality-bound outer resource exports must retain their outer resource
  // identity on instantiation while existential/local resources stay fresh.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "r" (type $r (sub resource)))
      #|    (type $maker-type (component
      #|      (alias outer 1 $r (type $outer-r))
      #|      (export "r" (type (eq $outer-r)))))
      #|    (import "maker" (component $maker (type $maker-type)))
      #|    (instance $out (instantiate $maker))
      #|    (alias export $out "r" (type $result-r))
      #|    (export "result-r" (type $result-r) (type (eq $r)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (import "r" (type $r (sub resource)))
        #|    (type $maker-type (component
        #|      (export "r" (type (sub resource)))))
        #|    (import "maker" (component $maker (type $maker-type)))
        #|    (instance $out (instantiate $maker))
        #|    (alias export $out "r" (type $result-r))
        #|    (export "result-r" (type $result-r) (type (eq $r)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (component $sub
        #|      (type $x (resource (rep i32)))
        #|      (export "sr" (type $x)))
        #|    (component $maker
        #|      (alias outer 1 $sub (component $sub))
        #|      (instance $si (instantiate $sub))
        #|      (alias export $si "sr" (type $sr))
        #|      (export "r" (type $sr)))
        #|    (instance $m1 (instantiate $maker))
        #|    (instance $m2 (instantiate $maker))
        #|    (alias export $m1 "r" (type $r1))
        #|    (alias export $m2 "r" (type $r2))
        #|    (export "r1" (type $r1))
        #|    (export "r2" (type $r2) (type (eq $r1)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $maker-type (component
      #|      (export "inst" (instance $i (export "r1" (type (sub resource)))))
      #|      (alias export $i "r1" (type $x))
      #|      (export "r2" (type (eq $x)))))
      #|    (import "maker" (component $maker (type $maker-type)))
      #|    (instance $out (instantiate $maker))
      #|    (alias export $out "inst" (instance $oi))
      #|    (alias export $oi "r1" (type $a))
      #|    (alias export $out "r2" (type $b))
      #|    (export "a" (type $a))
      #|    (export "b" (type $b) (type (eq $a)))))
    ),
  )

  // Exported `FuncType`, `InstanceType`, and `ComponentType` slots from
  // instantiated components must not collide with unrelated local `Other`
  // types and must apply the instantiation's resource substitutions.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $decoy (func))
      #|    (component $maker
      #|      (type $wanted (func (param "x" u32)))
      #|      (export "ft" (type $wanted)))
      #|    (instance $made (instantiate $maker))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "f" (func $f (type $ft)))
      #|    (export "f" (func $f) (func (param "x" u32)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (type $decoy (func))
        #|    (component $maker
        #|      (type $wanted (func (param "x" u32)))
        #|      (export "ft" (type $wanted)))
        #|    (instance $made (instantiate $maker))
        #|    (alias export $made "ft" (type $ft))
        #|    (import "f" (func $f (type $ft)))
        #|    (export "f" (func $f) (func))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "r" (type $r (sub resource)))
      #|    (component $maker
      #|      (import "r" (type $r (sub resource)))
      #|      (type $it (instance
      #|        (alias outer 1 $r (type $captured))
      #|        (export "r" (type (eq $captured)))))
      #|      (export "it" (type $it)))
      #|    (instance $made (instantiate $maker (with "r" (type $r))))
      #|    (alias export $made "it" (type $it))
      #|    (instance $actual (export "r" (type $r)))
      #|    (export "out" (instance $actual) (instance (type $it)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (import "r1" (type $r1 (sub resource)))
        #|    (import "r2" (type $r2 (sub resource)))
        #|    (component $maker
        #|      (import "r" (type $r (sub resource)))
        #|      (type $it (instance
        #|        (alias outer 1 $r (type $captured))
        #|        (export "r" (type (eq $captured)))))
        #|      (export "it" (type $it)))
        #|    (instance $made (instantiate $maker (with "r" (type $r1))))
        #|    (alias export $made "it" (type $it))
        #|    (instance $actual (export "r" (type $r2)))
        #|    (export "out" (instance $actual) (instance (type $it)))))
      ),
    ),
    content="AscribedExportTypeIncompatible",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "r" (type $r (sub resource)))
      #|    (type $decoy (func))
      #|    (component $maker
      #|      (import "r" (type $mr (sub resource)))
      #|      (type $wanted (func (param "x" (own $mr))))
      #|      (export "ft" (type $wanted)))
      #|    (instance $made (instantiate $maker (with "r" (type $r))))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "f" (func $f (type $ft)))
      #|    (export "f" (func $f) (func (param "x" (own $r))))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (type $local_r (resource (rep i32)))
        #|    (component $maker
        #|      (import "r" (type $mr (sub resource)))
        #|      (type $wanted (func (param "x" (own $mr))))
        #|      (export "ft" (type $wanted)))
        #|    (instance $made (instantiate $maker (with "r" (type $local_r))))
        #|    (alias export $made "ft" (type $ft))
        #|    (import "f" (func $f (type $ft)))))
      ),
    ),
    content="SectionParseError(10, \"func not valid to be used as import\")",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "r" (type $r (sub resource)))
      #|    (component $inner_maker
      #|      (import "ir" (type $ir (sub resource)))
      #|      (type $it (instance
      #|        (alias outer 1 $ir (type $c))
      #|        (export "r" (type (eq $c)))))
      #|      (export "it" (type $it)))
      #|    (component $outer_maker
      #|      (alias outer 1 $inner_maker (component $im))
      #|      (import "or" (type $or (sub resource)))
      #|      (instance $m1 (instantiate $im (with "ir" (type $or))))
      #|      (alias export $m1 "it" (type $it1))
      #|      (export "it" (type $it1)))
      #|    (instance $m2 (instantiate $outer_maker (with "or" (type $r))))
      #|    (alias export $m2 "it" (type $it2))
      #|    (instance $actual (export "r" (type $r)))
      #|    (export "out" (instance $actual) (instance (type $it2)))))
    ),
  )

  // Plain function exports, inline-instance function exports, and `canon lift`
  // using a foreign `FuncType` slot must resolve parameter indices in the
  // defining scope rather than colliding with the caller's type indices.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type (record (field "a" string)))
      #|    (component $maker
      #|      (type $args (tuple u32))
      #|      (type $sig (func (param "x" $args)))
      #|      (export "sig" (type $sig)))
      #|    (instance $made (instantiate $maker))
      #|    (alias export $made "sig" (type $sig))
      #|    (import "f" (func $f (type $sig)))
      #|    (core module $m (func (export "g") (param i32)))
      #|    (core instance $mi (instantiate $m))
      #|    (func $g (type $sig) (canon lift (core func $mi "g")))
      #|    (export "f" (func $f))
      #|    (instance $inline (export "f" (func $f)) (export "g" (func $g)))
      #|    (export "inst" (instance $inline))))
    ),
  )

  // Duplicate local defined types must remain index-checked on plain and
  // inline-instance function exports.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $r1 (record (field "a" u32)))
        #|  (type $r2 (record (field "a" u32)))
        #|  (export "r1" (type $r1))
        #|  (core module $m (func (export "f") (param i32)))
        #|  (core instance $mi (instantiate $m))
        #|  (func $f (param "x" $r2) (canon lift (core func $mi "f")))
        #|  (export "f" (func $f)))
      ),
    ),
    content="SectionParseError(11, \"func not valid to be used as export\")",
  )

  // Resource and defined-type aliases from imported instances (and their
  // nested sub-instances) are valid in subsequent function imports, whereas
  // aliases from exported local instances are not.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "pkg" (instance $pkg (export "r" (type (sub resource)))))
      #|    (alias export $pkg "r" (type $r))
      #|    (component $maker
      #|      (import "r" (type $mr (sub resource)))
      #|      (type $sig (func (param "self" (borrow $mr))))
      #|      (export "ft" (type $sig)))
      #|    (instance $made (instantiate $maker (with "r" (type $r))))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "check" (func $f (type $ft)))
      #|    (import "direct" (func $g (param "self" (borrow $r))))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "pkg" (instance $pkg
      #|      (export "sub" (instance (export "r" (type (sub resource)))))))
      #|    (alias export $pkg "sub" (instance $sub))
      #|    (alias export $sub "r" (type $r))
      #|    (component $maker
      #|      (import "r" (type $mr (sub resource)))
      #|      (type $sig (func (param "self" (borrow $mr))))
      #|      (export "ft" (type $sig)))
      #|    (instance $made (instantiate $maker (with "r" (type $r))))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "check" (func $f (type $ft)))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (type $local_r (resource (rep i32)))
        #|    (instance $i (export "r" (type $local_r)))
        #|    (export $ei "ei" (instance $i))
        #|    (alias export $ei "r" (type $er))
        #|    (import "check" (func $f (param "self" (borrow $er))))))
      ),
    ),
    content="SectionParseError(10, \"func not valid to be used as import\")",
  )

  // Same-scope `outer 0` aliases and inline-instance projections of imported
  // types preserve import visibility, whereas instance-aliased functions with
  // unexported resource parameters remain rejected on export.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "r" (type $r (sub resource)))
      #|    (alias outer 0 $r (type $r0))
      #|    (instance $local (export "r" (type $r0)))
      #|    (alias export $local "r" (type $lr))
      #|    (import "check" (func $f (param "self" (borrow $lr))))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (component $maker
        #|      (type $r (resource (rep i32)))
        #|      (core module $m (func (export "f") (param i32)))
        #|      (core instance $mi (instantiate $m))
        #|      (func $f (param "x" (own $r)) (canon lift (core func $mi "f")))
        #|      (export "r" (type $r))
        #|      (export "f" (func $f)))
        #|    (instance $made (instantiate $maker))
        #|    (alias export $made "f" (func $f))
        #|    (export "f" (func $f))))
      ),
    ),
    content="SectionParseError(11, \"func not valid to be used as export\")",
  )

  // Types named by imported and exported instances (including nested
  // sub-instances) are visible when validating re-exported or imported
  // functions even without an explicit `(alias export ... (type ...))`.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "api" (instance $i
      #|      (export "r" (type $r (sub resource)))
      #|      (export "f" (func (param "x" (own $r))))))
      #|    (alias export $i "f" (func $f))
      #|    (export "f" (func $f))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "api" (instance $i (export "r" (type (sub resource)))))
      #|    (component $maker
      #|      (import "api" (instance $mi (export "r" (type (sub resource)))))
      #|      (alias export $mi "r" (type $mr))
      #|      (type $sig (func (param "x" (own $mr))))
      #|      (export "ft" (type $sig)))
      #|    (instance $made (instantiate $maker (with "api" (instance $i))))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "check" (func $f (type $ft)))
      #|    (export "check" (func $f))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (component $maker
      #|      (type $r0 (resource (rep i32)))
      #|      (export $r "r" (type $r0))
      #|      (core module $m (func (export "f") (param i32)))
      #|      (core instance $mi (instantiate $m))
      #|      (func $f (param "x" (own $r)) (canon lift (core func $mi "f")))
      #|      (export "f" (func $f)))
      #|    (instance $made (instantiate $maker))
      #|    (export $api "api" (instance $made))
      #|    (alias export $api "f" (func $f))
      #|    (export "f" (func $f))))
    ),
  )

  // Canonical ABI validation for `canon lift` and `canon lower` must resolve
  // every nested type reference in its own defining scope and also check
  // instance-aliased functions on `canon lower`.
  expect_wat_valid(
    (
      #|(component
      #|  (type $word u32)
      #|  (type $payload (tuple $word))
      #|  (component $maker
      #|    (type $unrelated string)
      #|    (alias outer 1 $payload (type $payload))
      #|    (type $sig (func (param "p" $payload)))
      #|    (export "ft" (type $sig)))
      #|  (instance $made (instantiate $maker))
      #|  (alias export $made "ft" (type $ft))
      #|  (import "imp" (func $imp (type $ft)))
      #|  (core func (canon lower (func $imp)))
      #|  (core module $m (func (export "f") (param i32)))
      #|  (core instance $i (instantiate $m))
      #|  (func (type $ft) (canon lift (core func $i "f"))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "api" (instance $i
        #|    (export "f" (func (param "s" string)))))
        #|  (alias export $i "f" (func $f))
        #|  (core func (canon lower (func $f))))
      ),
    ),
    content="MissingCanonOption(\"memory\")",
  )

  // `canon lower` and `canon lift` using the `gc` ABI do not apply the
  // linear-memory 16-flat-parameter or string-memory requirements, while still
  // enforcing `gc` / `core-type` option pairing rules.
  expect_wat_valid(
    (
      #|(component
      #|  (import "api" (instance $i
      #|    (export "f" (func
      #|      (param "a0" u32) (param "a1" u32) (param "a2" u32) (param "a3" u32)
      #|      (param "a4" u32) (param "a5" u32) (param "a6" u32) (param "a7" u32)
      #|      (param "a8" u32) (param "a9" u32) (param "a10" u32) (param "a11" u32)
      #|      (param "a12" u32) (param "a13" u32) (param "a14" u32) (param "a15" u32)
      #|      (param "a16" u32)))))
      #|  (alias export $i "f" (func $f))
      #|  (core type $ct (func
      #|    (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)))
      #|  (core func (canon lower (func $f) gc (core-type $ct))))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "f" (func $f))
        #|  (core func (canon lower (func $f) gc)))
      ),
    ),
    content="MissingCanonOption(\"core-type\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "f" (func $f))
        #|  (core type $ct (func))
        #|  (core func (canon lower (func $f) (core-type $ct))))
      ),
    ),
    content="CanonOptionNotAllowed(\"core-type\")",
  )

  // Independent records with identical fields do not satisfy export visibility
  // without an explicit ascription, whereas records sharing a defining
  // identity (via imported-record instantiation or a shared `InstanceType`) do.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (component
        #|    (import "unrelated" (instance $u
        #|      (type $r0 (record (field "a" u32)))
        #|      (export "rec" (type (eq $r0)))))
        #|    (component $maker
        #|      (type $r0 (record (field "a" u32)))
        #|      (export $r "rec" (type $r0))
        #|      (core module $m (func (export "f") (param i32)))
        #|      (core instance $mi (instantiate $m))
        #|      (func $f (param "x" $r) (canon lift (core func $mi "f")))
        #|      (export "f" (func $f)))
        #|    (instance $made (instantiate $maker))
        #|    (alias export $made "f" (func $f))
        #|    (export "f" (func $f))))
      ),
    ),
    content="SectionParseError(11, \"func not valid to be used as export\")",
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (import "api" (instance $u
      #|      (type $r0 (record (field "a" u32)))
      #|      (export "rec" (type (eq $r0)))))
      #|    (alias export $u "rec" (type $rec))
      #|    (component $maker
      #|      (type $r0 (record (field "a" u32)))
      #|      (import "rec" (type $mr (eq $r0)))
      #|      (type $sig (func (param "x" $mr)))
      #|      (export "ft" (type $sig)))
      #|    (instance $made (instantiate $maker (with "rec" (type $rec))))
      #|    (alias export $made "ft" (type $ft))
      #|    (import "f" (func $f (type $ft)))
      #|    (export "f" (func $f))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $it (instance
      #|      (type $r0 (record (field "a" u32)))
      #|      (export "rec" (type $r (eq $r0)))
      #|      (export "f" (func (param "x" $r)))))
      #|    (import "i1" (instance $i1 (type $it)))
      #|    (type $mt (component
      #|      (alias outer 1 $it (type $it2))
      #|      (export "i" (instance (type $it2)))))
      #|    (import "maker" (component $maker (type $mt)))
      #|    (instance $made (instantiate $maker))
      #|    (alias export $made "i" (instance $mi))
      #|    (alias export $mi "f" (func $f))
      #|    (export "f" (func $f))))
    ),
  )

  // Re-exporting an `InstanceType` preserves the defining identity of its
  // nested nominal declarations across both direct second-instance imports and
  // outer-aliased maker components.
  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $it (instance
      #|      (type $r0 (record (field "a" u32)))
      #|      (export "rec" (type $r (eq $r0)))
      #|      (export "f" (func (param "x" $r)))))
      #|    (import "i1" (instance $i1 (type $it)))
      #|    (export $exported_it "it" (type $it))
      #|    (import "i2" (instance $i2 (type $exported_it)))
      #|    (alias export $i2 "f" (func $f))
      #|    (export "f" (func $f))))
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component
      #|    (type $it (instance
      #|      (type $r0 (record (field "a" u32)))
      #|      (export "rec" (type $r (eq $r0)))
      #|      (export "f" (func (param "x" $r)))))
      #|    (import "i1" (instance $i1 (type $it)))
      #|    (export $exported_it "it" (type $it))
      #|    (type $mt (component
      #|      (alias outer 1 $exported_it (type $it2))
      #|      (export "i" (instance (type $it2)))))
      #|    (import "maker" (component $maker (type $mt)))
      #|    (instance $made (instantiate $maker))
      #|    (alias export $made "i" (instance $mi))
      #|    (alias export $mi "f" (func $f))
      #|    (export "f" (func $f))))
    ),
  )

  // GC canonical ABI signature validation for `canon lift` and `canon lower`.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m (func (export "f")))
        #|  (core instance $i (instantiate $m))
        #|  (func (export "f") (param "x" u32) (result u32)
        #|    (canon lift (core func $i "f") gc)))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lift core signature mismatch\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "f" (func $f (param "x" u32) (result u32)))
        #|  (core type $ct (func))
        #|  (core func (canon lower (func $f) gc (core-type $ct))))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lower core signature mismatch\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $s (struct))
        #|  (import "f" (func $f))
        #|  (core func (canon lower (func $f) gc (core-type $s))))
      ),
    ),
    content=(
      #|SectionParseError(
      #|  8,
      #|  "canonical option `core-type` must reference a core function type",
      #|)
    ),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (type $r0 (record (field "b" bool) (field "n" u16) (field "s" string)))
      #|  (import "r" (type $r (eq $r0)))
      #|  (type $opt (option u32))
      #|  (core type $str (array (mut i8)))
      #|  (core type $u16s (array i16))
      #|  (core type $rec (struct (field i8) (field i16) (field (ref $str))))
      #|  (core type $empty (sub (struct)))
      #|  (core type $ft (func
      #|    (param (ref $str) (ref $u16s) (ref $rec) (ref $empty) externref)
      #|    (result (ref null $str))))
      #|  (import "res" (type $res (sub resource)))
      #|  (type $own_res (own $res))
      #|  (type $list_u16 (list u16))
      #|  (import "g" (func $g
      #|    (param "a" string)
      #|    (param "b" $list_u16)
      #|    (param "c" $r)
      #|    (param "d" $opt)
      #|    (param "e" $own_res)
      #|    (result string)))
      #|  (core func (canon lower (func $g) gc (core-type $ft)))
      #|  (core module $m
      #|    (type $str (array i8))
      #|    (type $u16s (array (mut i16)))
      #|    (type $rec (struct (field i8) (field i16) (field (ref $str))))
      #|    (type $empty (struct))
      #|    (func (export "f")
      #|      (param (ref $str) (ref $u16s) (ref $rec) (ref $empty) (ref extern))
      #|      (result (ref $str))
      #|      local.get 0))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "f")
      #|    (param "a" string)
      #|    (param "b" $list_u16)
      #|    (param "c" $r)
      #|    (param "d" $opt)
      #|    (param "e" $own_res)
      #|    (result string)
      #|    (canon lift (core func $i "f") gc)))
    ),
  )

  // GC strings require a concrete `(array i8)`, not `(array i32)` or abstract `(ref array)`.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $bad_arr (array i32))
        #|  (core type $ft (func (param (ref $bad_arr))))
        #|  (import "g" (func $g (param "s" string)))
        #|  (core func (canon lower (func $g) gc (core-type $ft))))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lower core signature mismatch\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core type $ft (func (param (ref array))))
        #|  (import "g" (func $g (param "s" string)))
        #|  (core func (canon lower (func $g) gc (core-type $ft))))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lower core signature mismatch\")",
  )

  // GC records require packed storage (`i8` for `u8`/`bool`, `i16` for `u16`),
  // and GC options/results/variants require an empty `(struct)`.
  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $r0 (record (field "b" u8)))
        #|  (import "r" (type $r (eq $r0)))
        #|  (core type $bad_rec (struct (field i32)))
        #|  (core type $ft (func (param (ref $bad_rec))))
        #|  (import "g" (func $g (param "x" $r)))
        #|  (core func (canon lower (func $g) gc (core-type $ft))))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lower core signature mismatch\")",
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $opt (option u32))
        #|  (core type $nonempty (struct (field i32)))
        #|  (core type $ft (func (param (ref $nonempty))))
        #|  (import "g" (func $g (param "x" $opt)))
        #|  (core func (canon lower (func $g) gc (core-type $ft))))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lower core signature mismatch\")",
  )
}

///|
test "differential & adversarial regressions: InstanceType as-type vs as-instance, closed ComponentType, resource def_id, core rec, GC UTF-16, and context i64" {
  // 1. InstanceType exporting a local record `(eq $r0)` is valid as an
  //    `instance` import/export, invalid when imported/exported directly as a
  //    `type` before `$r0` is named, and becomes valid as a `type` export once
  //    an instance of `$it` has been imported.
  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $it (instance
        #|    (type $r0 (record (field "a" u32)))
        #|    (export "r" (type $re (eq $r0)))
        #|    (export "f" (func (param "x" $re)))))
        #|  (export "it" (type $it)))
      ),
    )
    is SectionParseError(11, _),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (type $it (instance
      #|    (type $r0 (record (field "a" u32)))
      #|    (export "r" (type $re (eq $r0)))
      #|    (export "f" (func (param "x" $re)))))
      #|  (import "i" (instance (type $it)))
      #|  (export "it" (type $it)))
    ),
  )

  // Generative `(sub resource)` inside an InstanceType is NEVER valid when the
  // InstanceType itself is exported as a `type`, even after importing an
  // instance of that InstanceType.
  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (type $it (instance
        #|    (export "res" (type $r (sub resource)))
        #|    (type $own_r (own $r))
        #|    (export "f" (func (param "x" $own_r)))))
        #|  (import "i" (instance (type $it)))
        #|  (export "it" (type $it)))
      ),
    )
    is SectionParseError(11, _),
  )

  // 2. Closed ComponentType rejects outer-aliased compound nominal types unless
  //    rebuilt from types imported/exported by the ComponentType itself.
  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (import "r" (type $r (sub resource)))
        #|  (type $own_r (own $r))
        #|  (type $ct (component
        #|    (alias outer 1 $own_r (type $outer_own))
        #|    (export "f" (func (result $outer_own))))))
      ),
    )
    is SectionParseError(7, _),
  )

  // 3. Nominal resource `def_id`: exporting `(export $r_exp "r" (type $r0))`
  //    names `$r_exp`, NOT the unexported local `$r0`. Instantiating `$maker`
  //    with `$r0` produces a function whose signature references an unexported
  //    defined resource type, whereas instantiating with `$r_exp` is valid.
  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $maker
        #|    (import "r" (type $ri (sub resource)))
        #|    (type $own_ri (own $ri))
        #|    (import "mk" (func $mk (result $own_ri)))
        #|    (export "out" (func $mk)))
        #|  (core module $m (func (export "mk") (result i32) (i32.const 1)))
        #|  (core instance $mi (instantiate $m))
        #|  (type $r0 (resource (rep i32)))
        #|  (export $r_exp "r" (type $r0))
        #|  (type $own_r0 (own $r0))
        #|  (func $mk0 (result $own_r0) (canon lift (core func $mi "mk")))
        #|  (instance $inst (instantiate $maker
        #|    (with "r" (type $r0))
        #|    (with "mk" (func $mk0))))
        #|  (alias export $inst "out" (func $out))
        #|  (export "out" (func $out)))
      ),
    )
    is SectionParseError(11, _),
  )

  expect_wat_valid(
    (
      #|(component
      #|  (component $maker
      #|    (import "r" (type $ri (sub resource)))
      #|    (type $own_ri (own $ri))
      #|    (import "mk" (func $mk (result $own_ri)))
      #|    (export "out" (func $mk)))
      #|  (core module $m (func (export "mk") (result i32) (i32.const 1)))
      #|  (core instance $mi (instantiate $m))
      #|  (type $r0 (resource (rep i32)))
      #|  (export $r_exp "r" (type $r0))
      #|  (type $own_rexp (own $r_exp))
      #|  (func $mk_exp (result $own_rexp) (canon lift (core func $mi "mk")))
      #|  (instance $inst (instantiate $maker
      #|    (with "r" (type $r_exp))
      #|    (with "mk" (func $mk_exp))))
      #|  (alias export $inst "out" (func $out))
      #|  (export "out" (func $out)))
    ),
  )

  // 4. Multi-type `(core rec ...)` outer alias preserves exact rec-group
  //    identity across module boundaries (matching rec group passes; swapped
  //    member order fails).
  expect_wat_valid(
    (
      #|(component
      #|  (core module $def
      #|    (rec
      #|      (type $a (struct (field i32)))
      #|      (type $b (struct (field i64))))
      #|    (func (export "make") (result (ref $a))
      #|      (struct.new $a (i32.const 7))))
      #|  (core instance $di (instantiate $def))
      #|  (core module $use_ok
      #|    (rec
      #|      (type $a (struct (field i32)))
      #|      (type $b (struct (field i64))))
      #|    (import "env" "make" (func (result (ref $a)))))
      #|  (core instance (instantiate $use_ok (with "env" (instance $di)))))
    ),
  )

  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $def
        #|    (rec
        #|      (type $a (struct (field i32)))
        #|      (type $b (struct (field i64))))
        #|    (func (export "make") (result (ref $a))
        #|      (struct.new $a (i32.const 7))))
        #|  (core instance $di (instantiate $def))
        #|  (core module $use_bad
        #|    (rec
        #|      (type $b (struct (field i64)))
        #|      (type $a (struct (field i32))))
        #|    (import "env" "make" (func (result (ref $a)))))
        #|  (core instance (instantiate $use_bad (with "env" (instance $di)))))
      ),
    )
    is CoreModuleError(_),
  )

  // 5. GC `string-encoding=utf16` requires `(array (mut? i16))`, rejecting `(array i8)`.
  expect_wat_valid(
    (
      #|(component
      #|  (core module $m
      #|    (type $s16 (array i16))
      #|    (func (export "len") (param (ref $s16)) (result i32)
      #|      (array.len (local.get 0))))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "len") (param "s" string) (result u32)
      #|    (canon lift (core func $i "len") gc string-encoding=utf16)))
    ),
  )

  debug_inspect(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m
        #|    (type $s8 (array i8))
        #|    (func (export "len") (param (ref $s8)) (result i32)
        #|      (array.len (local.get 0))))
        #|  (core instance $i (instantiate $m))
        #|  (func (export "len") (param "s" string) (result u32)
        #|    (canon lift (core func $i "len") gc string-encoding=utf16)))
      ),
    ),
    content="CanonCoreFuncTypeMismatch(\"canon lift core signature mismatch\")",
  )

  // 6. Component-wide `context.get` / `context.set` allows `i64` when uniform
  //    and rejects mixing `i32` and `i64` in the same component.
  expect_wat_valid(
    (
      #|(component
      #|  (core func (canon context.get i64 0))
      #|  (core func (canon context.set i64 0)))
    ),
  )

  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (core func (canon context.get i32 0))
        #|  (core func (canon context.set i64 0)))
      ),
    )
    is SectionParseError(8, _),
  )

  // 7. Shared linear memory is rejected for canonical ABI `memory` options.
  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (core module $m
        #|    (memory (export "mem") 1 1 shared)
        #|    (func (export "realloc") (param i32 i32 i32 i32) (result i32) (i32.const 0))
        #|    (func (export "f") (param i32 i32) (nop)))
        #|  (core instance $i (instantiate $m))
        #|  (func (export "f") (param "s" string)
        #|    (canon lift (core func $i "f") (memory $i "mem") (realloc (core func $i "realloc")))))
      ),
    )
    is SectionParseError(8, _),
  )

  // 8. Local resource threaded through a child component's `with` argument
  //    retains `is_local_resource` for `canon resource.rep`, whereas a fresh
  //    resource defined inside the child component does not.
  expect_wat_valid(
    (
      #|(component
      #|  (type $R (resource (rep i32)))
      #|  (component $C
      #|    (import "x" (type $x (sub resource)))
      #|    (export "y" (type $x)))
      #|  (instance $c (instantiate $C (with "x" (type $R))))
      #|  (alias export $c "y" (type $R2))
      #|  (core func (canon resource.rep $R2)))
    ),
  )

  assert_true(
    expect_wat_invalid(
      (
        #|(component
        #|  (component $C
        #|    (type $R (resource (rep i32)))
        #|    (export "r" (type $R)))
        #|  (instance $c (instantiate $C))
        #|  (alias export $c "r" (type $R))
        #|  (core func (canon resource.rep $R)))
      ),
    )
    is SectionParseError(8, _),
  )

  // 9. Gated nested package namespaces (`foo:bar:baz/qux`) are rejected under
  //    standard Component Model extern-name validation.
  assert_true(
    expect_wat_invalid("(component (import \"foo:bar:baz/qux\" (func)))")
    is InvalidKebabName(_),
  )
}

///|
test "a re-exported instance resolves outer type aliases at its definition" {
  for
    (nested_export, nested_import) in [
      (
        "(export \"nested\" (instance (type $inner-alias)))", "(alias export $instance \"nested\" (instance $nested))",
      ),
      (
        "(export \"nested\" (type (eq $inner-alias)))", "(alias export $instance \"nested\" (type $t)) (import \"nested\" (instance $nested (type $t)))",
      ),
    ] {
    let wat =
      #|(component
      #|  (type $dummy u8)
      #|  (type $scalar u32)
      #|  (type $inner (instance
      #|    (alias outer 1 1 (type $t))
      #|    (export "x" (type (eq $t)))))
      #|  (type $outer (instance
      #|    (export "r" (type $r (sub resource)))
      #|    (type $loan (borrow $r))
      #|    (alias outer 1 2 (type $inner-alias))
      $|    \{nested_export}))
      #|  (type $user (component
      #|    (alias outer 1 3 (type $o))
      #|    (import "outer" (instance $instance (type $o)))
      $|    \{nested_import}
      #|    (alias export $nested "x" (type $scalar-alias))
      #|    (type (future $scalar-alias)))))
    expect_wat_valid(wat)
    let char_stream = wat
      .replace(old="$scalar u32", new="$scalar char")
      .replace(old="future $scalar-alias", new="stream $scalar-alias")
    assert_true(
      expect_wat_invalid(char_stream)
      is SectionParseError(7, "`stream<char>` is not valid"),
    )
  }
}

///|
test "async payloads resolve composite outer aliases in the defining component" {
  for
    payload_use in [
      (
        #|(type $f (future $aliased))
        #|(type (func (result $f)))
      ),
      (
        #|(type (component
        #|  (alias outer 1 $aliased (type $t))
        #|  (type $s (stream $t))
        #|  (type (func (result $s)))))
      ),
    ] {
    let wat =
      #|(component
      #|  (type $dummy u8)
      #|  (type $scalar u32)
      #|  (type $maybe (option $scalar))
      #|  (component
      #|    (type $r (resource (rep i32)))
      #|    (type $loan (borrow $r))
      #|    (alias outer 1 $maybe (type $aliased))
      $|    \{payload_use}))
    expect_wat_valid(wat)
    let borrowed = wat.replace(
      old="(alias outer 1 $maybe (type $aliased))",
      new="(type $aliased (option $loan))",
    )
    assert_true(
      expect_wat_invalid(borrowed)
      is SectionParseError(
        7,
        "future or stream payload cannot contain a borrow",
      ),
    )
  }
}

///|
test "instance types aliased across concrete components keep their outer scope" {
  let wat =
    #|(component
    #|  (type $dummy u8)
    #|  (type $scalar u32)
    #|  (type $inner (instance
    #|    (alias outer 1 $scalar (type $t))
    #|    (export "x" (type (eq $t)))))
    #|  (component
    #|    (type $r (resource (rep i32)))
    #|    (type $loan (borrow $r))
    #|    (alias outer 1 $inner (type $aliased))
    #|    (type (instance
    #|      (alias outer 1 $aliased (type $nested))
    #|      (export "p" (instance $p (type $nested)))
    #|      (alias export $p "x" (type $x))
    #|      (type $payload (future $x))
    #|      (export "read" (func (result $payload)))))))
  expect_wat_valid(wat)
  let char_stream = wat
    .replace(old="$scalar u32", new="$scalar char")
    .replace(old="future $x", new="stream $x")
  assert_true(
    expect_wat_invalid(char_stream)
    is SectionParseError(7, "`stream<char>` is not valid"),
  )
}
