///|
test "conditional RC stores keep the entry poll, signed header and trap frames" {
  let wat =
    #|(module (memory 1)
    #| (func $inc (param $p i32) (local $v i32)
    #|   local.get $p i32.const 8 i32.sub local.set $p
    #|   local.get $p i32.load local.tee $v i32.const 32 i32.ge_s if
    #|     local.get $p local.get $v i32.const 32 i32.add i32.store end)
    #| (func (export "run") (param $r i32) (param $p i32) (result i32) (local $i i32)
    #|   i32.const 0 local.get $r i32.store
    #|   loop $l local.get $p call $inc
    #|     local.get $i i32.const 1 i32.add local.tee $i i32.const 2 i32.lt_s br_if $l end
    #|   i32.const 0 i32.load))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  for tuned in [false, true] {
    let trace = PrelinkTrace({})
    let artifact = compile_module(
      diagnostics=trace.observer(),
      bytes,
      opt_level=2,
      formbt=tuned,
      enable_cancellation=true,
    )
    let calls = trace.function(artifact, 1).relocations
    assert_eq(
      calls.any(r => r.target is Code({ name: "wasm.func.0", })),
      !tuned,
    )
    let m = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(artifact),
      [([I32], []), ([I32, I32], [I32])],
    )
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    let run = m.get_func(1).unwrap()
    assert_true(m.set_cooperative_scheduling(true, quantum=1))
    let mut outcome = m.start_continuation_call(run, [32L, 8L])
    let mut yields = 0
    while outcome is JITSuspended(CooperativeYield, cont) {
      errdefer cont.cancel()
      yields += 1
      outcome = cont.continue_execution()
    }
    guard outcome is JITReturned([96L]) else {
      fail("RC update lost across poll")
    }
    assert_eq(yields, 5)
    assert_true(m.set_cooperative_scheduling(false))
    assert_eq(m.call_with_context(run, [-32L, 8L])[0].to_int(), -32)
    assert_eq(
      m.call_with_context(run, [0x7fffffe0L, 8L])[0].to_int(),
      -2147483648,
    )
    try m.call_with_context(run, [32L, 0L]) catch {
      JITTrap(_, _) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("expected header load to trap")
    }
    guard m.get_last_trap_report().unwrap().wasm_frames
      is [
        { func_idx: 0, wasm_offset: Some(load), .. },
        { func_idx: 1, wasm_offset: Some(call), .. },
        ..,
      ] else {
      fail("missing inlined RC frame")
    }
    assert_eq(bytes[load.to_int()], b'\x28')
    assert_eq(bytes[call.to_int()], b'\x10')
  }
}

///|
test "counted checks require the same unmodified bound and a zero-based unit step" {
  fn trap_count(
    memory : String,
    initial : Int32,
    step : Int32,
    tuned : Bool,
    secondary_offset : Int32,
    level : @wasm_optimize.OptLevel,
  ) -> Int32 raise {
    let wat =
      $|(module (memory \{memory})
      $| (func (export "run") (param $p i32) (local $i i32)
      $|   i32.const \{initial} local.set $i
      $|   block $end loop $next
      $|     local.get $i local.get $p i32.load i32.ge_s br_if $end
      $|     local.get $i local.get $p i32.load offset=\{secondary_offset} i32.const 1 i32.sub i32.gt_s if unreachable end
      $|     local.get $i i32.const 0 i32.lt_s if unreachable end
      $|     local.get $i i32.const \{step} i32.add local.set $i br $next end end))
    let m = @core_wat.parse(wat)
    let ctx = @wasm_frontend.translation_context_from_module(
      m,
      @wasmoon.wasm_frontend_embedding_environment(
        context_shape=@wasmoon_jit.context_shape(m),
      ),
    )
    let f = @wasm_frontend.translate_function_body(
      ctx,
      "run",
      m.validated_func_type_at(m.funcs[0]),
      m.codes[0].locals,
      m.codes[0].body,
    )
    @wasm_optimize.optimize_with_level(
      f,
      @wasm_frontend.wasm_validation_context(ctx),
      level,
      expand_checked_leaves=tuned,
    )
    |> ignore
    f.blocks.filter(b => b.terminator is Some(Trap(_, _))).length()
  }
  for tuned in [false, true] {
    for level in [@wasm_optimize.OptLevel::O2, O3] {
      assert_eq(trap_count("1", 0, 1, tuned, 0, level), 0)
      assert_eq(trap_count("1", 0, 1, tuned, 4, level), 1)
    }
    assert_true(trap_count("1", 0, 1, tuned, 0, O1) > 0)
  }
  for
    (memory, initial, step) in [("1", -1, 1), ("1", 0, 2), ("1 1 shared", 0, 1)] {
    guard trap_count(memory, initial, step, true, 0, O2) > 0 else {
      fail("eliminated check for \{memory}, \{initial}, \{step}")
    }
  }
}

///|
test "changed and unrelated lengths trap at the upper check on the first iteration" {
  for (before, offset) in [("local.get $p i32.const 0 i32.store", 0), ("", 4)] {
    let wat =
      $|(module (memory 1)
      $| (func (export "run") (param $p i32) (local $i i32)
      $|   local.get $p i32.const 1 i32.store
      $|   block $end loop $next
      $|     local.get $i local.get $p i32.load i32.ge_s br_if $end
      $|     \{before}
      $|     local.get $i local.get $p i32.load offset=\{offset} i32.const 1 i32.sub i32.gt_s if unreachable end
      $|     local.get $i i32.const 0 i32.lt_s if unreachable end
      $|     local.get $i i32.const 1 i32.add local.set $i br $next end end))
    let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
    let (module_, sources) = @parser.parse_module_with_sources(bytes)
    let (store, instance) = @executor.instantiate_module(module_)
    defer store.close()
    try @executor.call_exported_func(store, instance, "run", [I32(0)]) catch {
      Unreachable => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("interpreter missed the upper check")
    }
    let traps = sources[0].filter(s => bytes[s.byte_offset] == b'\x00')
    guard traps is [upper, _] else {
      fail("expected two unreachable instructions")
    }
    for formbt in [false, true] {
      let artifact = compile_module(bytes, opt_level=2, formbt~)
      let jit = @jit.JITModule::load_artifact(
        verify_compiled_jit_artifact(artifact),
        [([I32], [])],
      )
      defer jit.close()
      assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
      try jit.call_with_context(jit.get_func(0).unwrap(), [0L]) catch {
        JITTrap(Unreachable, _) => ()
        e => fail(e.to_string())
      } noraise {
        _ => fail("JIT missed the upper check")
      }
      guard jit.get_last_trap_report().unwrap().wasm_frames
        is [{ func_idx: 0, wasm_offset: Some(at), .. }, ..] else {
        fail("missing upper-check location")
      }
      assert_eq(at, upper.byte_offset.to_int64())
    }
  }
}

///|
test "polled range checks take priority and one leaves room for an RC pair" {
  let wat =
    #|(module (memory 1)
    #| (func $inc (param $p i32) (local $v i32) (local $addr i32)
    #|   local.get $p i32.const 8 i32.sub local.set $addr
    #|   local.get $addr i32.load local.tee $v i32.const 32 i32.ge_s if
    #|     local.get $addr local.get $v i32.const 32 i32.add i32.store end)
    #| (func $guard (param $i i32) (param $lo i32) (param $hi i32)
    #|   local.get $i local.get $hi i32.le_s if
    #|     local.get $i local.get $lo i32.ge_s if else unreachable end
    #|   else unreachable end)
    #| (func (export "scan") (param $n i32) (param $hi i32) (local $i i32)
    #|   block $done loop $next local.get $i local.get $n i32.ge_u br_if $done
    #|   i32.const 16 call $inc
    #|   local.get $i i32.const 0 local.get $hi call $guard
    #|   local.get $i i32.const 1 i32.add i32.const 0 local.get $hi call $guard
    #|   local.get $i i32.const 2 i32.add i32.const 0 local.get $hi call $guard
    #|   local.get $i i32.const 3 i32.add i32.const 0 local.get $hi call $guard
    #|   local.get $i i32.const 1 i32.add local.set $i br $next end end)
    #| (func $free (param i32) unreachable)
    #| (func $dec (param $p i32) (local $rc i32) (local $addr i32)
    #|   local.get $p i32.const 8 i32.sub local.set $addr
    #|   local.get $addr i32.load local.tee $rc i32.const 64 i32.ge_s if
    #|     local.get $addr local.get $rc i32.const 32 i32.sub i32.store
    #|   else local.get $rc i32.const 32 i32.ge_s if local.get $p call $free end end)
    #| (func (export "pair") (param $p i32) (param $n i32) (result i32) (local $v i32)
    #|   loop $l local.get $p call $inc
    #|     local.get $n i32.const 0 i32.const 100 call $guard
    #|     local.get $p i32.load offset=8 local.set $v
    #|     local.get $p call $dec
    #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end local.get $v))
  let trace = PrelinkTrace({})
  let artifact = compile_module(
    diagnostics=trace.observer(),
    @encoder.encode_bytes(@core_wat.parse(wat)),
    opt_level=2,
    formbt=true,
    enable_cancellation=true,
  )
  let calls = trace.function(artifact, 2).relocations
  assert_false(calls.any(r => r.target is Code({ name: "wasm.func.1", })))
  assert_true(calls.any(r => r.target is Code({ name: "wasm.func.0", })))
  let pair = trace.function(artifact, 5).relocations
  assert_false(pair.any(r => r.target is Code({ name: "wasm.func.1", })))
  assert_false(pair.any(r => r.target is Code({ name: "wasm.func.0", })))
  assert_false(pair.any(r => r.target is Code({ name: "wasm.func.4", })))
  assert_true(pair.any(r => r.target is Code({ name: "wasm.func.3", })))
}

///|
test "conditional decrement keeps the cold call, the signed header and its caller frame" {
  let source =
    #|(module (memory 1) (func $free (param i32) unreachable)
    #| (func $dec (param $p i32) (local $rc i32)
    #|   local.get $p i32.const 8 i32.sub i32.load local.tee $rc i32.const 64 i32.ge_s if
    #|     local.get $p i32.const 8 i32.sub local.get $rc i32.const 32 i32.sub i32.store
    #|   else local.get $rc i32.const 32 i32.ge_s if local.get $p call $free end end)
    #| (func (export "run") (param $rc i32) (param $n i32) (result i32)
    #|   i32.const 0 local.get $rc i32.store loop $l i32.const 8 call $dec
    #|   local.get $n i32.const 1 i32.sub local.tee $n br_if $l end i32.const 0 i32.load))
  let bytes = @encoder.encode_bytes(@core_wat.parse(source))
  let (m, sources) = @parser.parse_module_with_sources(bytes)
  let trace = PrelinkTrace({})
  let (artifact, debug_db) = compile_validated_module_to_jit(
    diagnostics=trace.observer(),
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    opt_level=2,
    formbt=true,
    instruction_sources=sources,
  )
  let sites = trace.function(artifact, 2).relocations
  assert_true(sites.any(r => r.target is Code({ name: "wasm.func.0", })))
  assert_false(sites.any(r => r.target is Code({ name: "wasm.func.1", })))
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    @core_jit.build_func_signatures(m),
    debug_db~,
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  let run = jit.get_func(2).unwrap()
  assert_eq(jit.call_with_context(run, [97L, 2L]), [33L])
  assert_eq(jit.call_with_context(run, [-32L, 3L])[0].to_int(), -32)
  try jit.call_with_context(run, [33L, 1L]) catch {
    JITTrap(_, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("expected last reference to reach the cold call")
  }
  let report = jit.get_last_trap_report().unwrap()
  let frames = report.wasm_frames
  assert_eq(frames.map(f => f.func_idx), [0, 1, 2])
  for i in [1, 2] {
    assert_eq(bytes[frames[i].wasm_offset.unwrap().to_int()], b'\x10')
  }
  let dump = report.dump.unwrap().contents
  assert_true(dump.contains("caller_func_idx: 2\n"))
  assert_true(dump.contains(debug_db.unwrap().get(2).unwrap().machine_code))
}

///|
test "balanced RC updates preserve overflow and a potentially trapping payload read" {
  for checked in [true, false] {
    let before = if checked {
      "local.get $p i32.load offset=12 drop"
    } else {
      ""
    }
    let wat =
      $|(module (memory 1)
      $| (func $free (param i32) unreachable)
      $| (func $inc (param $p i32) (local $rc i32) (local $a i32)
      $|   local.get $p i32.const 8 i32.sub local.set $a
      $|   local.get $a i32.load local.tee $rc i32.const 32 i32.ge_s if
      $|     local.get $a local.get $rc i32.const 32 i32.add i32.store end)
      $| (func $dec (param $p i32) (local $rc i32) (local $a i32)
      $|   local.get $p i32.const 8 i32.sub local.set $a
      $|   local.get $a i32.load local.tee $rc i32.const 64 i32.ge_s if
      $|     local.get $a local.get $rc i32.const 32 i32.sub i32.store
      $|   else local.get $rc i32.const 32 i32.ge_s if local.get $p call $free end end)
      $| (func (export "run") (param $p i32) (param $n i32) (local $x i32)
      $|   loop $l \{before}
      $|     local.get $p call $inc
      $|     local.get $p i32.load offset=8 local.set $x
      $|     local.get $p call $dec
      $|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end
      $|   i32.const 32 local.get $x i32.store))
    let m = @core_wat.parse(wat)
    let (a, db) = compile_validated_module_to_jit(
      validate_module_for_execution(m),
      debug=false,
      dump_on_trap=true,
      opt_level=2,
      formbt=true,
    )
    let ir = db.unwrap().get(3).unwrap().ir
    assert_eq(ir.contains("ext.wasm.call [0]"), !checked, msg=ir)
    let jit = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(a),
      @core_jit.build_func_signatures(m),
    )
    defer jit.close()
    let mem = jit.alloc_guarded_memory(1, Some(1))
    let run = jit.get_func(3).unwrap()
    for rc in [0L, 31L, 32L, 97L, 0x7fffffe0L, 0xffffffffL] {
      @wasmoon_jit.memory_atomic_store(mem, 0L, 4, rc)
      jit.call_with_context(run, [8L, 2L]) |> ignore
      assert_eq(
        @wasmoon_jit.memory_atomic_load(mem, 0L, 4).to_int(),
        if rc == 0x7fffffe0L {
          -2147483648
        } else {
          rc.to_int()
        },
      )
    }
    @wasmoon_jit.memory_atomic_store(mem, 65520L, 4, 32L)
    try jit.call_with_context(run, [65528L, 1L]) catch {
      JITTrap(MemoryOutOfBounds, _) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("expected bounds trap")
    }
    assert_eq(
      @wasmoon_jit.memory_atomic_load(mem, 65520L, 4),
      if checked {
        32L
      } else {
        64L
      },
    )
  }
}

///|
test "balanced RC updates fold across dominating probes and helper calls" {
  let wat =
    #|(module (memory 1)
    #| (func $free (param i32) unreachable)
    #| (func $eq (param i32 i32) (result i32)
    #|   local.get 0 i32.load local.get 1 i32.eq)
    #| (func $inc (param $p i32) (local $rc i32) (local $a i32)
    #|   local.get $p i32.const 8 i32.sub local.set $a
    #|   local.get $a i32.load local.tee $rc i32.const 32 i32.ge_s if
    #|     local.get $a local.get $rc i32.const 32 i32.add i32.store end)
    #| (func $dec (param $p i32) (local $rc i32) (local $a i32)
    #|   local.get $p i32.const 8 i32.sub local.set $a
    #|   local.get $a i32.load local.tee $rc i32.const 64 i32.ge_s if
    #|     local.get $a local.get $rc i32.const 32 i32.sub i32.store
    #|   else local.get $rc i32.const 32 i32.ge_s if local.get $p call $free end end)
    #| (func (export "probe") (param $p i32) (param $h i32) (param $k i32) (result i32) (local $psl i32)
    #|   local.get $p i32.load offset=12 local.get $h i32.eq if
    #|     local.get $p i32.load offset=16 local.get $k call $eq if
    #|       local.get $p i32.load offset=20 return
    #|     end
    #|   end
    #|   local.get $p call $inc
    #|   local.get $p i32.load offset=8 local.set $psl
    #|   local.get $p call $dec
    #|   local.get $psl))
  let m = @core_wat.parse(wat)
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    opt_level=2,
    formbt=true,
  )
  let ir = db.unwrap().get(4).unwrap().ir
  assert_false(ir.contains("ext.wasm.call [0]"), msg=ir)
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  let probe = jit.get_func(4).unwrap()
  @wasmoon_jit.memory_atomic_store(mem, 0L, 4, 32L)
  @wasmoon_jit.memory_atomic_store(mem, 16L, 4, 7L)
  @wasmoon_jit.memory_atomic_store(mem, 20L, 4, 111L)
  @wasmoon_jit.memory_atomic_store(mem, 24L, 4, 40L)
  @wasmoon_jit.memory_atomic_store(mem, 28L, 4, 999L)
  @wasmoon_jit.memory_atomic_store(mem, 40L, 4, 222L)
  assert_eq(jit.call_with_context(probe, [8L, 111L, 333L]), [7L])
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 0L, 4), 32L)
  assert_eq(jit.call_with_context(probe, [8L, 111L, 222L]), [999L])
}

///|
test "consecutive RC increments merge into one saturated update" {
  let wat =
    #|(module (memory 1)
    #| (func $inc (param $p i32) (local $rc i32) (local $a i32)
    #|   local.get $p i32.const 8 i32.sub local.set $a
    #|   local.get $a i32.load local.tee $rc i32.const 32 i32.ge_s if
    #|     local.get $a local.get $rc i32.const 32 i32.add i32.store end)
    #| (func (export "twice") (param $p i32) (param $n i32)
    #|   loop $l
    #|     local.get $p call $inc
    #|     local.get $p call $inc
    #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end)
    #| (func (export "guarded") (param $p i32) (param $n i32)
    #|   loop $l
    #|     local.get $p if local.get $p call $inc end
    #|     local.get $p call $inc
    #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end))
  let m = @core_wat.parse(wat)
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    opt_level=2,
    formbt=true,
  )
  let twice_ir = db.unwrap().get(1).unwrap().ir
  assert_eq(twice_ir.split("store.i32").count(), 2, msg=twice_ir)
  assert_true(twice_ir.contains("iconst 64"), msg=twice_ir)
  let guarded_ir = db.unwrap().get(2).unwrap().ir
  assert_true(guarded_ir.contains("iconst 64"), msg=guarded_ir)
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  for idx in [1, 2] {
    let f = jit.get_func(idx).unwrap()
    for
      (initial, expected) in [
        (-32L, -32),
        (0L, 0),
        (31L, 31),
        (32L, 96),
        (0x7fffffc0L, -2147483648),
        (0x7fffffdfL, -2147483617),
        (0x7fffffe0L, -2147483648),
        (0x7fffffffL, -2147483617),
      ] {
      @wasmoon_jit.memory_atomic_store(mem, 0L, 4, initial)
      jit.call_with_context(f, [8L, 1L]) |> ignore
      assert_eq(@wasmoon_jit.memory_atomic_load(mem, 0L, 4).to_int(), expected)
    }
  }
}

///|
test "consecutive RC increments preserve post-increment reads and intermediate pure values" {
  let wat =
    #|(module (memory 1)
    #| (func $inc (param $p i32) (local $rc i32) (local $a i32)
    #|   local.get $p i32.const 8 i32.sub local.set $a
    #|   local.get $a i32.load local.tee $rc i32.const 32 i32.ge_s if
    #|     local.get $a local.get $rc i32.const 32 i32.add i32.store end)
    #| (func (export "guarded_read") (param $p i32) (param $c i32) (param $n i32) (result i32) (local $sum i32)
    #|   loop $l
    #|     local.get $c if local.get $p call $inc end
    #|     local.get $p call $inc
    #|     local.get $sum local.get $p i32.load i32.add local.set $sum
    #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end
    #|   local.get $sum)
    #| (func (export "hoisted_pure") (param $p i32) (param $n i32) (result i32) (local $x i32)
    #|   loop $l
    #|     local.get $p call $inc
    #|     local.get $p i32.const 123 i32.add local.set $x
    #|     local.get $p call $inc
    #|     local.get $n i32.const 1 i32.sub local.tee $n br_if $l end
    #|   local.get $x))
  let m = @core_wat.parse(wat)
  let (a, db) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=true,
    opt_level=2,
    formbt=true,
  )
  let guarded_ir = db.unwrap().get(1).unwrap().ir
  let hoisted_ir = db.unwrap().get(2).unwrap().ir
  // Non-exclusive `second` whose address value is reused after `done2` must not
  // bypass `second` and break SSA dominance; exclusive `second` hoists and folds.
  assert_false(guarded_ir.contains("iconst 64"), msg=guarded_ir)
  assert_true(hoisted_ir.contains("iconst 64"), msg=hoisted_ir)
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  assert_false(mem.is_null())
  @wasmoon_jit.memory_atomic_store(mem, 8L, 4, 777L)
  @wasmoon_jit.memory_atomic_store(mem, 0L, 4, 32L)
  assert_eq(jit.call_with_context(jit.get_func(1).unwrap(), [8L, 0L, 1L]), [
    777L,
  ])
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 0L, 4), 64L)
  @wasmoon_jit.memory_atomic_store(mem, 0L, 4, 32L)
  assert_eq(jit.call_with_context(jit.get_func(1).unwrap(), [8L, 1L, 1L]), [
    777L,
  ])
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 0L, 4), 96L)
  @wasmoon_jit.memory_atomic_store(mem, 0L, 4, 32L)
  assert_eq(jit.call_with_context(jit.get_func(2).unwrap(), [8L, 1L]), [131L])
  assert_eq(@wasmoon_jit.memory_atomic_load(mem, 0L, 4), 96L)
}
