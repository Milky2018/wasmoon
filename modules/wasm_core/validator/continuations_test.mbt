///|
fn continuation_roundtrip(source : String) -> Unit raise {
  let features = @validator.WasmFeatures(stack_switching=true)
  let module_ = @wat.parse(source)
  @validator.validate_module(module_, features~)
  @validator.validate_module_with_context(module_, features~)
  let bytes = Bytes::from_array(@encoder.encode(module_).map(Int32::to_byte))
  let decoded = @parser.parse_module(bytes)
  @validator.validate_module(decoded, features~)
  assert_eq(@encoder.encode(decoded), @encoder.encode(module_))
  let rendered = @wat.parse(@wat.render(module_))
  @validator.validate_module(rendered, features~)
  // Text rendering uses numeric identifiers; this comparison checks semantic
  // sections. Binary roundtrip above must preserve the function-name section.
  assert_eq(decoded.func_names.length(), module_.func_names.length())
  for index, name in module_.func_names {
    assert_eq(decoded.func_names.get(index), Some(name))
  }
  rendered.func_names.clear()
  module_.func_names.clear()
  assert_eq(@encoder.encode(rendered), @encoder.encode(module_))
}

///|
test "continuation frontend: creation binding and resumption roundtrip" {
  continuation_roundtrip(
    (
      #|(module
      #|  (type $f (func (param i32 i64) (result i64)))
      #|  (type $g (func (param i64) (result i64)))
      #|  (type $c (cont $f))
      #|  (type $d (cont $g))
      #|  (func $body (type $f) local.get 1)
      #|  (elem declare func $body)
      #|  (func (result i64)
      #|    (resume $d (i64.const 42)
      #|      (cont.bind $c $d (i32.const 7) (cont.new $c (ref.func $body))))))
    ),
  )
}

///|
test "continuation frontend: suspension handlers and control tag results" {
  continuation_roundtrip(
    (
      #|(module
      #|  (type $f (func (result i32)))
      #|  (type $c (cont $f))
      #|  (type $after (func (param i64) (result i32)))
      #|  (type $k (cont $after))
      #|  (tag $yield (param i32) (result i64))
      #|  (func (result i32 (ref $k))
      #|    (block $handler (result i32 (ref $k))
      #|      (resume $c (on $yield $handler) (ref.null $c))
      #|      drop unreachable))
      #|  (func (result i64) (suspend $yield (i32.const 8))))
    ),
  )
}

///|
test "continuation frontend: feature gate and hierarchy isolation" {
  let source =
    #|(module (type $f (func)) (type $c (cont $f)))
  let module_ = @wat.parse(source)
  try @validator.validate_module(module_) catch {
    DisabledFeature("stack-switching", Some("type[1]: cont")) => ()
    error => fail(error.to_string())
  } noraise {
    _ => fail("expected the feature gate to reject continuation types")
  }
  for
    source in [
      (
        #|(module
        #|  (type $f (func))
        #|  (type $c (cont $f))
        #|  (func (result (ref null $c)) ref.null none)
        #|)
      ),
      (
        #|(module
        #|  (type $f (func))
        #|  (type $c (cont $f))
        #|  (func (result anyref) ref.null $c)
        #|)
      ),
      (
        #|(module
        #|  (type $f (func))
        #|  (type $c (cont $f))
        #|  (func (result (ref $c)) ref.null $c)
        #|)
      ),
      (
        #|(module
        #|  (type $s (struct))
        #|  (type $c (cont $s))
        #|)
      ),
      (
        #|(module
        #|  (type $f (func))
        #|  (type $c (cont $f))
        #|  (func cont.new $f drop)
        #|)
      ),
    ] {
    let invalid = @wat.parse(source)
    try
      @validator.validate_module(
        invalid,
        features=WasmFeatures(stack_switching=true),
      )
    catch {
      _ => ()
    } noraise {
      _ => fail(source)
    }
  }
}
