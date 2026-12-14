///|
test "register countdown across leaf calls preserves visible progress" {
  // Exhaust the inline budget so the shared-entry and trapping calls survive.
  let reads = Array::make(32, "i32.const 17 call 0 drop").join(" ")
  let wat =
    #|(module (memory 1) (global (mut i32) (i32.const 0))
    #| (func (export "moonbit.array_length") (param i32) (result i32)
    #|   local.get 0 i32.const 4 i32.sub i32.load align=1)
    #| (func (export "caller") (param i32) (result i32) (local i32)
    #|   i32.const 13 i32.const 42 i32.store align=1
    #|   loop
    #|     global.get 0 i32.const 1 i32.add global.set 0
    $|     \{reads} i32.const 17 call 0 local.set 1
    #|     call $ordinary
    #|     global.get 0 i32.const 1 i32.add global.set 0
    #|     local.get 0 call 0 drop
    #|     global.get 0 i32.const 20 i32.lt_u br_if 0
    #|   end local.get 1)
    #| (func $ordinary (local i32)
    #|   loop local.get 0 i32.const 1 i32.add local.tee 0 i32.const 2 i32.lt_u br_if 0 end))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  fn trace_run(formbt : Bool) -> String raise {
    let trace = PrelinkTrace({})
    let artifact = compile_module(
      diagnostics=trace.observer(),
      bytes,
      opt_level=2,
      enable_cancellation=true,
      formbt~,
    )
    if artifact.manifest.target.architecture is AArch64 {
      let shared = trace.function(artifact, 1).relocations.filter(r => {
        r.target is Code(_) && r.addend > 0L
      })
      assert_eq(!shared.is_empty(), formbt)
      assert_true(
        trace.function(artifact, 1).relocations.any(r => {
          r.target is Code({ name: "wasm.func.2", }) && r.addend == 0L
        }),
      )
    }
    let m = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(@artifact.decode(@artifact.encode(artifact))),
      [([I32], [I32]), ([I32], [I32]), ([], [])],
    )
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    let cell = @wasmoon_jit.alloc_memory(16L)
    defer @wasmoon_jit.free_memory(cell)
    m.bind_globals([cell]) |> ignore
    let caller = m.get_func(1).unwrap()
    let leaf = m.get_func(0).unwrap()
    let trace = StringBuilder()
    for q in [1, 2, 3, 7, 31, 32, 64, 1024] {
      @wasmoon_jit.native_value_slot_write(cell, 0, 0L)
      assert_true(m.set_cooperative_scheduling(true, quantum=q))
      let mut event = m.start_continuation_call(caller, [17L])
      trace.write_string("q\{q}")
      while event is JITSuspended(CooperativeYield, cont) {
        trace.write_string(" \{@wasmoon_jit.native_value_slot_read(cell,0)}")
        assert_true(m.set_cooperative_scheduling(false))
        let inner = m.call_with_context(leaf, [17L])
        trace.write_string("=\{inner[0]}")
        assert_true(m.set_cooperative_scheduling(true, quantum=q))
        event = cont.continue_execution()
      }
      guard event is JITReturned([42L]) else { fail("incorrect result") }
      assert_eq(@wasmoon_jit.native_value_slot_read(cell, 0), 20L)
      trace.write_string("\n")
    }
    assert_true(m.set_cooperative_scheduling(false))
    for limit in [1, 2, 3, 4, 5, 8, 13, 29, 33, 99] {
      @wasmoon_jit.native_value_slot_write(cell, 0, 0L)
      let ticks = Ref(0)
      let status = m.call_with_context_controlled(
        caller,
        [17L],
        cancel=Some(() => {
          ticks.val += 1
          trace.write_string(" \{@wasmoon_jit.native_value_slot_read(cell,0)}")
          ticks.val == limit
        }),
      )
      trace.write_string(
        " \{ticks.val} \{@wasmoon_jit.native_value_slot_read(cell,0)}\n",
      )
      if ticks.val == limit {
        assert_true(status is Cancelled)
      } else {
        assert_true(status is Completed([42L]))
      }
    }
    for q in [1, 2, 3, 7] {
      @wasmoon_jit.native_value_slot_write(cell, 0, 0L)
      assert_true(m.set_cooperative_scheduling(true, quantum=q))
      try {
        let mut event = m.start_continuation_call(caller, [2L])
        while event is JITSuspended(CooperativeYield, cont) {
          trace.write_string(
            "t\{q}:\{@wasmoon_jit.native_value_slot_read(cell,0)} ",
          )
          event = cont.continue_execution()
        }
      } catch {
        JITTrap(kind, _) => assert_eq(kind, MemoryOutOfBounds)
        error => fail(error.to_string())
      } noraise {
        _ => fail("expected a trap")
      }
      guard m.get_last_trap_report().unwrap().wasm_frames
        is [
          { func_idx: 0, wasm_offset: Some(load), .. },
          { func_idx: 1, wasm_offset: Some(call), .. },
          ..,
        ] else {
        fail("lost caller")
      }
      assert_eq(bytes[load.to_int()], b'\x28')
      assert_eq(bytes[call.to_int()], b'\x10')
      trace.write_string(" \{load} \{call}\n")
    }
    trace.to_string()
  }
  assert_eq(trace_run(true), trace_run(false))
}

///|
test "forward direct edges skip shared countdown entries under register pressure" {
  // Distinct memory loads must all survive until the wide call. The quiet
  // caller reaches the same forward-declared leaf with two arguments live.
  let loads = Array::makei(24, i => "local.get 0 i32.load offset=\{4*i}").join(
    " ",
  )
  let params = Array::make(24, "i32").join(" ")
  let reads = Array::make(32, "local.get 0 call $leaf drop").join(" ")
  let wat = (
      #|(module (import "test" "observe" (func $observe (param PARAMS))) (memory 1)
      #| (func $quiet (param i32)
      #|   loop REPEATED call $observe
      $|   \{reads} local.get 0 call $leaf br_if 0 end)
      #| (func $busy (param i32)
      #|   loop LOADS call $observe
      $|   \{reads} local.get 0 call $leaf br_if 0 end)
      #| (func $leaf (param i32) (result i32) local.get 0 i32.const 4 i32.sub i32.load))
    )
    .replace(old="PARAMS", new=params)
    .replace(old="LOADS", new=loads)
    .replace(old="REPEATED", new=Array::make(24, "local.get 0").join(" "))
  let trace = PrelinkTrace({})
  let artifact = compile_module(
    diagnostics=trace.observer(),
    @encoder.encode_bytes(@core_wat.parse(wat)),
    opt_level=2,
    formbt=true,
    enable_cancellation=true,
  )
  let (partial, _) = compile_module_to_jit(
    @core_wat.parse(wat),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    enable_cancellation=true,
    local_compile_mask=Some([false, true, false]),
  )
  assert_eq(partial.functions.length(), 1)
  assert_true(partial.functions[0].code == trace.function(artifact, 1).code)
  assert_true(
    partial.functions[0].relocations == trace.function(artifact, 1).relocations,
  )
  for i, function in artifact.functions {
    assert_eq(function.identity.function_index, i + 1)
    if i < 2 {
      let direct = trace.function(artifact, i).relocations.filter(r => {
        r.target is Code({ name: "wasm.func.3", })
      })
      assert_false(direct.is_empty())
      let expected = if i == 0 &&
        artifact.manifest.target.architecture is AArch64 {
        16L
      } else {
        0L
      }
      for r in direct {
        assert_eq(r.addend, expected)
      }
    }
  }
}
