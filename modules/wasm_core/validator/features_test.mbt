///|
test "validation evidence retains the configured proposal policy" {
  let features = @validator.WasmFeatures(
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
      (@validator.WasmFeatures(gc=false), "(module (type (struct)))"),
      (
        WasmFeatures(gc=false),
        "(module (global i31ref (ref.i31 (i32.const 1))))",
      ),
      (WasmFeatures(reference_types=false), "(module (func (param externref)))"),
      (
        WasmFeatures(function_references=false),
        "(module (type $t (func)) (func (param (ref null $t))))",
      ),
      (WasmFeatures(simd=false), "(module (func (local v128)))"),
      (WasmFeatures(simd=false), "(module (func unreachable i32x4.add drop))"),
      (
        WasmFeatures(relaxed_simd=false),
        "(module (func unreachable i8x16.relaxed_swizzle drop))",
      ),
      (WasmFeatures(multi_memory=false), "(module (memory 0) (memory 0))"),
      (WasmFeatures(memory64=false), "(module (memory i64 1))"),
      (
        WasmFeatures(custom_page_sizes=false),
        "(module (memory 1 (pagesize 1)))",
      ),
      (WasmFeatures(shared_memory=false), "(module (memory 0 1 shared))"),
      (
        WasmFeatures(threads=false),
        "(module (memory 0 1 shared) (func unreachable i32.atomic.load drop))",
      ),
      (WasmFeatures(exceptions=false), "(module (tag (param i32)))"),
      (WasmFeatures(tail_call=false), "(module (func (block (return_call 0))))"),
      (
        WasmFeatures(multi_value=false),
        "(module (type (func (result i32 i32))))",
      ),
      (
        WasmFeatures(extended_const=false),
        "(module (global i32 (i32.add (i32.const 1) (i32.const 2))))",
      ),
      (
        WasmFeatures(mutable_globals=false),
        "(module (global (export \"g\") (mut i32) (i32.const 0)))",
      ),
      (
        WasmFeatures(sign_extension=false),
        "(module (func unreachable i32.extend8_s drop))",
      ),
      (
        WasmFeatures(saturating_float_to_int=false),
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
    features=WasmFeatures(relaxed_simd=false, reference_types=false),
  )
}
