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

///|
test "streamed validation records effects without decoding bodies again" {
  let wat =
    #|(module
    #|  (import "env" "f" (func $import))
    #|  (memory 1)
    #|  (global (mut i32) (i32.const 0))
    #|  (func $read i32.const 0 i32.load drop)
    #|  (func $write i32.const 1 global.set 0)
    #|  (func block call $read end call $write)
    #|  (func call $import)
    #|  (func try_table block call $read end end call $write))
  let input = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(@encoder.encode_bytes(@wat.parse(wat))),
  )
  let effects = input.function_effects().unwrap()
  assert_true(input.has_lazy_bodies())
  assert_eq(effects.admitted[:].to_owned(), [true, true, true, false, false])
  assert_true(effects.reads_memory0[0])
  assert_false(effects.read_only[1])
  assert_eq(effects.direct_local_callees[2][:].to_owned(), [0, 1])
  assert_eq(effects.direct_local_callees[4][:].to_owned(), [1])
  assert_false(effects.can_track_last_users)
}

///|
test "fast and decoded leaves produce the same function effects" {
  let wat =
    #|(module
    #|  (type $fn (func))
    #|  (type $box (struct (field (mut i32))))
    #|  (type $vec (array (mut i32)))
    #|  (memory 1)
    #|  (func $leaf (type $fn) i64.const 5 i32.wrap_i64 drop)
    #|  (func call $leaf)
    #|  (func return_call $leaf)
    #|  (func (param (ref $fn)) local.get 0 call_ref $fn)
    #|  (func i32.const 0 i64.load32_u drop)
    #|  (func i32.const 0 i32.const 1 i32.store)
    #|  (func (param (ref $box)) local.get 0 struct.get $box 0 drop)
    #|  (func (param (ref $box)) local.get 0 i32.const 1 struct.set $box 0)
    #|  (func (param (ref $vec)) local.get 0 i32.const 0 i32.const 1 array.set $vec)
    #|  (func i32.const 1 struct.new $box drop)
    #|  (func ref.null any ref.is_null drop)
    #|  (func ref.null any ref.test (ref $box) drop)
    #|  (func f64.const 1.5 i32.trunc_sat_f64_s drop))
  let bytes = @encoder.encode_bytes(@wat.parse(wat))
  let streamed = @validator.ValidatedModule::from_skeleton(
      @parser.parse_module_skeleton(bytes),
    )
    .function_effects()
    .unwrap()
  let codes = @parser.parse_module(bytes).codes
  let collector = @function_effects.FunctionEffectCollector::new(
    num_imports=0,
    local_count=codes.length(),
  ).unwrap()
  for index, code in codes {
    collector.begin_body()
    for instr in code.body {
      assert_true(collector.visit_instruction(index, instr))
    }
    collector.finish_body(index)
  }
  let decoded = collector.finish()
  assert_eq(streamed.admitted, decoded.admitted)
  assert_eq(streamed.read_only, decoded.read_only)
  assert_eq(streamed.reads_memory0, decoded.reads_memory0)
  assert_eq(streamed.direct_local_callees, decoded.direct_local_callees)
  assert_eq(streamed.can_track_last_users, decoded.can_track_last_users)
}

///|
test "ValidatedModule::from_skeleton streams Section-10 validation without eager AST allocation" {
  let valid_wat =
    #|(module
    #|  (table 2 funcref)
    #|  (table 2 funcref)
    #|  (func $uncalled (param i32) (result i32)
    #|    local.get 0
    #|    if (result i32)
    #|      i32.const 0
    #|      ref.null func
    #|      table.set 1
    #|      i32.const 10
    #|    else
    #|      i32.const 20
    #|    end)
    #|  (func (export "entry") (result i32)
    #|    i32.const 42))
  let bytes = @encoder.encode_bytes(@wat.parse(valid_wat))
  let eager = @validator.ValidatedModule::new_with_context(
    @parser.parse_module(bytes),
  )
  let skeleton = @parser.parse_module_skeleton(bytes)
  let streamed = @validator.ValidatedModule::from_skeleton(
    skeleton,
    with_context=true,
  )
  let baseline = @validator.ValidatedModule::from_skeleton(
    skeleton,
    collect_function_effects=false,
  )
  assert_true(baseline.function_effects() is None)
  assert_eq(baseline.compilation_summary(), streamed.compilation_summary())
  assert_eq(baseline.mutated_tables(), streamed.mutated_tables())
  assert_true(streamed.has_lazy_bodies())
  assert_eq(streamed.header_snapshot().codes.length(), 0)
  assert_eq(streamed.header_snapshot().funcs.length(), 2)
  assert_eq(streamed.required_feature_bits(), eager.required_feature_bits())
  assert_eq(streamed.compilation_summary(), eager.compilation_summary())
  // Measuring compilation_summary() must not force `"name"` custom section
  // String-map materialization on the lazy declaration header.
  assert_true(streamed.header_snapshot().func_names.is_empty())
  debug_inspect(
    streamed.mutated_tables(),
    content="Some(<ReadOnlyArray: [false, true]>)",
  )
  let (code1, sources1, _, _) = streamed.function_with_sources_checked(1)
  assert_eq(code1.body.length(), 1)
  assert_eq(sources1.length(), 1)

  // Multi-byte UTF-8 and supplementary-plane function names must measure exact
  // UTF-16 String.length() units without materializing Strings eagerly.
  let utf8_mod = @wat.parse("(module (func (result i32) i32.const 1))")
  utf8_mod.func_names.set(0, "叶😀")
  let utf8_bytes = @encoder.encode_bytes(utf8_mod)
  let utf8_eager = @validator.ValidatedModule::new(
    @parser.parse_module(utf8_bytes),
  )
  let utf8_streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(utf8_bytes),
  )
  assert_eq(
    utf8_streamed.compilation_summary(),
    utf8_eager.compilation_summary(),
  )
  assert_true(utf8_streamed.header_snapshot().func_names.is_empty())
  assert_eq(utf8_streamed.try_snapshot().func_names.get(0), Some("叶😀"))

  // A malformed `"name"` custom section with `0x7fffffff` varuint subsection
  // or string lengths must be ignored without signed Int32 overflow or phantom
  // work charges.
  let base_bytes = @encoder.encode_bytes(
    @wat.parse("(module (func (result i32) i32.const 1))"),
  )
  // Custom section (id=0, size=11): name="name" (len=4), subsection id=1,
  // subsection size=0x7fffffff (\xff\xff\xff\xff\x07).
  let overflow_subsec = base_bytes + b"\x00\x0b\x04name\x01\xff\xff\xff\xff\x07"
  let eager_malformed = @validator.ValidatedModule::new(
    @parser.parse_module(overflow_subsec),
  )
  let streamed_malformed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(overflow_subsec),
  )
  assert_eq(
    streamed_malformed.compilation_summary(),
    eager_malformed.compilation_summary(),
  )
  assert_eq(streamed_malformed.function_name(0), None)
  // Custom section (id=0, size=14): name="name" (len=4), subsection id=1,
  // subsection size=7, count=1, func_idx=0, str_len=0x7fffffff.
  let overflow_strlen = base_bytes +
    b"\x00\x0e\x04name\x01\x07\x01\x00\xff\xff\xff\xff\x07"
  let streamed_strlen = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(overflow_strlen),
  )
  assert_eq(
    streamed_strlen.compilation_summary(),
    eager_malformed.compilation_summary(),
  )
  assert_eq(streamed_strlen.function_name(0), None)

  // Oversized `"name"` custom sections must be charged against `ParseLimits`
  // upfront during `ValidatedModule::from_skeleton` (raising `Parse(...)`).
  let big_name_mod = @wat.parse("(module (func (result i32) i32.const 1))")
  big_name_mod.func_names.set(0, "x".repeat(256))
  let big_name_bytes = @encoder.encode_bytes(big_name_mod)
  let tight_limits : @parser.ParseLimits = {
    max_input_bytes: 65536L,
    max_work: 64L,
    max_depth: 64,
  }
  let limit_skeleton = @parser.parse_module_skeleton(
    big_name_bytes,
    limits=tight_limits,
  )
  let name_limit_rejected = try {
    @validator.ValidatedModule::from_skeleton(limit_skeleton) |> ignore
    false
  } catch {
    Parse(err) => err.is_resource_exhaustion()
    Validate(_) => false
  }
  assert_true(name_limit_rejected)

  // Invalid uncalled function body (missing else on typed if, plus a nested
  // leaf type error) must fail upfront with enclosing offset and leaf text!
  let invalid_wat =
    #|(module
    #|  (func $bad_uncalled (param i32) (result i32)
    #|    local.get 0
    #|    if (result i32)
    #|      f32.const 1.0
    #|      i32.eqz
    #|    else
    #|      i32.const 0
    #|    end)
    #|  (func (export "ok") (result i32) i32.const 7))
  let bad_bytes = @encoder.encode_bytes(@wat.parse(invalid_wat))
  let bad_skel = @parser.parse_module_skeleton(bad_bytes)
  for collect_function_effects in [true, false] {
    let rejected = try {
      @validator.ValidatedModule::from_skeleton(
        bad_skel,
        with_context=true,
        collect_function_effects~,
      )
      |> ignore
      false
    } catch {
      Validate(WithContext(ctx)) =>
        ctx.func_idx == Some(0) &&
        ctx.instr_offset == Some(1) &&
        ctx.instruction == Some("I32Eqz")
      _ => false
    }
    assert_true(rejected)
  }
}
