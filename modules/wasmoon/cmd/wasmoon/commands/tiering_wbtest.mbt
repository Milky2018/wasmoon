///|
fn with_tier(
  module_ : @types.Module,
  check : (
    (Int32, Array[@types.Value]) -> Array[@types.Value] raise @runtime.RuntimeError,
    Array[@core_jit.JITModuleContext],
  ) -> Unit raise,
) -> Unit raise {
  let store = @runtime.Store()
  defer store.close()
  let contexts = []
  let tier = new_tiering(store, contexts, 2, false)
  defer (for i in 0..<contexts.length() {
    contexts[contexts.length() - 1 - i].close()
  })
  defer tier.clear()
  let instance = @executor.instantiate_validated_module_with_imports(
    store,
    validate_module_for_execution(module_),
    Imports(store),
    tiering=Some(tier),
  )
  check(
    fn(index, args) raise @runtime.RuntimeError {
      @executor.call_func_by_index(
        store,
        instance,
        index,
        args,
        tiering=Some(tier),
      )
    },
    contexts,
  )
}

///|
test "tiered: promote one entry, reenter cold Wasm and share mutations" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #| (memory 1)
      #| (global $g (mut i32) (i32.const 0))
      #| (func $cold (result i32)
      #|   i32.const 0 i32.load global.get $g i32.add)
      #| (func $hot (param i32) (result i32)
      #|   local.get 0 if
      #|     loop
      #|       local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|     end
      #|     i32.const 0 return
      #|   end
      #|   i32.const 0 i32.const 12 i32.store
      #|   i32.const 30 global.set $g call $cold)
      #| (func (export "run") (result i32) i32.const 0 call $hot))
    ),
  )
  with_tier(module_, fn(call, contexts) raise {
    assert_eq(call(1, [I32(1200)]), [I32(0)])
    assert_eq(contexts.length(), 0)
    assert_eq(call(2, []), [I32(42)])
    assert_eq(call(2, []), [I32(42)])
    assert_eq(contexts.length(), 1)
    let image = contexts[0].jit_module
    assert_true(image.get_func(1) is Some(_))
    assert_true(image.get_func(0) is None)
    assert_true(image.get_func(2) is None)
    assert_eq(call(0, []), [I32(42)])
  })
}

///|
test "tiered: start heats a function, then indirect, reference and direct calls share it" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #| (type $t (func (param i32) (result i32)))
      #| (table 1 funcref) (elem (i32.const 0) $leaf)
      #| (func $leaf (type $t) (param i32) (result i32)
      #|   loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      #|   i32.const 14)
      #| (func $caller (param i32) (result i32)
      #|   loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      #|   i32.const 1 i32.const 0 call_indirect (type $t)
      #|   i32.const 1 ref.func $leaf call_ref $t i32.add
      #|   i32.const 1 call $leaf i32.add)
      #| (func $start i32.const 1200 call $leaf drop)
      #| (start $start))
    ),
  )
  with_tier(module_, fn(call, contexts) raise {
    assert_eq(contexts.length(), 0)
    for n in [1200, 2, 3] {
      assert_eq(call(1, [I32(n)]), [I32(42)])
      assert_eq(contexts.length(), if n == 1200 { 1 } else { 2 })
    }
  })
}

///|
test "tiered: a promoted throw unwinds to an interpreted handler" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #| (tag $tag (param i32))
      #| (func $throw (param i32)
      #|   loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      #|   i32.const 42 throw $tag)
      #| (func (param i32) (result i32)
      #|  (block $done (result i32)
      #|    (try_table (catch $tag $done) local.get 0 call $throw)
      #|    unreachable)))
    ),
  )
  with_tier(module_, fn(call, contexts) raise {
    for n in [1200, 1] {
      assert_eq(call(1, [I32(n)]), [I32(42)])
    }
    assert_eq(contexts.length(), 1)
  })
}

///|
test "tiered: entry budget promotes long straight-line functions and skips tiny ones" {
  for padding in [0, 61] {
    let ops : Array[@types.Instruction] = Array::make(padding, Nop)
    ops.append([LocalGet(0), I32Const(1), I32Add])
    let module_ = @types.Module::simple(
      [I32],
      [I32],
      ReadOnlyArray::from_array(ops),
      "inc",
    )
    with_tier(module_, fn(call, contexts) raise {
      for i in 0..<1024 {
        assert_eq(call(0, [I32(i)]), [I32(i + 1)])
      }
      assert_eq(contexts.length(), 0)
      assert_eq(call(0, [I32(41)]), [I32(42)])
      assert_eq(contexts.length(), if padding == 0 { 0 } else { 1 })
    })
  }
}

///|
test "tiered: tail calls preserve native arithmetic traps" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #| (func $divide (param i32 i32) (result i32)
      #|   loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      #|   i32.const 42 local.get 1 i32.div_s)
      #| (func (param i32 i32) (result i32)
      #|   local.get 0 local.get 1 return_call $divide))
    ),
  )
  with_tier(module_, fn(call, contexts) raise {
    assert_eq(call(1, [I32(1200), I32(1)]), [I32(42)])
    try call(1, [I32(1), I32(0)]) catch {
      DivisionByZero => ()
      err => fail(err.to_string())
    } noraise {
      _ => fail("expected division by zero")
    }
    assert_eq(contexts.length(), 1)
    assert_eq(call(1, [I32(1), I32(2)]), [I32(21)])
  })
}
