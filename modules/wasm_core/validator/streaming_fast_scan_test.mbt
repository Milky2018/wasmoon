///|
test "streaming fast scan matches AST validation across flat stack, local_init undo, and unboxed leaves" {
  let wat =
    #|(module
    #|  (type $fn (func (param i32) (result i32)))
    #|  (type $box (struct (field (mut i32)) (field i64)))
    #|  (memory 1)
    #|  (elem declare func $id)
    #|  (func $id (type $fn) (param $x i32) (result i32)
    #|    local.get $x)
    #|  (func (export "exercise") (param $c i32) (result i32)
    #|    (local $f (ref $fn))
    #|    (local $b (ref null $box))
    #|    ;; Outer value below nested polymorphic frames must remain intact.
    #|    i32.const 10
    #|    (block (result i32)
    #|      i32.const 5
    #|      unreachable
    #|      br 0)
    #|    i32.add
    #|    ;; Block-scoped non-nullable local definite-initialization undo:
    #|    ;; setting $f inside `then` must not leak into `else`.
    #|    local.get $c
    #|    (if (result i32)
    #|      (then
    #|        ref.func $id
    #|        local.tee $f
    #|        drop
    #|        i32.const 7
    #|        local.get $f
    #|        call_ref $fn)
    #|      (else
    #|        ref.func $id
    #|        local.set $f
    #|        i32.const 9
    #|        local.get $f
    #|        call_ref $fn))
    #|    i32.add
    #|    ;; Exercise Const64, Mem, RefOp, and Fallback (br_table) leaves.
    #|    i32.const 0
    #|    i64.const 42
    #|    i64.store offset=8 align=4
    #|    i32.const 0
    #|    i64.load offset=8 align=4
    #|    i32.wrap_i64
    #|    f32.const 1.5
    #|    f64.promote_f32
    #|    f64.const 2.5
    #|    f64.add
    #|    i32.trunc_sat_f64_s
    #|    i32.add
    #|    i32.const 11
    #|    i64.const 99
    #|    struct.new $box
    #|    local.tee $b
    #|    ref.test (ref $box)
    #|    (block $b0 (result i32)
    #|      (block $b1 (result i32)
    #|        i32.const 3
    #|        local.get $c
    #|        br_table $b1 $b0)
    #|      i32.const 1
    #|      i32.add)
    #|    i32.add
    #|    i32.add
    #|    i32.add))
  let ast_mod = @wat.parse(wat)
  let bytes = @encoder.encode_bytes(ast_mod)
  let ast_validated = @validator.ValidatedModule::new_with_context(ast_mod)
  let skel = @parser.parse_module_skeleton(bytes)
  let stream_validated = @validator.ValidatedModule::from_skeleton(
    skel,
    with_context=true,
  )
  assert_eq(
    stream_validated.required_feature_bits(),
    ast_validated.required_feature_bits(),
  )
  assert_eq(
    stream_validated.compilation_summary(),
    ast_validated.compilation_summary(),
  )
}

///|
test "streaming local_init undo rewinds block-scoped non-nullable local initialization" {
  // 1. Setting a non-nullable local only in `then` must reject reading it in `else`.
  let leak_into_else =
    #|(module
    #|  (elem declare func $f)
    #|  (func $f (param i32) (result i32)
    #|    (local $r (ref func))
    #|    local.get 0
    #|    (if (result i32)
    #|      (then
    #|        ref.func $f
    #|        local.set $r
    #|        i32.const 1)
    #|      (else
    #|        local.get $r
    #|        ref.is_null))))
  let bytes1 = @encoder.encode_bytes(@wat.parse(leak_into_else))
  let skel1 = @parser.parse_module_skeleton(bytes1)
  try
    @validator.ValidatedModule::from_skeleton(skel1, with_context=true)
  catch {
    Validate(WithContext(ctx)) => {
      let formatted = ctx.format()
      inspect(formatted.contains("uninitialized local"), content="true")
      inspect(formatted.contains("func[0]"), content="true")
      inspect(formatted.contains("LocalGet(1)"), content="true")
    }
    Parse(err) => fail("unexpected parse error: \{err}")
    Validate(err) => fail("unexpected validate error: \{err}")
  } noraise {
    _ => fail("expected uninitialized local error in else branch")
  }

  // 2. Setting a non-nullable local inside both `then` and `else` still rewinds after `end` per Wasm spec.
  let leak_after_end =
    #|(module
    #|  (elem declare func $f)
    #|  (func $f (param i32) (result i32)
    #|    (local $r (ref func))
    #|    local.get 0
    #|    (if
    #|      (then ref.func $f local.set $r)
    #|      (else ref.func $f local.set $r))
    #|    local.get $r
    #|    ref.is_null
    #|    drop))
  let ast2 = @wat.parse(leak_after_end)
  let ast2_err = try {
    ignore(@validator.ValidatedModule::new_with_context(ast2))
    ""
  } catch {
    WithContext(ctx) => ctx.format()
    err => err.to_string()
  }
  let bytes2 = @encoder.encode_bytes(ast2)
  let skel2 = @parser.parse_module_skeleton(bytes2)
  try
    @validator.ValidatedModule::from_skeleton(skel2, with_context=true)
  catch {
    Validate(WithContext(ctx)) => {
      inspect(ctx.format().contains("LocalGet(1)"), content="true")
      assert_eq(ctx.format(), ast2_err)
    }
    Parse(err) => fail("unexpected parse error: \{err}")
    Validate(err) => fail("unexpected validate error: \{err}")
  } noraise {
    _ => fail("expected uninitialized local error after if-end")
  }
}

///|
test "streaming fast scan preserves contextual error messages and disabled feature diagnostics" {
  let bad_align_wat =
    #|(module
    #|  (memory 1)
    #|  (func (result i32)
    #|    i32.const 0
    #|    i32.load align=8))
  let ast_bad = @wat.parse(bad_align_wat)
  let bytes_bad = @encoder.encode_bytes(ast_bad)
  let ast_msg = try {
    ignore(@validator.ValidatedModule::new_with_context(ast_bad))
    ""
  } catch {
    WithContext(ctx) => ctx.format()
    other => other.to_string()
  }
  let skel_bad = @parser.parse_module_skeleton(bytes_bad)
  let stream_msg = try {
    ignore(
      @validator.ValidatedModule::from_skeleton(skel_bad, with_context=true),
    )
    ""
  } catch {
    Validate(WithContext(ctx)) => ctx.format()
    Parse(err) => err.to_string()
    Validate(err) => err.to_string()
  }
  inspect(!ast_msg.is_empty(), content="true")
  assert_eq(stream_msg, ast_msg)

  let sign_ext_wat =
    #|(module
    #|  (func (param i32) (result i32)
    #|    local.get 0
    #|    i32.extend8_s))
  let sign_mod = @wat.parse(sign_ext_wat)
  let sign_bytes = @encoder.encode_bytes(sign_mod)
  let policy = @validator.WasmFeatures::resolve(sign_extension=false)
  let ast_feat = try {
    ignore(
      @validator.ValidatedModule::new_with_context(sign_mod, features=policy),
    )
    ""
  } catch {
    err => err.to_string()
  }
  let sign_skel = @parser.parse_module_skeleton(sign_bytes)
  let stream_feat = try {
    ignore(
      @validator.ValidatedModule::from_skeleton(
        sign_skel,
        features=policy,
        with_context=true,
      ),
    )
    ""
  } catch {
    Validate(err) => err.to_string()
    Parse(err) => err.to_string()
  }
  inspect(stream_feat.contains("I32Extend8S"), content="true")
  assert_eq(stream_feat, ast_feat)
}

///|
test "from_skeleton reports Section-10 Parse errors ahead of declaration and earlier-body Validate errors" {
  // 1. Out-of-bounds function type index in Section 3 (type 99) + malformed opcode 0xFF in Section 10.
  let bad_decl_and_malformed_body = Bytes::from_array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + v1
     0x01, 0x04, 0x01, 0x60, 0x00, 0x00, // type 0: () -> ()
     0x03, 0x02, 0x01, 0x63, // func 0 -> invalid type index 99
     0x0a, 0x05, 0x01, 0x03, 0x00, 0xff, 0x0b, // code 0: invalid opcode 0xFF; end
  ])
  let skel_decl = @parser.parse_module_skeleton(bad_decl_and_malformed_body)
  let decl_outcome = try {
    ignore(@validator.ValidatedModule::from_skeleton(skel_decl))
    "ok"
  } catch {
    Parse(_) => "parse"
    Validate(_) => "validate"
  }
  inspect(decl_outcome, content="parse")

  // 2. Function 0 fails type validation early (`i32.add` on empty stack) while
  //    function 1 contains malformed bytecode (`0xFF`).
  let bad_func0_and_malformed_func1 = Bytes::from_array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + v1
     0x01, 0x04, 0x01, 0x60, 0x00, 0x00, // type 0: () -> ()
     0x03, 0x03, 0x02, 0x00, 0x00, // 2 functions -> type 0
     0x0a, 0x09, 0x02, // code section: 2 bodies
     0x03, 0x00, 0x6a, 0x0b, // body 0: i32.add (stack underflow); end
     0x03, 0x00, 0xff, 0x0b, // body 1: invalid opcode 0xFF; end
  ])
  let skel_bodies = @parser.parse_module_skeleton(bad_func0_and_malformed_func1)
  let body_outcome = try {
    ignore(@validator.ValidatedModule::from_skeleton(skel_bodies))
    "ok"
  } catch {
    Parse(_) => "parse"
    Validate(_) => "validate"
  }
  inspect(body_outcome, content="parse")
}
