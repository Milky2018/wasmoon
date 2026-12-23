///|
test "folded bulk lengths keep both complete bounds checks and source offsets" {
  let wat =
    #|(module (memory 1) (func $len (result i32) i32.const 8)
    #| (func (export "fill") (param i32 i32) local.get 0 local.get 1 call $len memory.fill)
    #| (func (export "copy") (param i32 i32) local.get 0 local.get 1 call $len memory.copy)
    #| (func (export "read") (param i32) (result i32) local.get 0 i32.load8_u))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let artifact = compile_module(bytes)
  for i in [1, 2] {
    assert_true(artifact.functions[i].relocations.is_empty())
  }
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    [
      FuncType([], [I32]),
      FuncType([I32, I32], []),
      FuncType([I32, I32], []),
      FuncType([I32], [I32]),
    ],
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  let fill = jit.get_func(1).unwrap()
  let copy = jit.get_func(2).unwrap()
  let read = jit.get_func(3).unwrap()
  jit.call_with_context(fill, [65528L, 0x1abL]) |> ignore
  for
    (f, args, subopcode) in [
      (fill, [65529L, 0L], 11),
      (copy, [65529L, 0L], 10),
      (copy, [65528L, 65529L], 10),
    ] {
    try jit.call_with_context(f, args) catch {
      JITTrap(_, _) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("expected out-of-bounds bulk operation")
    }
    let offset = jit.get_last_trap_report().unwrap().wasm_offset
      .unwrap()
      .to_int()
    assert_eq(bytes[offset], b'\xfc')
    assert_eq(bytes[offset + 1].to_int(), subopcode)
    for address in 65528..<65536 {
      assert_eq(jit.call_with_context(read, [address.to_int64()]), [171L])
    }
  }
}
