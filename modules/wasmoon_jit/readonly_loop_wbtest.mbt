///|
fn optimized_readonly_loop(
  wat : String,
  polls~ : Bool = false,
  tuned~ : Bool = false,
) -> @milkir.Function raise {
  let m = @core_wat.parse(wat)
  let ctx = @wasm_frontend.translation_context_from_module(
    m,
    wasm_frontend_embedding_environment(
      cancellation_safepoints=polls,
      context_shape=context_shape(m),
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
  f
}

///|
test "read-only loop versioning uses loop characteristics in both modes" {
  for
    (memory, before, in_loop, limit, polls, versioned) in [
      ("1", "", "", "local.get $n", false, true),
      (
        "1", "", "local.get $sum local.get $i i32.load8_u i32.add local.set $sum",
        "local.get $n", false, true,
      ),
      (
        "1", "", "local.get $sum local.get $i i32.load16_u offset=8 i32.add local.set $sum",
        "local.get $n", false, true,
      ),
      ("1", "", "", "i32.const 64", false, true),
      ("1", "", "", "i32.const 1", false, false),
      ("1", "", "", "i32.const 0", false, false),
      (
        "1", "local.get $n i32.const 0 i32.gt_s local.tee $n local.get $sum i32.add local.set $sum",
        "", "local.get $n", false, false,
      ),
      (
        "1", "local.get $n f32.convert_i32_s f32.const 0 f32.gt local.tee $n local.get $sum i32.add local.set $sum",
        "", "local.get $n", false, false,
      ),
      ("1", "", "", "local.get $n", true, false),
      ("1 1 shared", "", "", "local.get $n", false, false),
      (
        "1", "i32.const 0 i32.const 2 i32.store", "", "local.get $n", false, false,
      ),
      (
        "1", "", "i32.const 4 i32.const 2 i32.store", "local.get $n", false, false,
      ),
    ] {
    let wat = @native_test_support.readonly_loop_wat(
      memory,
      before,
      in_loop,
      limit~,
    )
    for tuned in [false, true] {
      let f = optimized_readonly_loop(wat, polls~, tuned~)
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
test "a three-iteration fast path expands narrow reads" {
  let wat = @native_test_support.readonly_loop_wat(
    "1",
    "",
    "local.get $sum local.get $i i32.load8_u i32.add local.set $sum",
    limit="i32.const 3",
  )
  let f = optimized_readonly_loop(wat)
  let loops = @milkir.CFG::build(f).find_loops()
  assert_eq(loops.length(), 1)
  let mut fast_reads = 0
  for block in f.blocks {
    if !loops[0].contains(block.id) {
      for id in block.instruction_ids() {
        if f.instruction_by_id(id).unwrap().opcode
          is Memory(LoadNarrow(_, _, _) | LoadNarrowAt(_, _, _, _)) {
          fast_reads += 1
        }
      }
    }
  }
  assert_eq(fast_reads, 3)
}
