///|
test "validation evidence retains the configured proposal policy" {
  let features = @validator.WasmFeatures::resolve(
    bulk_memory=false,
    stack_switching=true,
  )
  let m = @wat.parse("(module (memory 1))")
  let accepted = @validator.ValidatedModule::new_with_context(m, features~)
  assert_true(accepted.features() == features)
  let passive = @wat.parse("(module (memory 1) (data \"x\"))")
  try @validator.ValidatedModule::new(passive, features~) catch {
    _ => ()
  } noraise {
    _ => fail("accepted a passive segment with bulk memory disabled")
  }
}

///|
test "feature checks cover unused declarations, initializers and nested instructions" {
  for
    (features, source) in [
      (@validator.WasmFeatures::resolve(gc=false), "(module (type (struct)))"),
      (
        @validator.WasmFeatures::resolve(gc=false),
        "(module (global i31ref (ref.i31 (i32.const 1))))",
      ),
      (
        @validator.WasmFeatures::resolve(reference_types=false),
        "(module (func (param externref)))",
      ),
      (
        @validator.WasmFeatures::resolve(function_references=false),
        "(module (type $t (func)) (func (param (ref null $t))))",
      ),
      (
        @validator.WasmFeatures::resolve(simd=false),
        "(module (func (local v128)))",
      ),
      (
        @validator.WasmFeatures::resolve(simd=false),
        "(module (func unreachable i32x4.add drop))",
      ),
      (
        @validator.WasmFeatures::resolve(relaxed_simd=false),
        "(module (func unreachable i8x16.relaxed_swizzle drop))",
      ),
      (
        @validator.WasmFeatures::resolve(multi_memory=false),
        "(module (memory 0) (memory 0))",
      ),
      (
        @validator.WasmFeatures::resolve(memory64=false),
        "(module (memory i64 1))",
      ),
      (
        @validator.WasmFeatures::resolve(custom_page_sizes=false),
        "(module (memory 1 (pagesize 1)))",
      ),
      (
        @validator.WasmFeatures::resolve(shared_memory=false),
        "(module (memory 0 1 shared))",
      ),
      (
        @validator.WasmFeatures::resolve(threads=false),
        "(module (memory 0 1 shared) (func unreachable i32.atomic.load drop))",
      ),
      (
        @validator.WasmFeatures::resolve(exceptions=false),
        "(module (tag (param i32)))",
      ),
      (
        @validator.WasmFeatures::resolve(tail_call=false),
        "(module (func (block (return_call 0))))",
      ),
      (
        @validator.WasmFeatures::resolve(multi_value=false),
        "(module (type (func (result i32 i32))))",
      ),
      (
        @validator.WasmFeatures::resolve(extended_const=false),
        "(module (global i32 (i32.add (i32.const 1) (i32.const 2))))",
      ),
      (
        @validator.WasmFeatures::resolve(mutable_globals=false),
        "(module (global (export \"g\") (mut i32) (i32.const 0)))",
      ),
      (
        @validator.WasmFeatures::resolve(sign_extension=false),
        "(module (func unreachable i32.extend8_s drop))",
      ),
      (
        @validator.WasmFeatures::resolve(saturating_float_to_int=false),
        "(module (func unreachable i32.trunc_sat_f32_s drop))",
      ),
    ] {
    let text = @wat.parse(source)
    let binary = @parser.parse_module(@encoder.encode_bytes(text))
    for m in [text, binary] {
      @validator.validate_module(m)
      try @validator.validate_module_with_context(m, features~) catch {
        _ => ()
      } noraise {
        _ => fail("expected rejection: " + source)
      }
    }
  }
}

///|
test "relaxed SIMD and reference gates preserve baseline instructions" {
  @validator.validate_module(
    @wat.parse(
      "(module (table 1 funcref) (func $f unreachable f64x2.pmax drop) (elem (i32.const 0) func $f))",
    ),
    features=@validator.WasmFeatures::resolve(
      relaxed_simd=false,
      reference_types=false,
    ),
  )
}

///|
test "explicit feature requests propagate or report the full conflict path" {
  let defaults = @validator.WasmFeatures::resolve()
  assert_true(defaults == WasmFeatures())
  let restricted = @validator.WasmFeatures::resolve(
    reference_types=false,
    simd=false,
  )
  assert_false(
    restricted.gc || restricted.function_references || restricted.relaxed_simd,
  )
  let relaxed = @validator.WasmFeatures::resolve(
    all_proposals=false,
    relaxed_simd=true,
  )
  assert_true(relaxed.simd && relaxed.relaxed_simd)
  assert_false(relaxed.gc || relaxed.reference_types)
  try @validator.WasmFeatures::resolve(gc=true, reference_types=false) catch {
    FeatureConflict(path) =>
      assert_eq(path, ["gc", "function-references", "reference-types"])
  } noraise {
    _ => fail("accepted a transitive conflict")
  }
  try @validator.WasmFeatures::resolve(simd=false, relaxed_simd=true) catch {
    FeatureConflict(path) => assert_eq(path, ["relaxed-simd", "simd"])
  } noraise {
    _ => fail("accepted a direct conflict")
  }
}

///|
test "disabled features identify the declaration or instruction" {
  let features = @validator.WasmFeatures::resolve(all_proposals=false)
  for
    (wat, name, location) in [
      ("(module (type (struct)))", "gc", "type[0]: struct"),
      ("(module (memory i64 1))", "memory64", "memory[0]"),
      (
        "(module (func i32.const 0 i32.extend8_s drop))", "sign-extension", "func[0] instruction[1]: I32Extend8S",
      ),
    ] {
    let m = @wat.parse(wat)
    try @validator.validate_module_with_context(m, features~) catch {
      DisabledFeature(actual, where_) => {
        assert_eq(actual, name)
        assert_eq(where_, Some(location))
      }
      error => fail(error.to_string())
    } noraise {
      _ => fail("expected a disabled feature")
    }
  }
}

///|
test "GC restrictions reject singleton recursion but allow earlier function types" {
  let features = @validator.WasmFeatures::resolve(gc=false)
  for
    source in [
      "(module (rec (type $t (func (param (ref null $t))))))", "(module (type $t (func (result (ref $t)))))",
    ] {
    let text = @wat.parse(source)
    for m in [text, @parser.parse_module(@encoder.encode_bytes(text))] {
      @validator.validate_module(m)
      try @validator.validate_module(m, features~) catch {
        DisabledFeature("gc", Some("type[0]: recursive group")) => ()
        error => fail(error.to_string())
      } noraise {
        _ => fail("accepted a recursive function signature without gc")
      }
    }
  }
  @validator.validate_module(
    @wat.parse("(module (type $f (func)) (type (func (param (ref null $f)))))"),
    features~,
  )
}

///|
test "continuation signatures do not imply typed function references" {
  let features = @validator.WasmFeatures::resolve(
    all_proposals=false,
    stack_switching=true,
  )
  let text = @wat.parse("(module (type $f (func)) (type $c (cont $f)))")
  for m in [text, @parser.parse_module(@encoder.encode_bytes(text))] {
    @validator.validate_module(m, features~)
  }
  let wrong = @wat.parse(
    "(module (type $f (func)) (type $c (cont $f)) (type (cont $c)))",
  )
  try @validator.validate_module(wrong, features~) catch {
    TypeMismatch(_) => ()
    error => fail(error.to_string())
  } noraise {
    _ => fail("accepted a continuation targeting another continuation")
  }
}
