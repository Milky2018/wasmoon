///|
test "accumulator preserves source quanta, aliases, wraparound and signed shift counts" {
  let (store, instance) = @executor.instantiate_module(
    @types.Module::simple(
      [I32],
      [I32],
      [
        LocalGet(0),
        I32Const(1),
        I32Add,
        LocalGet(0),
        I32Xor,
        I32Const(-1),
        I32ShrU,
        LocalTee(0),
        LocalGet(0),
        I32Add,
      ],
      "run",
    ),
  )
  defer store.close()
  for quantum in 1..<=11 {
    let mut outcome = @executor.call_func_by_index_resumable(
      store,
      instance,
      0,
      [I32(2147483647)],
      _ => None,
      cooperative=true,
      cooperative_quantum=quantum,
    )
    let mut yields = 0
    while outcome is Suspended(CooperativeYield, continuation) {
      yields += 1
      outcome = continuation.continue_execution()
    }
    assert_eq(yields, 9 / quantum)
    guard outcome is Returned(values) else { fail("unexpected suspension") }
    assert_eq(values, [I32(2)])
  }
}

///|
test "elided operands still have an exact logical peak" {
  let module_ = @types.Module::simple(
    [I32],
    [I32],
    [LocalGet(0), I32Const(3), I32Mul, LocalSet(0), LocalGet(0)],
    "run",
  )
  for bytes in [255L, 256L] {
    let (store, instance) = byte_limited_instance(module_, bytes)
    defer store.close()
    try @executor.call_func_by_index(store, instance, 0, [I32(14)]) catch {
      InterpreterStackBytesExceeded => assert_eq(bytes, 255L)
      err => fail(err.to_string())
    } noraise {
      values => {
        assert_eq(bytes, 256L)
        assert_eq(values, [I32(42)])
      }
    }
  }
}

///|
test "depth-zero branches preserve loop parameters" {
  let m = @wat.parse(
    (
      #|(module (func (export "loop") (param i32) (result i32)
      #| local.get 0
      #| loop (param i32) (result i32)
      #|   i32.const 1 i32.sub local.tee 0 local.get 0 br_if 0
      #| end))
    ),
  )
  let (store, instance) = @executor.instantiate_module(m)
  defer store.close()
  assert_eq(@executor.call_func_by_index(store, instance, 0, [I32(12)]), [
    I32(0),
  ])
}
