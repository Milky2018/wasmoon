///|
test "masked loads and adjacent stores retain the full Wasm access checks" {
  for memory in ["1", "1 1 shared"] {
    let m = @core_wat.parse(
      (
        $|(module (memory \{memory})
        $| (func (export "tag") (result i32)
        $|   i32.const 8 i32.load i32.const 255 i32.and)
        $| (func (export "edge") (param i32) (result i32)
        $|   local.get 0 i32.load i32.const 255 i32.and)
        $| (func (export "init")
        $|   i32.const 8 i32.const -1 i32.store
        $|   i32.const 8 i32.const 42 i32.store offset=4)
        $| (func (export "partial") (param i32)
        $|   local.get 0 i32.const 7 i32.store
        $|   local.get 0 i32.const 42 i32.store offset=4)
        $| (func (export "read") (result i64) i32.const 8 i64.load))
      ),
    )
    let (a, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt=true,
    )
    let ir = db.unwrap()
    assert_eq(ir.get(0).unwrap().ir.contains("load8_u.i32"), memory == "1")
    assert_true(ir.get(1).unwrap().ir.contains("load.i32"))
    assert_eq(ir.get(2).unwrap().ir.contains("store.i64"), memory == "1")
    assert_false(ir.get(3).unwrap().ir.contains("store.i64"))
    if memory != "1" {
      continue
    }
    let jit = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(a),
      @core_jit.build_func_signatures(m),
    )
    defer jit.close()
    let mem = jit.alloc_guarded_memory(1, Some(1))
    assert_false(mem.is_null())
    jit.call_with_context(jit.get_func(2).unwrap(), []) |> ignore
    assert_eq(jit.call_with_context(jit.get_func(0).unwrap(), []), [255L])
    assert_eq(jit.call_with_context(jit.get_func(4).unwrap(), []), [
      0x2affffffffL,
    ])
    for (idx, address) in [(1, 65535L), (3, 65532L)] {
      try jit.call_with_context(jit.get_func(idx).unwrap(), [address]) catch {
        JITTrap(MemoryOutOfBounds, _) => ()
        e => fail(e.to_string())
      } noraise {
        _ => fail("lost memory trap")
      }
    }
    assert_eq(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), 7L)
  }
}

///|
test "paired word accesses and reversed immediate selects preserve operand order" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "store") (param i32 i32 i32)
      #|   local.get 0 i32.load offset=12 drop
      #|   local.get 0 local.get 1 i32.store offset=8
      #|   local.get 0 local.get 2 i32.store offset=4)
      #| (func (export "read") (param i32) (result i32)
      #|   local.get 0 i32.load offset=12 drop
      #|   local.get 0 i32.load offset=8
      #|   local.get 0 i32.load offset=4 i32.sub)
      #| (func (export "select") (param i32 i64 i64) (result i64)
      #|   local.get 1 local.get 2 i32.const 42 local.get 0 i32.lt_s select))
    ),
  )
  let code : Map[Int32, String] = Map([])
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    diagnostics=Some({
      function_index: None,
      milkir: false,
      optimized: false,
      vcode: Selected,
      on_function: event => {
        if event.native is Ok(native) {
          code[event.index] = native.target_vcode.unwrap()
        }
      },
    }),
  )
  let paired = a.manifest.target.architecture is AArch64
  assert_eq(code[0].contains("StorePair32(4)"), paired)
  assert_eq(code[1].contains("LoadPair32(4)"), paired)
  assert_true(code[2].contains("CompareSelectImmediate"))
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  assert_false(mem.is_null())
  jit.call_with_context(jit.get_func(0).unwrap(), [8L, 57L, 15L]) |> ignore
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 12L, 4), 15L)
  assert_eq(jit.call_with_context(jit.get_func(1).unwrap(), [8L]), [42L])
  for (x, expected) in [(43L, 0x100000000L), (42L, 9L), (-1L, 9L)] {
    assert_eq(
      jit.call_with_context(jit.get_func(2).unwrap(), [x, 0x100000000L, 9L]),
      [expected],
    )
  }
}

///|
test "static headers require a proven value and polls invalidate it" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1) (data (i32.const 16) "\ff\ff\ff\ff")
      #| (func $inc (param $p i32) (local $rc i32) (local $a i32)
      #|   local.get $p i32.const 8 i32.sub local.set $a
      #|   local.get $a i32.load local.tee $rc i32.const 32 i32.ge_s if
      #|     local.get $a local.get $rc i32.const 32 i32.add i32.store end)
      #| (func (export "initialized") (param $n i32)
      #|   loop $l i32.const 16 i32.const -1 i32.store i32.const 24 call $inc
      #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end)
      #| (func (export "mutable") (param $n i32)
      #|   loop $l i32.const 24 call $inc
      #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end))
    ),
  )
  for polling in [false, true] {
    let (_, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt=true,
      enable_cancellation=polling,
    )
    let initialized = db.unwrap().get(1).unwrap().ir
    assert_eq(initialized.contains("load.i32"), polling)
    assert_eq(initialized.contains("icmp.sge"), polling)
    assert_true(db.unwrap().get(2).unwrap().ir.contains("load.i32"))
  }
}
