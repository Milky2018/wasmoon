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
      formbt=true,
      enable_cancellation=polling,
    )
    let initialized = db.unwrap().get(1).unwrap().ir
    assert_eq(initialized.contains("load.i32"), polling)
    assert_eq(initialized.contains("icmp.sge"), polling)
    assert_true(db.unwrap().get(2).unwrap().ir.contains("load.i32"))
  }
}

///|
test "descending constant word stores merge when covered and preserve guard-page traps" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "static_desc")
      #|   i32.const 16 i32.const 42 i32.store offset=4
      #|   i32.const 16 i32.const 7 i32.store)
      #| (func (export "covered_desc") (param i32)
      #|   local.get 0 i32.load offset=4 drop
      #|   local.get 0 i32.const 99 i32.store offset=4
      #|   local.get 0 i32.const 11 i32.store)
      #| (func (export "uncovered_desc") (param i32)
      #|   local.get 0 i32.const 99 i32.store offset=4
      #|   local.get 0 i32.const 11 i32.store)
      #| (func (export "read64") (param i32) (result i64)
      #|   local.get 0 i64.load))
    ),
  )
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    formbt=true,
  )
  let ir = db.unwrap()
  assert_true(
    ir.get(0).unwrap().ir.contains("store.i64"),
    msg=ir.get(0).unwrap().ir,
  )
  assert_true(
    ir.get(1).unwrap().ir.contains("store.i64"),
    msg=ir.get(1).unwrap().ir,
  )
  assert_false(
    ir.get(2).unwrap().ir.contains("store.i64"),
    msg=ir.get(2).unwrap().ir,
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  assert_false(mem.is_null())
  jit.call_with_context(jit.get_func(0).unwrap(), []) |> ignore
  assert_eq(jit.call_with_context(jit.get_func(3).unwrap(), [16L]), [
    (42L << 32) | 7L,
  ])
  jit.call_with_context(jit.get_func(1).unwrap(), [32L]) |> ignore
  assert_eq(jit.call_with_context(jit.get_func(3).unwrap(), [32L]), [
    (99L << 32) | 11L,
  ])
  @wasmoon_jit.memory_atomic_store(mem, 65532L, 4, 555L)
  try jit.call_with_context(jit.get_func(2).unwrap(), [65532L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost descending store trap")
  }
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), 555L)
}

///|
test "inline VMContext global cells reuse values across linear memory stores" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (global $root (mut i32) (i32.const 64))
      #| (func (export "step") (param i32) (result i32) (local $r i32)
      #|   global.get $root local.set $r
      #|   local.get 0 local.get $r i32.store
      #|   global.get $root
      #|   local.get $r i32.const 16 i32.add global.set $root))
    ),
  )
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    formbt=true,
  )
  let ir = db.unwrap().get(0).unwrap().ir
  assert_false(ir.contains("load.i64"), msg=ir)
  assert_eq(ir.split("global_value").count(), 3, msg=ir)
  assert_eq(ir.split("load.i32").count(), 2, msg=ir)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  let (ctx, _) = @core_jit.bind_owned_jit_module_context(
    m, jit, instance, store,
  )
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, instance, 0, [I32(0)]), [I32(64)])
  assert_eq(ctx.call_core_func(store, instance, 0, [I32(4)]), [I32(80)])
  assert_eq(store.get_global(instance.global_addrs[0]).get(), I32(96))
}

///|
test "bit-test selects and interleaved or static paired word accesses fuse cleanly" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "bittest_sel") (param i32 i64 i64) (result i64)
      #|   local.get 1 local.get 2
      #|   local.get 0 i32.const 1 i32.and i32.eqz select)
      #| (func (export "static_pair") (param i32 i32) (result i32)
      #|   i32.const 16 local.get 0 i32.store
      #|   i32.const 16 local.get 1 i32.const 5 i32.add i32.store offset=4
      #|   i32.const 16 i32.load i32.const 3 i32.mul
      #|   i32.const 20 i32.load i32.add))
    ),
  )
  let code : Map[Int32, String] = Map([])
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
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
  if a.manifest.target.architecture is AArch64 {
    assert_true(code[0].contains("BitTestSelectImmediate"), msg=code[0])
    assert_true(code[1].contains("StorePair32(0)"), msg=code[1])
    assert_true(code[1].contains("LoadPair32(0)"), msg=code[1])
  } else {
    assert_true(code[0].contains("TestSelectImmediate"), msg=code[0])
  }
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  assert_eq(jit.call_with_context(jit.get_func(0).unwrap(), [4L, 100L, 200L]), [
    100L,
  ])
  assert_eq(jit.call_with_context(jit.get_func(0).unwrap(), [5L, 100L, 200L]), [
    200L,
  ])
  assert_eq(jit.call_with_context(jit.get_func(1).unwrap(), [10L, 20L]), [55L])
}

///|
test "rebased distinct constant-address stores merge and 64-bit unsigned 32-bit test masks select immediately" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "rebased_const_stores") (result i64)
      #|   i32.const 16 i32.const 0x11223344 i32.store
      #|   i32.const 20 i32.const 0x55667788 i32.store
      #|   i32.const 16 i64.load)
      #| (func (export "u32_high_mask64") (param i64 i64 i64) (result i64)
      #|   local.get 1 local.get 2
      #|   local.get 0 i64.const 0x80000000 i64.and i64.const 0 i64.ne select)
      #| (func (export "ref_bittest") (param i32 externref externref) (result externref)
      #|   local.get 1 local.get 2
      #|   local.get 0 i32.const 1 i32.and i32.eqz select (result externref)))
    ),
  )
  let validated = validate_module_for_execution(m)
  let (a, db) = compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=true,
    formbt=true,
  )
  let store_ir = db.unwrap().get(0).unwrap().ir
  assert_true(store_ir.contains("store.i64"), msg=store_ir)
  let shape = @wasmoon_jit.context_shape(m)
  let trans_ctx = @wasm_frontend.translation_context_from_module(
    m,
    @compiler.wasm_frontend_embedding_environment(context_shape=shape),
  )
  let val_ctx = @wasm_frontend.wasm_validation_context(trans_ctx)
  for target in [@wasmoon_jit.NativeTarget::X64, AArch64] {
    let compiler = @wasmoon_jit.NativeCompiler(target, context_shape=shape)
    for idx in [1, 2] {
      let ty = m.validated_func_type_at(m.funcs[idx])
      let body = @wasm_frontend.translate_function_body(
        trans_ctx,
        "f\{idx}",
        ty,
        m.codes[idx].locals,
        m.codes[idx].body,
      )
      @wasm_optimize.optimize(body, val_ctx) |> ignore
      let diag = compiler.diagnose_wasm_body(body, val_ctx, function_index=idx)
      let expected = if target is AArch64 {
        "BitTestSelectImmediate"
      } else {
        "TestSelectImmediate"
      }
      assert_true(diag.target_vcode.contains(expected), msg=diag.target_vcode)
    }
  }
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  assert_eq(jit.call_with_context(jit.get_func(0).unwrap(), []), [
    0x5566778811223344L,
  ])
  assert_eq(
    jit.call_with_context(jit.get_func(1).unwrap(), [0x80000000L, 11L, 22L]),
    [11L],
  )
  assert_eq(
    jit.call_with_context(jit.get_func(1).unwrap(), [0x100000000L, 11L, 22L]),
    [22L],
  )
  assert_eq(jit.call_with_context(jit.get_func(2).unwrap(), [0L, 101L, 202L]), [
    101L,
  ])
  assert_eq(jit.call_with_context(jit.get_func(2).unwrap(), [1L, 101L, 202L]), [
    202L,
  ])
}

///|
test "descending distinct-base constant stores merge and legacy contexts avoid global-cell hoisting" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (global $g (mut i32) (i32.const 5))
      #| (func (export "desc_distinct_const") (result i64)
      #|   i32.const 20 i32.const 0x55667788 i32.store
      #|   i32.const 16 i32.const 0x11223344 i32.store
      #|   i32.const 16 i64.load)
      #| (func (export "untaken_global_loop") (param $n i32) (param $take i32) (result i32)
      #|   (local $acc i32)
      #|   loop $l
      #|     local.get $take if
      #|       local.get $acc global.get $g i32.add local.set $acc
      #|     end
      #|     local.get $acc i32.const 1 i32.add local.set $acc
      #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l
      #|   end
      #|   local.get $acc))
    ),
  )
  let validated = validate_module_for_execution(m)
  let (a, db) = compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=true,
    formbt=true,
  )
  let desc_ir = db.unwrap().get(0).unwrap().ir
  inspect(desc_ir.contains("store.i64"), content="true")
  let legacy_ctx = @wasm_frontend.translation_context_from_module(
    m,
    @compiler.wasm_frontend_embedding_environment(context_shape=Legacy),
  )
  let legacy_val = @wasm_frontend.wasm_validation_context(legacy_ctx)
  let legacy_body = @wasm_frontend.translate_function_body(
    legacy_ctx,
    "untaken_global_loop",
    m.validated_func_type_at(m.funcs[1]),
    m.codes[1].locals,
    m.codes[1].body,
  )
  @wasm_optimize.optimize(legacy_body, legacy_val) |> ignore
  inspect(legacy_body.print().contains("wasm:1"), content="false")
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  debug_inspect(
    jit.call_with_context(jit.get_func(0).unwrap(), []),
    content="[6153737367135073092]",
  )
}

///|
test "default compilation pairs bounds-covered word accesses without formbt-only rewrites" {
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "quad_copy") (param $src i32) (param $dst i32)
      #|   (local $a i32) (local $b i32) (local $c i32) (local $d i32)
      #|   local.get $src i32.load offset=12 local.set $d
      #|   local.get $dst i64.const 0 i64.store offset=8
      #|   local.get $src i32.load local.set $a
      #|   local.get $src i32.load offset=4 local.set $b
      #|   local.get $a i32.const 7 i32.rotl local.set $a
      #|   local.get $src i32.load offset=8 local.set $c
      #|   local.get $dst local.get $a i32.store
      #|   local.get $dst local.get $b i32.const 3 i32.shr_u i32.store offset=4
      #|   local.get $dst local.get $c i32.store offset=8
      #|   local.get $dst local.get $d i32.store offset=12)
      #| (func (export "no_formbt_rewrites") (result i32)
      #|   i32.const 32 i32.const -1 i32.store
      #|   i32.const 36 i32.const 42 i32.store
      #|   i32.const 32 i32.load i32.const 255 i32.and)
      #| (func (export "div_barrier") (param $d i32)
      #|   i32.const 48 i32.const 77 i32.store
      #|   i32.const 52 i32.const 100 local.get $d i32.div_s i32.store)
      #| (func (export "asc_oob") (param $p i32)
      #|   local.get $p i32.const 7 i32.store
      #|   local.get $p i32.const 42 i32.store offset=4)
      #| (func (export "desc_oob") (param $p i32)
      #|   local.get $p i32.const 99 i32.store offset=4
      #|   local.get $p i32.const 11 i32.store))
    ),
  )
  let code : Map[Int32, String] = Map([])
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    formbt=false,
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
  let ir1 = db.unwrap().get(1).unwrap().ir
  inspect(ir1.contains("load8_u.i32"), content="false")
  inspect(ir1.contains("store.i64"), content="false")
  inspect(ir1.contains("load.i32"), content="true")
  let paired = a.manifest.target.architecture is AArch64
  inspect(code[0].contains("LoadPair32(0)"), content=paired.to_string())
  inspect(code[0].contains("StorePair32(0)"), content=paired.to_string())
  inspect(code[0].contains("StorePair32(8)"), content=paired.to_string())
  inspect(code[1].contains("StorePair32(0)"), content=paired.to_string())
  inspect(code[2].contains("StorePair32"), content="false")
  inspect(code[3].contains("StorePair32"), content="false")
  inspect(code[4].contains("StorePair32"), content="false")
  let shared_mod = @core_wat.parse(
    (
      #|(module (memory 1 1 shared)
      #| (func (export "shared_pair") (param $a i32) (param $b i32)
      #|   i32.const 16 local.get $a i32.store
      #|   i32.const 20 local.get $b i32.store))
    ),
  )
  let shared_code : Map[Int32, String] = Map([])
  let _ = compile_validated_module_to_jit(
    validate_module_for_execution(shared_mod),
    debug=false,
    dump_on_trap=false,
    formbt=false,
    diagnostics=Some({
      function_index: None,
      milkir: false,
      optimized: false,
      vcode: Selected,
      on_function: event => {
        if event.native is Ok(native) {
          shared_code[event.index] = native.target_vcode.unwrap()
        }
      },
    }),
  )
  inspect(shared_code[0].contains("StorePair32"), content="false")
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  assert_false(mem.is_null())
  @wasmoon_jit.memory_atomic_store(mem, 100L, 4, 0x01020304L)
  @wasmoon_jit.memory_atomic_store(mem, 104L, 4, 80L)
  @wasmoon_jit.memory_atomic_store(mem, 108L, 4, 303L)
  @wasmoon_jit.memory_atomic_store(mem, 112L, 4, 404L)
  jit.call_with_context(jit.get_func(0).unwrap(), [100L, 200L]) |> ignore
  inspect(
    @wasmoon_jit.memory_atomic_load(mem, 200L, 4),
    content="\{((0x01020304 << 7) | (0x01020304 >> 25)).reinterpret_as_uint().to_int64()}",
  )
  inspect(@wasmoon_jit.memory_atomic_load(mem, 204L, 4), content="10")
  inspect(@wasmoon_jit.memory_atomic_load(mem, 208L, 4), content="303")
  inspect(@wasmoon_jit.memory_atomic_load(mem, 212L, 4), content="404")
  debug_inspect(
    jit.call_with_context(jit.get_func(1).unwrap(), []),
    content="[255]",
  )
  try jit.call_with_context(jit.get_func(2).unwrap(), [0L]) catch {
    JITTrap(IntegerDivisionByZero, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost division trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 48L, 4), content="77")
  @wasmoon_jit.memory_atomic_store(mem, 65532L, 4, 0L)
  try jit.call_with_context(jit.get_func(3).unwrap(), [65532L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost ascending store trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), content="7")
  @wasmoon_jit.memory_atomic_store(mem, 65532L, 4, 555L)
  try jit.call_with_context(jit.get_func(4).unwrap(), [65532L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost descending store trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), content="555")
}
