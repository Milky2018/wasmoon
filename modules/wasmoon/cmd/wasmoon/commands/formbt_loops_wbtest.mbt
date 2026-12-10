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
    let artifact = compile_module(
      bytes,
      opt_level=2,
      formbt=tuned,
      enable_cancellation=true,
    )
    let calls = artifact.functions[1].relocations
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
    before : String,
    offset : Int32,
    tuned : Bool,
  ) -> Int32 raise {
    let wat =
      $|(module (memory \{memory})
      $| (func (export "run") (param $p i32) (local $i i32)
      $|   i32.const \{initial} local.set $i
      $|   block $end loop $next
      $|     local.get $i local.get $p i32.load i32.ge_s br_if $end
      $|     \{before}
      $|     local.get $i local.get $p i32.load offset=\{offset} i32.const 1 i32.sub i32.gt_s if unreachable end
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
      O2,
      expand_checked_leaves=tuned,
    )
    |> ignore
    f.blocks.filter(b => b.terminator is Some(Trap(_, _))).length()
  }
  assert_eq(trap_count("1", 0, 1, "", 0, true), 0)
  for
    (memory, initial, step, before, offset) in [
      ("1", -1, 1, "", 0),
      ("1", 0, 2, "", 0),
      ("1", 0, 1, "", 4),
      ("1", 0, 1, "local.get $p i32.const 0 i32.store", 0),
      ("1 1 shared", 0, 1, "", 0),
    ] {
    guard trap_count(memory, initial, step, before, offset, true) > 0 else {
      fail(
        "eliminated check for \{memory}, \{initial}, \{step}, \{before}, \{offset}",
      )
    }
  }
  assert_true(trap_count("1", 0, 1, "", 0, false) > 0)
}
