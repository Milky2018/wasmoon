///|
test "fixed allocations fold size arithmetic but preserve retry, overflow traps and polls" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func $prepare (param i32) (result i32)
      #|   local.get 0 i32.const 1024 i32.gt_u if unreachable end
      #|   local.get 0 i32.const 19 i32.add i32.const -16 i32.and i32.const 4 i32.sub)
      #| (func $reserve (param i32) (result i32)
      #|   i32.const 8 i32.load i32.eqz if i32.const -1 return end
      #|   i32.const 0 local.get 0 call $prepare i32.store i32.const 32)
      #| (func $grow (param i32) i32.const 8 local.get 0 i32.store)
      #| (func $alloc (param i32) (result i32) (local $p i32)
      #|   local.get 0 call $reserve local.tee $p i32.const -1 i32.eq if
      #|     local.get 0 call $prepare call $grow local.get 0 call $reserve local.set $p end
      #|   local.get $p)
      #| (func $new (param i32) (result i32) (local $raw i32)
      #|   local.get 0 i32.const 8 i32.add call $alloc local.tee $raw
      #|   i32.const 32 i32.store local.get $raw i32.const 8 i32.add)
      #| (func (export "run") (param i32) (result i32) (local $p i32)
      #|   loop $l i32.const 16 call $new local.set $p
      #|   local.get 0 i32.const 1 i32.sub local.tee 0 br_if $l end
      #|   local.get $p i32.const 0 i32.load i32.add)
      #| (func (export "bad") (param i32)
      #|   loop $l i32.const 1024 call $new drop local.get 0 br_if $l end)
      #| (func (export "variable") (param i32)
      #|   loop $l local.get 0 call $new drop local.get 0 br_if $l end))
    ),
  )
  let (interp, instance) = @executor.instantiate_module(m)
  defer interp.close()
  let expected = @executor.call_func_by_index(interp, instance, 5, [I32(2)])
  assert_eq(expected, [I32(68)])
  for (formbt, polling) in [(false, false), (true, false), (true, true)] {
    let (a, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt~,
      enable_cancellation=polling,
    )
    let ir = db.unwrap().get(5).unwrap().ir
    assert_eq(ir.contains("ext.wasm.call [4]"), !formbt, msg=ir)
    assert_true(db.unwrap().get(7).unwrap().ir.contains("ext.wasm.call [4]"))
    if formbt {
      assert_true(ir.contains("iconst 28"), msg=ir)
      assert_true(ir.contains("ext.wasm.call [2]"))
      assert_eq(ir.split("safepoint_poll").count(), if polling { 7 } else { 1 })
    }
    let jit = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(a),
      @core_jit.build_func_signatures(m),
    )
    defer jit.close()
    assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
    let actual = jit.call_with_context(jit.get_func(5).unwrap(), [2L])
    assert_eq(expected, [I32(actual[0].to_int())])
    try jit.call_with_context(jit.get_func(6).unwrap(), [0L]) catch {
      JITTrap(Unreachable, _) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("lost size trap")
    }
    if formbt {
      let frames = jit.get_last_trap_report().unwrap().wasm_frames
      assert_eq(frames.map(f => f.func_idx), [0, 1, 3, 4, 6])
    }
  }
}

///|
test "GC closure calls retain poll, executable check, mutable slot and null trap" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (rec (type $t (func (param (ref $base) i32) (result i32)))
      #|      (type $base (sub (struct (field (mut (ref null $t)))))))
      #| (type $box (sub $base (struct (field (mut (ref null $t))) (field (mut i32)))))
      #| (func $add (type $t)
      #|    local.get 0 ref.cast (ref $box) struct.get $box 1 local.get 1 i32.add)
      #| (func $change (type $t)
      #|    local.get 0 ref.func $add struct.set $base 0 local.get 1 i32.const 1 i32.sub)
      #| (elem declare func $add $change)
      #| (func $twice (type $t)
      #|    local.get 0 local.get 0 local.get 1 local.get 0 struct.get $base 0 call_ref $t
      #|    local.get 0 struct.get $base 0 call_ref $t)
      #| (func (export "run") (param i32) (result i32)
      #|    ref.func $add i32.const 7 struct.new $box local.get 0 call $twice)
      #| (func (export "change") (param i32) (result i32)
      #|    ref.func $change i32.const 7 struct.new $box local.get 0 call $twice)
      #| (func (export "null") (result i32)
      #|    ref.null $t i32.const 7 struct.new $box i32.const 10 call $twice)
      #| (func (export "bad_cast") (param i32) (result i32)
      #|    ref.func $add struct.new $base local.get 0 call $twice))
    ),
  )
  for polling in [false, true] {
    let (_, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      enable_cancellation=polling,
    )
    let ir = db.unwrap().get(2).unwrap().ir
    let run = db.unwrap().get(3).unwrap().ir
    assert_true(run.contains("ext.wasm.call [2]"), msg=run)
    assert_true(run.contains("ext.wasm.struct_new"))
    assert_false(run.contains("ext.wasm.struct_get"), msg=run)
    assert_false(run.contains("ext.wasm.call_ref"))
    assert_eq(run.contains("executable_funcref_eq"), !polling)
    assert_false(run.contains("ref_cast"))
    assert_eq(db.unwrap().get(6).unwrap().ir.contains("ref_cast"), !polling)
    assert_true(db.unwrap().get(4).unwrap().ir.contains("ext.wasm.call [2]"))
    assert_true(ir.contains("executable_funcref_eq"), msg=ir)
    assert_true(ir.contains("ext.wasm.call_ref"))
    assert_eq(ir.split("safepoint_poll").count(), if polling { 4 } else { 1 })
  }
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let ctx = compile_native_module_context(m, instance, store, 2, _ => (), _ => {
    false
  }).unwrap()
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, instance, 3, [I32(10)]), [I32(24)])
  assert_eq(ctx.call_core_func(store, instance, 4, [I32(10)]), [I32(16)])
  try ctx.call_core_func(store, instance, 5, []) catch {
    Trap(NullReference, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost null trap")
  }
  try ctx.call_core_func(store, instance, 6, [I32(10)]) catch {
    Trap(CastFailure, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost closure cast trap")
  }
}

///|
test "nested closure traps retain the wrapper and its call site" {
  let source =
    #|(module
    #| (rec (type $t (func (param (ref $box) i32) (result i32)))
    #|      (type $box (struct (field (ref $t)) (field i32))))
    #| (func $divide (type $t)
    #|    local.get 0 struct.get $box 1 local.get 1 i32.div_u)
    #| (elem declare func $divide)
    #| (func $apply (type $t)
    #|    local.get 0 local.get 1 local.get 0 struct.get $box 0 call_ref $t)
    #| (func (export "run") (param i32) (result i32)
    #|    ref.func $divide i32.const 7 struct.new $box local.get 0 call $apply))
  let m = @core_wat.parse(source)
  let bytes = @encoder.encode_bytes(m)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let artifact = @artifact.decode(@artifact.encode(compile_module(bytes)))
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    @core_jit.build_func_signatures(m),
  )
  let (ctx, _) = @core_jit.bind_owned_jit_module_context(
    m,
    jit,
    instance,
    store,
    classify_suspension=_ => false,
  )
  defer ctx.close()
  try ctx.call_core_func(store, instance, 2, [I32(0)]) catch {
    Trap(IntegerDivisionByZero, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost closure division trap")
  }
  let frames = ctx.jit_module.get_last_trap_report().unwrap().wasm_frames
  assert_eq(frames.map(f => f.func_idx), [0, 1, 2])
  assert_eq(frames.map(f => bytes[f.wasm_offset.unwrap().to_int()]), [
    b'\x6e', b'\x14', b'\x10',
  ])
}
