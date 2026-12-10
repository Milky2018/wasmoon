///|
fn readonly_loop_wat(
  memory : String,
  before : String,
  in_loop : String,
  limit~ : String = "local.get $n",
) -> String {
  let wat =
    $|(module (memory \{memory})
    $| (func (export "run") (param $n i32) (result i32) (local $i i32) (local $sum i32)
    $|   i32.const 0 i32.load i32.const 4 i32.load i32.sub local.set $sum
    $|   \{before}
    $|   loop $again
    $|     local.get $i \{limit} i32.lt_s if
    $|       \{in_loop}
    $|       local.get $i i32.const 0 i32.load i32.const 1 i32.sub i32.le_s if else unreachable end
    $|       local.get $i i32.const 0 i32.ge_s if else unreachable end
    $|       local.get $i i32.const 4 i32.load i32.const 1 i32.sub i32.le_s if else unreachable end
    $|       local.get $i i32.const 0 i32.ge_s if else unreachable end
    $|       local.get $sum local.get $i i32.add local.set $sum
    $|       local.get $i i32.const 1 i32.add local.set $i br $again
    $|     end
    $|   end local.get $sum)
    $| (func (export "setup") (param $a i32) (param $b i32)
    $|   i32.const 0 local.get $a i32.store i32.const 4 local.get $b i32.store))
  wat
}

///|
test "read-only loop versioning uses loop characteristics in both modes" {
  for
    (memory, before, in_loop, limit, polls, versioned) in [
      ("1", "", "", "local.get $n", false, true),
      ("1", "", "", "i32.const 64", false, true),
      ("1", "", "", "i32.const 1", false, false),
      ("1", "", "", "i32.const 0", false, false),
      ("1", "", "", "local.get $n", true, false),
      ("1 1 shared", "", "", "local.get $n", false, false),
      (
        "1", "i32.const 0 i32.const 2 i32.store", "", "local.get $n", false, false,
      ),
      (
        "1", "", "i32.const 4 i32.const 2 i32.store", "local.get $n", false, false,
      ),
    ] {
    let m = @core_wat.parse(readonly_loop_wat(memory, before, in_loop, limit~))
    let ctx = @wasm_frontend.translation_context_from_module(
      m,
      @wasmoon.wasm_frontend_embedding_environment(
        cancellation_safepoints=polls,
        context_shape=@wasmoon_jit.context_shape(m),
      ),
    )
    for tuned in [false, true] {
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
      let loops = @milkir.CFG::build(f).find_loops()
      assert_eq(
        loops.length() > 1,
        versioned,
        msg="memory=\{memory}, limit=\{limit}, tuned=\{tuned}, polls=\{polls}",
      )
      if versioned {
        let branches = loops.map(loop_ => {
          f.blocks
          .filter(b => {
            loop_.contains(b.id) &&
            b.terminator
            is Some(Brnz(_, _, _) | Brz(_, _, _) | Branch(_, _, _, _, _))
          })
          .length()
        })
        assert_true(branches.contains(1))
        assert_true(branches.any(n => n > 1))
      }
    }
  }
}

///|
test "versioned loops preserve live-out sums and the first failing check" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(readonly_loop_wat("1", "", "")),
  )
  let (_, sources) = @parser.parse_module_with_sources(bytes)
  let traps = sources[0].filter(s => bytes[s.byte_offset] == b'\x00')
  assert_eq(traps.length(), 4)
  let m = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(
      compile_module(bytes, opt_level=2, formbt=false),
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
