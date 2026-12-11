///|
test "versioned loops preserve live-out sums and the first failing check" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(@native_test_support.readonly_loop_wat("1", "", "")),
  )
  let (_, sources) = @parser.parse_module_with_sources(bytes)
  let traps = sources[0].filter(s => bytes[s.byte_offset] == b'\x00')
  assert_eq(traps.length(), 4)
  for level in [2, 3] {
    let m = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(
        compile_module(bytes, opt_level=level, formbt=false),
      ),
      [([I32], [I32]), ([I32, I32], [])],
    )
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    let run = m.get_func(0).unwrap()
    for
      (n, a, b, result) in [
        (3L, 4L, 3L, 4),
        (0L, 0L, -1L, 1),
        (-1L, 3L, 4L, -1),
        (1L, -2147483648L, -2147483648L, 0),
      ] {
      m.call_with_context(m.get_func(1).unwrap(), [a, b]) |> ignore
      assert_eq(m.call_with_context(run, [n])[0].to_int(), result)
    }
    for (a, b, trap) in [(1L, 2L, 0), (2L, 1L, 2), (1L, 1L, 0)] {
      m.call_with_context(m.get_func(1).unwrap(), [a, b]) |> ignore
      try m.call_with_context(run, [2L]) catch {
        JITTrap(Unreachable, _) => ()
        e => fail(e.to_string())
      } noraise {
        _ => fail("missed bounds trap")
      }
      assert_eq(
        m.get_last_trap_report().unwrap().wasm_frames[0].wasm_offset,
        Some(traps[trap].byte_offset.to_int64()),
      )
    }
  }
}

///|
test "a three-iteration fast path preserves narrow reads and the checked exit" {
  let wat = @native_test_support.readonly_loop_wat(
    "1",
    "",
    "local.get $sum local.get $i i32.load8_u i32.add local.set $sum",
    limit="i32.const 3",
  )
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  for level in [2, 3] {
    let m = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(compile_module(bytes, opt_level=level)),
      [([I32], [I32]), ([I32, I32], [])],
    )
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    let setup = m.get_func(1).unwrap()
    let run = m.get_func(0).unwrap()
    m.call_with_context(setup, [259L, 3L]) |> ignore
    // Initial difference 256, bytes 3 + 1 + 0, indices 0 + 1 + 2.
    assert_eq(m.call_with_context(run, [0L])[0].to_int(), 263)
    m.call_with_context(setup, [259L, 2L]) |> ignore
    try m.call_with_context(run, [0L]) catch {
      JITTrap(Unreachable, _) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("missed the third bounds check")
    }
  }
}

///|
test "counted loop returns the accumulator on normal and early exits at O2 and O3" {
  let wat =
    #|(module (memory 1)
    #| (func (export "run") (param $n i32) (param $stop i32) (result i32)
    #|   (local $i i32) (local $sum i32)
    #|   i32.const 0 i32.load i32.const 4 i32.load i32.sub local.set $sum
    #|   block $done block $early loop $next
    #|     local.get $i local.get $n i32.lt_s if
    #|       local.get $i i32.const 0 i32.load i32.lt_u if else unreachable end
    #|       local.get $i i32.const 4 i32.load i32.lt_u if else unreachable end
    #|       local.get $i local.get $stop i32.eq br_if $early
    #|       local.get $sum local.get $i i32.add local.set $sum
    #|       local.get $i i32.const 1 i32.add local.set $i br $next
    #|     end br $done
    #|   end end i32.const 8 i32.const 1 i32.store end local.get $sum)
    #| (func (export "setup") i32.const 0 i32.const 4 i32.store
    #|   i32.const 4 i32.const 5 i32.store i32.const 8 i32.const 0 i32.store)
    #| (func (export "exited_early") (result i32) i32.const 8 i32.load))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  for level in [2, 3] {
    let m = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(compile_module(bytes, opt_level=level)),
      [([I32, I32], [I32]), ([], []), ([], [I32])],
    )
    defer m.close()
    assert_false(m.alloc_guarded_memory(1, Some(1)).is_null())
    for
      (n, stop, sum, early) in [(4L, 4L, 5, 0), (4L, 3L, 2, 1), (7L, 3L, 2, 1)] {
      m.call_with_context(m.get_func(1).unwrap(), []) |> ignore
      assert_eq(
        m.call_with_context(m.get_func(0).unwrap(), [n, stop])[0].to_int(),
        sum,
      )
      assert_eq(
        m.call_with_context(m.get_func(2).unwrap(), [])[0].to_int(),
        early,
      )
    }
  }
}
