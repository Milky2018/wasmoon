///|
test "formbt inlines header writes and getters with precise memory trap frames" {
  let wat =
    #|(module (memory 1)
    #| (func $write (param i32 i32 i32 i32)
    #|   local.get 0 local.get 2 i32.store
    #|   local.get 1 local.get 3 i32.store8)
    #| (func $read (param i32 i32 i32) (result i32)
    #|   local.get 0 i32.load local.get 1 i32.load8_u i32.add local.get 2 i32.add)
    #| (func (export "write") (param i32 i32 i32 i32)
    #|   local.get 0 local.get 1 local.get 2 local.get 3 call $write)
    #| (func (export "read") (param i32 i32 i32) (result i32)
    #|   local.get 0 local.get 1 local.get 2 call $read))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let traces = []
  for formbt in [false, true] {
    let trace = PrelinkTrace({})
    let a = compile_module(
      diagnostics=trace.observer(),
      bytes,
      opt_level=2,
      enable_cancellation=true,
      formbt~,
    )
    for (caller, callee) in [(2, 0), (3, 1)] {
      assert_eq(
        trace.function(a, caller).relocations.any(r => {
          r.target is Code(symbol) && symbol.name == "wasm.func.\{callee}"
        }),
        !formbt,
      )
    }
    let args : Array[@types.ValueType] = [I32, I32, I32]
    let m = @jit.JITModule::load_artifact(verify_compiled_jit_artifact(a), [
      ([..args, I32], []),
      (args, [I32]),
      ([..args, I32], []),
      (args, [I32]),
    ])
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    let write = m.get_func(2).unwrap()
    let read = m.get_func(3).unwrap()
    assert_true(m.set_cooperative_scheduling(true, quantum=1))
    let mut outcome = m.start_continuation_call(write, [8L, 16L, 258L, 5L])
    let mut yields = 0
    while outcome is JITSuspended(CooperativeYield, continuation) {
      errdefer continuation.cancel()
      yields += 1
      outcome = continuation.continue_execution()
    }
    assert_true(outcome is JITReturned([]))
    assert_eq(yields, 2)
    assert_true(m.set_cooperative_scheduling(false))
    assert_eq(m.call_with_context(read, [8L, 16L, 3L]), [266L])
    let offsets = []
    for (caller, callee) in [(2, 0), (3, 1)] {
      for first in [true, false] {
        let inputs = if first { [65536L, 16L, 7L] } else { [8L, 65536L, 7L] }
        if caller == 2 {
          inputs.push(7L)
        }
        try m.call_with_context(m.get_func(caller).unwrap(), inputs) catch {
          JITTrap(_, _) => ()
          err => raise err
        } noraise {
          _ => fail("out-of-bounds access returned")
        }
        guard m.get_last_trap_report().unwrap().wasm_frames
          is [
            { func_idx: leaf, wasm_offset: Some(at), .. },
            { func_idx: parent, wasm_offset: Some(site), .. },
            ..,
          ] else {
          fail("missing memory access trap frames")
        }
        assert_eq((leaf, parent), (callee, caller))
        let opcode : Byte = if caller == 2 {
          if first {
            b'\x36'
          } else {
            b'\x3a'
          }
        } else if first {
          b'\x28'
        } else {
          b'\x2d'
        }
        assert_eq(bytes[at.to_int()], opcode)
        assert_eq(bytes[site.to_int()], b'\x10')
        offsets.push((at, site))
      }
    }
    // The first store completed before the second store trapped.
    assert_eq(m.call_with_context(read, [8L, 16L, 0L]), [12L])
    traces.push(offsets)
  }
  assert_eq(traces[0], traces[1])
}

///|
test "formbt bounds memory leaf effects and call depth" {
  let wat =
    #|(module (memory 1)
    #| (func $two (param i32)
    #|   local.get 0 local.get 0 i32.load i32.const 1 i32.add i32.store)
    #| (func $empty)
    #| (func $three (param i32)
    #|   local.get 0 i32.load drop local.get 0 i32.load drop local.get 0 i32.load drop)
    #| (func $writes_result (param i32) (result i32)
    #|   local.get 0 i32.const 1 i32.store i32.const 7)
    #| (func $nested (param i32) local.get 0 call $two)
    #| (func $four_args (param i32 i32 i32 i32) (result i32) local.get 0 i32.load)
    #| (func (export "run") (param i32)
    #|   local.get 0 call $two call $empty local.get 0 call $three
    #|   local.get 0 call $writes_result drop local.get 0 call $nested
    #|   local.get 0 i32.const 0 i32.const 0 i32.const 0 call $four_args drop))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  for level in [1, 2] {
    let trace = PrelinkTrace({})
    let a = compile_module(
      bytes,
      diagnostics=trace.observer(),
      opt_level=level,
      formbt=true,
    )
    for index in 0..<6 {
      let name = "wasm.func.\{index}"
      let called = trace.function(a, 6).relocations.any(r => {
        r.target is Code(symbol) && symbol.name == name
      })
      assert_eq(called, level == 1 || index >= 2)
    }
  }
}

///|
test "canonical NaNs survive inlining a float store" {
  let wat =
    #|(module (memory 1)
    #| (func $store (param i32 f32)
    #|   local.get 0 local.get 1 f32.const 1 f32.add f32.store)
    #| (func (export "run") (param i32) (result i32)
    #|   i32.const 0 local.get 0 f32.reinterpret_i32 call $store
    #|   i32.const 0 i32.load))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  for formbt in [false, true] {
    let trace = PrelinkTrace({})
    let a = compile_module(
      diagnostics=trace.observer(),
      bytes,
      opt_level=2,
      nan_canonicalization=true,
      formbt~,
    )
    assert_eq(
      trace.function(a, 1).relocations.any(r => {
        r.target is Code(symbol) && symbol.name == "wasm.func.0"
      }),
      !formbt,
    )
    let m = @jit.JITModule::load_artifact(verify_compiled_jit_artifact(a), [
      ([I32, F32], []),
      ([I32], [I32]),
    ])
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    assert_eq(m.call_with_context(m.get_func(1).unwrap(), [0x7fc00001L]), [
      0x7fc00000L,
    ])
  }
}

///|
test "a known reference getter attributes division by zero to the inlined instruction" {
  let source =
    #|(module (type $b (struct (field i32)))
    #| (type $t (func (param (ref null $b)) (result i32)))
    #| (func $divide (type $t) i32.const 99 local.get 0 struct.get $b 0 i32.div_s)
    #| (elem declare func $divide)
    #| (func (export "run") (param i32) (result i32)
    #|   local.get 0 struct.new $b ref.func $divide call_ref $t))
  let bytes = @encoder.encode_bytes(@core_wat.parse(source))
  let (m, sources) = @parser.parse_module_with_sources(bytes)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let ctx = compile_native_module_context(
    m,
    instance,
    store,
    2,
    fn(_) { () },
    fn(_) { false },
    source_module=Some(bytes),
    instruction_sources=sources,
  ).unwrap()
  defer ctx.close()
  try ctx.call_core_func(store, instance, 1, [I32(0)]) catch {
    Trap(IntegerDivisionByZero, _) => ()
    error => raise error
  } noraise {
    _ => fail("division by zero returned")
  }
  let report = ctx.jit_module.get_last_trap_report().unwrap()
  guard report.wasm_frames
    is [
      { func_idx: 0, native_offset: None, wasm_offset: Some(divide), .. },
      { func_idx: 1, wasm_offset: Some(site), .. },
      ..,
    ] else {
    fail("missing inlined getter or caller")
  }
  assert_eq(bytes[divide.to_int()], b'\x6d')
  assert_eq(bytes[site.to_int()], b'\x14')
}
