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

///|
test "formbt devirtualizes polled Wasm-GC closures with non-null checks and trait adapters" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (type $pt (struct (field (mut i32)) (field i32)))
      #| (rec (type $m_fn (func (param anyref) (result i32)))
      #|      (type $metric (sub (struct (field (ref $m_fn))))))
      #| (type $pt_metric (sub $metric (struct (field (ref $m_fn)) (field (ref $pt)))))
      #| (rec (type $c_fn (func (param (ref $c_base) i32) (result i32)))
      #|      (type $c_base (sub (struct (field (mut (ref null $c_fn)))))))
      #| (type $closure (sub $c_base (struct (field (mut (ref null $c_fn))) (field (mut (ref null $metric))) (field (mut (ref null $pt))))))
      #| (func $score_impl (param (ref $pt)) (result i32)
      #|   local.get 0 struct.get $pt 0 local.get 0 struct.get $pt 1 i32.add)
      #| (func $score_thunk (type $m_fn)
      #|   local.get 0 ref.cast (ref $pt_metric) struct.get $pt_metric 1 call $score_impl)
      #| (func $closure_body (type $c_fn) (local (ref $pt) (ref $metric) (ref $closure))
      #|   local.get 0 ref.cast (ref $closure) local.tee 4
      #|   struct.get $closure 2 ref.as_non_null local.set 2
      #|   local.get 4 struct.get $closure 1 ref.as_non_null local.set 3
      #|   local.get 1 local.get 2 struct.get $pt 0 i32.add
      #|   local.get 3 local.get 3 struct.get $metric 0 call_ref $m_fn i32.add)
      #| (func $rebind (type $c_fn)
      #|   local.get 0 ref.func $closure_body struct.set $c_base 0
      #|   local.get 1 i32.const 10 i32.add)
      #| (func $twice (type $c_fn)
      #|   local.get 0 local.get 0 local.get 1 local.get 0 struct.get $c_base 0 call_ref $c_fn
      #|   local.get 0 struct.get $c_base 0 call_ref $c_fn)
      #| (elem declare func $score_thunk $closure_body $rebind)
      #| (func (export "run") (param i32) (result i32) (local (ref $pt) (ref $metric))
      #|   i32.const 3 i32.const 4 struct.new $pt local.set 1
      #|   ref.func $score_thunk local.get 1 struct.new $pt_metric local.set 2
      #|   ref.func $closure_body local.get 2 local.get 1 struct.new $closure
      #|   local.get 0 call $twice)
      #| (func (export "rebound") (param i32) (result i32) (local (ref $pt) (ref $metric))
      #|   i32.const 3 i32.const 4 struct.new $pt local.set 1
      #|   ref.func $score_thunk local.get 1 struct.new $pt_metric local.set 2
      #|   ref.func $rebind local.get 2 local.get 1 struct.new $closure
      #|   local.get 0 call $twice))
    ),
  )
  let (_, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    opt_level=2,
    formbt=true,
    enable_cancellation=true,
  )
  let run_ir = db.unwrap().get(5).unwrap().ir
  assert_true(run_ir.contains("executable_funcref_eq [2]"), msg=run_ir)
  assert_true(run_ir.contains("executable_funcref_eq [1]"), msg=run_ir)
  assert_false(run_ir.contains("ext.wasm.call [0]"), msg=run_ir)
  assert_false(run_ir.contains("ext.wasm.call [2]"), msg=run_ir)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    enable_cancellation=true,
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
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
  assert_eq(ctx.call_core_func(store, instance, 5, [I32(5)]), [I32(25)])
  assert_eq(ctx.call_core_func(store, instance, 6, [I32(5)]), [I32(25)])
}

///|
test "formbt eliminates dead Wasm-GC allocations in specialized closure and box loops" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (type $mut_box (struct (field (mut i32))))
      #| (type $pt (struct (field (mut i32)) (field i32)))
      #| (rec (type $m_fn (func (param anyref) (result i32)))
      #|      (type $metric (sub (struct (field (ref $m_fn))))))
      #| (type $pt_metric (sub $metric (struct (field (ref $m_fn)) (field (ref $pt)))))
      #| (rec (type $c_fn (func (param (ref $c_base) i32) (result i32)))
      #|      (type $c_base (sub (struct (field (mut (ref null $c_fn)))))))
      #| (type $closure (sub $c_base (struct (field (mut (ref null $c_fn))) (field (mut (ref null $metric))) (field (mut (ref null $pt))))))
      #| (func $score_impl (param (ref $pt)) (result i32)
      #|   local.get 0 struct.get $pt 0 local.get 0 struct.get $pt 1 i32.add)
      #| (func $score_thunk (type $m_fn)
      #|   local.get 0 ref.cast (ref $pt_metric) struct.get $pt_metric 1 call $score_impl)
      #| (func $closure_body (type $c_fn) (local (ref $pt) (ref $metric) (ref $closure))
      #|   local.get 0 ref.cast (ref $closure) local.tee 4
      #|   struct.get $closure 2 ref.as_non_null local.set 2
      #|   local.get 4 struct.get $closure 1 ref.as_non_null local.set 3
      #|   local.get 1 local.get 2 struct.get $pt 0 i32.add
      #|   local.get 3 local.get 3 struct.get $metric 0 call_ref $m_fn i32.add)
      #| (func $twice (type $c_fn)
      #|   local.get 0 local.get 0 local.get 1 local.get 0 struct.get $c_base 0 call_ref $c_fn
      #|   local.get 0 struct.get $c_base 0 call_ref $c_fn)
      #| (elem declare func $score_thunk $closure_body)
      #| (func (export "box_loop") (param i32) (result i32) (local $i i32) (local $acc i32) (local $b (ref null $mut_box))
      #|   loop $l
      #|     local.get $i local.get 0 i32.lt_s
      #|     if
      #|       local.get $i struct.new $mut_box local.set $b
      #|       local.get $b ref.as_non_null
      #|       local.get $b ref.as_non_null struct.get $mut_box 0 i32.const 3 i32.add
      #|       struct.set $mut_box 0
      #|       local.get $acc local.get $b ref.as_non_null struct.get $mut_box 0 i32.add local.set $acc
      #|       local.get $i i32.const 1 i32.add local.set $i
      #|       br $l
      #|     end
      #|   end
      #|   local.get $acc)
      #| (func (export "closure_loop") (param i32) (result i32)
      #|   (local $i i32) (local $sum i32) (local $pt (ref $pt)) (local $m (ref $metric))
      #|   i32.const 1 i32.const 2 struct.new $pt local.set $pt
      #|   ref.func $score_thunk local.get $pt struct.new $pt_metric local.set $m
      #|   loop $l
      #|     local.get $i local.get 0 i32.lt_s
      #|     if
      #|       local.get $pt local.get $i i32.const 1 i32.add struct.set $pt 0
      #|       ref.func $closure_body local.get $m local.get $pt struct.new $closure
      #|       local.get $i call $twice
      #|       local.get $sum i32.add local.set $sum
      #|       local.get $i i32.const 1 i32.add local.set $i
      #|       br $l
      #|     end
      #|   end
      #|   local.get $sum))
    ),
  )
  for formbt in [false, true] {
    let (_, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt~,
      enable_cancellation=false,
    )
    let box_ir = db.unwrap().get(4).unwrap().ir
    assert_eq(box_ir.contains("ext.wasm.struct_new"), !formbt, msg=box_ir)
    let loop_ir = db.unwrap().get(5).unwrap().ir
    if formbt {
      // Only iteration 0's slow loop retains the closure box; the specialized
      // fast loop drops `struct_new [7]` and all `struct_get [1, 0]` reloads.
      assert_eq(
        loop_ir.split("ext.wasm.struct_new [7]").count(),
        2,
        msg=loop_ir,
      )
      assert_eq(
        loop_ir.split("ext.wasm.struct_get [1, 0]").count(),
        5,
        msg=loop_ir,
      )
    }
  }
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    enable_cancellation=false,
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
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
  assert_eq(ctx.call_core_func(store, instance, 4, [I32(4)]), [I32(18)])
  assert_eq(ctx.call_core_func(store, instance, 5, [I32(4)]), [I32(62)])
}

///|
test "closure specialization guards multi-use mutable captures, aliased slot rebinds, and packed-leaf gating" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (rec
      #|  (type $fn1 (func (param (ref $mut_closure)) (result i32)))
      #|  (type $mut_closure (struct (field (ref $fn1)) (field (mut i32)))))
      #| (rec
      #|  (type $fn2 (func (param (ref $rebind_closure) (ref $rebind_closure)) (result i32)))
      #|  (type $rebind_closure (struct (field (mut (ref $fn2))) (field i32))))
      #| (type $packed_box (struct (field i16)))
      #| (type $packed_fn (func (param (ref $packed_box)) (result i32)))
      #| (elem declare func $read_mut $rebind_first $rebind_second $read_packed)
      #| (func $noop (result i32) i32.const 0)
      #| (func $read_mut (type $fn1) (param $self (ref $mut_closure)) (result i32)
      #|   local.get $self struct.get $mut_closure 1)
      #| (func $invoke_once (param $c (ref $mut_closure)) (result i32)
      #|   local.get $c local.get $c struct.get $mut_closure 0 call_ref $fn1)
      #| (func $rebind_second (type $fn2) (param $self (ref $rebind_closure)) (param $other (ref $rebind_closure)) (result i32)
      #|   local.get $self struct.get $rebind_closure 1 i32.const 200 i32.add)
      #| (func $rebind_first (type $fn2) (param $self (ref $rebind_closure)) (param $other (ref $rebind_closure)) (result i32)
      #|   local.get $other ref.func $rebind_second struct.set $rebind_closure 0
      #|   call $noop
      #|   local.get $self struct.get $rebind_closure 1 i32.add)
      #| (func $invoke_pair (param $c (ref $rebind_closure)) (param $other (ref $rebind_closure)) (result i32)
      #|   local.get $c local.get $other local.get $c struct.get $rebind_closure 0 call_ref $fn2
      #|   local.get $c local.get $other local.get $c struct.get $rebind_closure 0 call_ref $fn2
      #|   i32.add)
      #| (func $self_alias_wrap (param $c (ref $rebind_closure)) (result i32)
      #|   local.get $c local.get $c local.get $c struct.get $rebind_closure 0 call_ref $fn2
      #|   local.get $c local.get $c local.get $c struct.get $rebind_closure 0 call_ref $fn2
      #|   i32.add)
      #| (func $read_packed (type $packed_fn) (param $p (ref $packed_box)) (result i32)
      #|   local.get $p struct.get_s $packed_box 0)
      #| (func (export "dead_default") (result i32)
      #|   struct.new_default $packed_box drop i32.const 7)
      #| (func (export "packed_caller") (param $p (ref $packed_box)) (result i32)
      #|   local.get $p ref.func $read_packed call_ref $packed_fn)
      #| (func (export "multi_use_mut") (result i32)
      #|   (local $b (ref $mut_closure))
      #|   (local $first i32)
      #|   ref.func $read_mut i32.const 10 struct.new $mut_closure local.tee $b
      #|   call $invoke_once local.set $first
      #|   local.get $b i32.const 99 struct.set $mut_closure 1
      #|   local.get $first local.get $b struct.get $mut_closure 1 i32.add)
      #| (func (export "aliased_rebind") (result i32)
      #|   (local $b (ref $rebind_closure))
      #|   ref.func $rebind_first i32.const 10 struct.new $rebind_closure local.tee $b
      #|   local.get $b call $invoke_pair)
      #| (func (export "wrapper_self_escape") (result i32)
      #|   ref.func $rebind_first i32.const 10 struct.new $rebind_closure
      #|   call $self_alias_wrap)
      #| (func (export "cast_box_loop") (param $n i32) (result i32)
      #|   (local $i i32) (local $acc i32) (local $b anyref)
      #|   loop $l
      #|     local.get $i local.get $n i32.lt_s
      #|     if
      #|       ref.func $read_mut local.get $i struct.new $mut_closure local.set $b
      #|       local.get $b ref.cast (ref $mut_closure)
      #|       local.get $b ref.cast (ref $mut_closure) struct.get $mut_closure 1 i32.const 3 i32.add
      #|       struct.set $mut_closure 1
      #|       local.get $acc local.get $b ref.cast (ref $mut_closure) struct.get $mut_closure 1 i32.add local.set $acc
      #|       local.get $i i32.const 1 i32.add local.set $i
      #|       br $l
      #|     end
      #|   end
      #|   local.get $acc))
    ),
  )
  for formbt in [false, true] {
    let (_, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt~,
      enable_cancellation=false,
    )
    let dead_ir = db.unwrap().get(8).unwrap().ir
    assert_eq(
      dead_ir.contains("ext.wasm.struct_new_default"),
      !formbt,
      msg=dead_ir,
    )
    let packed_ir = db.unwrap().get(9).unwrap().ir
    assert_eq(
      packed_ir.contains("ext.wasm.struct_get_s"),
      formbt,
      msg=packed_ir,
    )
    let cast_box_ir = db.unwrap().get(13).unwrap().ir
    assert_eq(
      cast_box_ir.contains("ext.wasm.struct_new"),
      !formbt,
      msg=cast_box_ir,
    )
  }
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    enable_cancellation=false,
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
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
  debug_inspect(ctx.call_core_func(store, instance, 8, []), content="[I32(7)]")
  debug_inspect(
    ctx.call_core_func(store, instance, 10, []),
    content="[I32(109)]",
  )
  debug_inspect(
    ctx.call_core_func(store, instance, 11, []),
    content="[I32(220)]",
  )
  debug_inspect(
    ctx.call_core_func(store, instance, 12, []),
    content="[I32(220)]",
  )
  debug_inspect(
    ctx.call_core_func(store, instance, 13, [I32(4)]),
    content="[I32(18)]",
  )
}
