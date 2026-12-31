///|
test "tiny integer callees inline without retaining a call or root boundary" {
  let callee = @milkir.FunctionBuilder("extend")
  callee.add_param(I64) |> ignore // Frontend execution environment.
  let value = callee.add_param(I32)
  callee.add_result(I64)
  callee.return_([callee.sextend(I64, value)])
  let b = @milkir.FunctionBuilder("caller")
  let arg = b.add_param(I32)
  b.add_result(I64)
  b.return_([@wasm_milkir.call_multi(b, 0, [I64], [arg])[0]])
  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { Some({ params: [I32], results: [I64], }) },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = b.get_function()
  for id in function.block_instruction_ids(function.blocks[0]) {
    function
    .instruction_by_id(id)
    .unwrap()
    .add_metadata(SourceLoc("caller.wasm:17"))
    function.instruction_by_id(id).unwrap().add_metadata(SourceByteOffset(71L))
  }
  @optimize.optimize(
    function,
    context,
    scalar_callees=Map([(0, callee.get_function())]),
  )
  |> ignore
  let mut calls = 0
  let mut has_source = false
  let mut has_byte_offset = false
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      if @wasm_milkir.decode_opcode(
          function.instruction_by_id(id).unwrap().opcode,
        )
        is Some(WasmCall(_)) {
        calls += 1
      }
      for metadata in function.instruction_by_id(id).unwrap().metadata {
        if metadata is SourceLoc("caller.wasm:17") {
          has_source = true
        }
        if metadata is SourceByteOffset(71L) {
          has_byte_offset = true
        }
      }
    }
  }
  assert_eq(calls, 0)
  assert_true(has_source)
  assert_true(has_byte_offset)
}

///|
test "integer inlining excludes effectful callees" {
  let callee = @milkir.FunctionBuilder("conversion")
  callee.add_param(I64) |> ignore
  let argument = callee.add_param(I32)
  callee.add_result(I64)
  let symbol = callee.get_function().declare_external_symbol("poll")
  callee.call_symbol(symbol, None, []) |> ignore
  callee.return_([callee.sextend(I64, argument)])
  let b = @milkir.FunctionBuilder("effect_caller")
  let input = b.add_param(I32)
  b.add_result(I64)
  b.return_([@wasm_milkir.call_multi(b, 0, [I64], [input])[0]])
  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { Some({ params: [I32], results: [I64], }) },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = b.get_function()
  @optimize.optimize(
    function,
    context,
    scalar_callees=Map([(0, callee.get_function())]),
  )
  |> ignore
  assert_true(function.print().contains("ext.wasm.call"))
}

///|
test "invalid callee IR is rejected before rewriting the caller" {
  let invalid = @milkir.FunctionBuilder("missing_return")
  let b = @milkir.FunctionBuilder("valid_caller")
  let input = b.add_param(I32)
  b.add_result(I64)
  for _ in 0..<8 {
    let next = b.create_block()
    b.jump(next, [])
    b.switch_to_block(next)
  }
  b.return_([@wasm_milkir.call_multi(b, 0, [I64], [input])[0]])
  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { Some({ params: [I32], results: [I64], }) },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = b.get_function()
  let before = function.print()
  let rejected = try {
    @optimize.optimize(
      function,
      context,
      scalar_callees=Map([(0, invalid.get_function())]),
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  assert_eq(function.print(), before)
}

///|
test "small GC read and constructor callees inline while retaining allocation effects" {
  for construct in [false, true] {
    let callee = @milkir.FunctionBuilder("gc_leaf")
    callee.add_param(I64) |> ignore
    let argument = callee.add_param(if construct { I32 } else { Ref })
    callee.add_result(if construct { Ref } else { I32 })
    callee.return_([
      if construct {
        @wasm_milkir.struct_new(callee, 0, [argument])
      } else {
        @wasm_milkir.struct_get(callee, 0, 0, argument, I32)
      },
    ])
    let b = @milkir.FunctionBuilder("gc_leaf_caller")
    let input = b.add_param(if construct { I32 } else { Ref })
    b.add_result(if construct { Ref } else { I32 })
    b.return_([
      @wasm_milkir.call_multi(b, 0, [if construct { Ref } else { I32 }], [input])[0],
    ])
    let context = @wasm_milkir.WasmValidationContext::new({
      function_contract: fn(_) {
        Some({
          params: [if construct { I32 } else { Ref }],
          results: [if construct { Ref } else { I32 }],
        })
      },
      defined_type_contract: fn(_) {
        Some(
          Struct([{ storage: Value(I32), mutable_: false, defaultable: true, }]),
        )
      },
      table_contract: fn(_) { None },
      tag_contract: fn(_) { None },
      memory_exists: fn(_) { false },
      data_segment_exists: fn(_) { false },
      element_segment_type: fn(_) { None },
    })
    let function = b.get_function()
    @optimize.optimize(
      function,
      context,
      scalar_callees=Map([(0, callee.get_function())]),
    )
    |> ignore
    assert_false(function.print().contains("ext.wasm.call"))
    assert_true(
      function
      .print()
      .contains(if construct { "struct_new" } else { "struct_get" }),
    )
    @wasm_milkir.verify_function_with_context(function, context)
  }
}

///|
test "invalid GC leaf contract is rejected before rewriting its caller" {
  let callee = @milkir.FunctionBuilder("invalid_gc_leaf")
  callee.add_param(I64) |> ignore
  let reference = callee.add_param(Ref)
  callee.add_result(I32)
  callee.return_([@wasm_milkir.struct_get(callee, 0, 1, reference, I32)])
  let caller = @milkir.FunctionBuilder("gc_contract_caller")
  let argument = caller.add_param(Ref)
  caller.add_result(I32)
  caller.return_([@wasm_milkir.call_multi(caller, 0, [I32], [argument])[0]])
  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { Some({ params: [Ref], results: [I32], }) },
    defined_type_contract: fn(_) {
      Some(
        Struct([{ storage: Value(I32), mutable_: false, defaultable: true, }]),
      )
    },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = caller.get_function()
  let before = function.print()
  let rejected = try {
    @optimize.optimize(
      function,
      context,
      scalar_callees=Map([(0, callee.get_function())]),
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  assert_eq(function.print(), before)
}

///|
test "leaf inlining retains entry polls even when its result is unused" {
  let callee = @milkir.FunctionBuilder("polled_leaf")
  callee.add_param(I64) |> ignore
  let input = callee.add_param(I32)
  callee.add_result(I64)
  let poll = @wasm_milkir.encode(SafepointPoll)
  callee.emit_void_ext_inst(poll, [])
  callee.return_([callee.sextend(I64, input)])
  let caller = @milkir.FunctionBuilder("polled_caller")
  caller.add_param(I64) |> ignore
  let value = caller.add_param(I32)
  caller.add_result(I64)
  caller.emit_void_ext_inst(poll, [])
  @wasm_milkir.call_multi(caller, 0, [I64], [value]) |> ignore
  caller.return_([@wasm_milkir.call_multi(caller, 0, [I64], [value])[0]])
  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { Some({ params: [I32], results: [I64], }) },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = caller.get_function()
  @optimize.optimize(
    function,
    context,
    scalar_callees=Map([(0, callee.get_function())]),
  )
  |> ignore
  @wasm_milkir.verify_function_with_context(function, context)
  let mut polls = 0
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let opcode = function.instruction_by_id(id).unwrap().opcode
      assert_false(@wasm_milkir.decode_opcode(opcode) is Some(WasmCall(_)))
      if @wasm_milkir.decode_opcode(opcode) is Some(SafepointPoll) {
        polls += 1
      }
    }
  }
  assert_eq(polls, 3)
}

///|
test "reference inlining guards one exact scalar target and retains the indirect miss" {
  for
    (known, polled, guard_count) in [
      (false, false, 1),
      (true, true, 1),
      (true, true, 2),
      (false, true, 1),
    ] {
    let callee = @milkir.FunctionBuilder("extend")
    callee.add_param(I64) |> ignore
    let input = callee.add_param(I32)
    callee.add_result(I64)
    if polled {
      callee.emit_void_ext_inst(@wasm_milkir.encode(SafepointPoll), [])
    }
    callee.return_([callee.sextend(I64, input)])
    let b = @milkir.FunctionBuilder("guarded")
    b.add_param(I64) |> ignore
    let reference = if known {
      b.emit_inst(
        CallableRef,
        Ext(@wasm_milkir.encode(GetFuncRef(0)), Signature([], [CallableRef])),
        [],
      )
    } else {
      b.add_param(CallableRef)
    }
    let argument = b.add_param(I32)
    b.add_result(I64)
    fn call_ref() -> @milkir.Value {
      b.emit_inst(
        I64,
        Ext(
          @wasm_milkir.encode(CallRef(7)),
          Signature([CallableRef, I32], [I64]),
        ),
        [reference, argument],
      )
    }
    for _ in 1..<guard_count {
      ignore(call_ref())
    }
    b.return_([call_ref()])
    let types = Map([(0, 7)])
    let context = @wasm_milkir.WasmValidationContext::new(
      {
        function_contract: fn(index) {
          if index == 0 {
            Some({ params: [I32], results: [I64], })
          } else {
            None
          }
        },
        defined_type_contract: fn(index) {
          if index == 7 {
            Some(Function({ params: [I32], results: [I64], }))
          } else {
            None
          }
        },
        table_contract: fn(_) { None },
        tag_contract: fn(_) { None },
        memory_exists: fn(_) { false },
        data_segment_exists: fn(_) { false },
        element_segment_type: fn(_) { None },
      },
      function_types=types,
    )
    types[0] = 8
    assert_true(context.function_has_type_index(0, 7))
    let function = b.get_function()
    @optimize.optimize(
      function,
      context,
      scalar_callees=Map([(0, callee.get_function())]),
    )
    |> ignore
    let mut polls = 0
    let mut guards = 0
    let mut misses = 0
    let mut direct = 0
    for block in function.blocks {
      for id in function.block_instruction_ids(block) {
        match
          @wasm_milkir.decode_opcode(
            function.instruction_by_id(id).unwrap().opcode,
          ) {
          Some(SafepointPoll) => polls += 1
          Some(ExecutableFuncRefEq(_)) => guards += 1
          Some(CallRef(_)) => misses += 1
          Some(WasmCall(_)) => direct += 1
          _ => ()
        }
      }
    }
    assert_eq(
      (guards, misses, direct, polls),
      (guard_count, guard_count, 0, if polled { guard_count } else { 0 }),
    )
    @wasm_milkir.verify_function_with_context(function, context)
  }
}

///|
test "is_guarded_reference_candidate distinguishes direct leaves and one-hop adapters" {
  let inner = @milkir.FunctionBuilder("inner")
  inner.add_param(I64) |> ignore
  let inner_arg = inner.add_param(I32)
  inner.add_result(I32)
  inner.return_([inner_arg])
  let inner_fn = inner.get_function()

  let adapter = @milkir.FunctionBuilder("adapter")
  adapter.add_param(I64) |> ignore
  let adapter_arg = adapter.add_param(I32)
  adapter.add_result(I32)
  let forwarded = adapter.emit_inst(
    I32,
    Ext(@wasm_milkir.encode(WasmCall(0)), Signature([I32], [I32])),
    [adapter_arg],
  )
  adapter.return_([forwarded])
  let adapter_fn = adapter.get_function()

  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(index) {
      if index == 0 || index == 1 {
        Some({ params: [I32], results: [I32], })
      } else {
        None
      }
    },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let both = Map([(0, inner_fn), (1, adapter_fn)])
  debug_inspect(
    (
      @optimize.is_guarded_reference_candidate(0, inner_fn, both, context),
      @optimize.is_guarded_reference_candidate(2, inner_fn, both, context),
      @optimize.is_guarded_reference_candidate(
        1,
        adapter_fn,
        both,
        context,
        expand_adapters=false,
      ),
      @optimize.is_guarded_reference_candidate(
        1,
        adapter_fn,
        Map([(1, adapter_fn)]),
        context,
        expand_adapters=true,
      ),
      @optimize.is_guarded_reference_candidate(
        1,
        adapter_fn,
        both,
        context,
        expand_adapters=true,
      ),
    ),
    content="(true, false, false, false, true)",
  )
}

///|
test "structured inlining folds multi-block value helpers, br_table arms, and short counted loops" {
  // Callee 0: multi-block clamp with br_table.
  let clamp = @milkir.FunctionBuilder("clamp_mode")
  clamp.add_param(I64) |> ignore
  let mode = clamp.add_param(I32)
  let x = clamp.add_param(I32)
  clamp.add_result(I32)
  let arm0 = clamp.create_block()
  let arm1 = clamp.create_block()
  let bad = clamp.create_block()
  let hi = clamp.create_block()
  let lo = clamp.create_block()
  let done = clamp.create_block()
  let out = clamp.add_block_param(done, I32)
  clamp.br_table(mode, [arm0, arm1], bad)
  clamp.switch_to_block(arm0)
  clamp.branch(clamp.icmp_sgt(x, clamp.iconst_i32(100)), hi, [], lo, [])
  clamp.switch_to_block(hi)
  clamp.jump(done, [clamp.iconst_i32(100)])
  clamp.switch_to_block(lo)
  clamp.jump(done, [x])
  clamp.switch_to_block(arm1)
  clamp.return_([clamp.iadd(x, clamp.iconst_i32(7))])
  clamp.switch_to_block(bad)
  clamp.return_([clamp.iconst_i32(-1)])
  clamp.switch_to_block(done)
  clamp.return_([out])

  // Callee 1: 1-block forwarding wrapper `wrap(x) = clamp_mode(0, x)`.
  let wrap = @milkir.FunctionBuilder("wrap_mode0")
  wrap.add_param(I64) |> ignore
  let wx = wrap.add_param(I32)
  wrap.add_result(I32)
  wrap.return_([
    @wasm_milkir.call_multi(wrap, 0, [I32], [wrap.iconst_i32(0), wx])[0],
  ])

  // Callee 2: short single-loop sum `0 + 1 + ... + (n - 1)` with an unreachable continuation block.
  let sum_loop = @milkir.FunctionBuilder("sum_until")
  sum_loop.add_param(I64) |> ignore
  let limit = sum_loop.add_param(I32)
  sum_loop.add_result(I32)
  let header = sum_loop.create_block()
  let idx = sum_loop.add_block_param(header, I32)
  let acc = sum_loop.add_block_param(header, I32)
  let body = sum_loop.create_block()
  let exit = sum_loop.create_block()
  let dead = sum_loop.create_block()
  sum_loop.jump(header, [sum_loop.iconst_i32(0), sum_loop.iconst_i32(0)])
  sum_loop.switch_to_block(header)
  sum_loop.branch(sum_loop.icmp_uge(idx, limit), exit, [], body, [])
  sum_loop.switch_to_block(dead)
  sum_loop.trap(Unreachable, message="unreachable loop continuation")
  sum_loop.switch_to_block(body)
  sum_loop.jump(header, [
    sum_loop.iadd(idx, sum_loop.iconst_i32(1)),
    sum_loop.iadd(acc, idx),
  ])
  sum_loop.switch_to_block(exit)
  sum_loop.return_([acc])

  let caller = @milkir.FunctionBuilder("caller")
  caller.add_param(I64) |> ignore
  caller.add_result(I32)
  let a = @wasm_milkir.call_multi(caller, 1, [I32], [caller.iconst_i32(250)])[0]
  let b = @wasm_milkir.call_multi(caller, 2, [I32], [caller.iconst_i32(5)])[0]
  caller.return_([caller.iadd(a, b)])

  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(index) {
      match index {
        0 => Some({ params: [I32, I32], results: [I32], })
        1 | 2 => Some({ params: [I32], results: [I32], })
        _ => None
      }
    },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let function = caller.get_function()
  @optimize.optimize(
    function,
    context,
    scalar_callees=Map([
      (0, clamp.get_function()),
      (1, wrap.get_function()),
      (2, sum_loop.get_function()),
    ]),
  )
  |> ignore
  @wasm_milkir.verify_function_with_context(function, context)
  let printed = function.print()
  inspect(printed.contains("ext.wasm.call"), content="false")
  inspect(printed.contains("br_table"), content="false")
  inspect(printed.contains("unreachable loop continuation"), content="false")
  inspect(
    printed.contains("iconst 100") || printed.contains("iconst 110"),
    content="true",
  )
}

///|
test "direct wrapper chain only collapses when its terminal target is non-trapping" {
  let pure_leaf = @milkir.FunctionBuilder("pure_add")
  pure_leaf.add_param(I64) |> ignore
  let px = pure_leaf.add_param(I32)
  pure_leaf.add_result(I32)
  pure_leaf.return_([pure_leaf.iadd(px, pure_leaf.iconst_i32(5))])

  let pure_wrap = @milkir.FunctionBuilder("pure_wrap")
  pure_wrap.add_param(I64) |> ignore
  let wx = pure_wrap.add_param(I32)
  pure_wrap.add_result(I32)
  pure_wrap.return_([@wasm_milkir.call_multi(pure_wrap, 0, [I32], [wx])[0]])

  let div_leaf = @milkir.FunctionBuilder("trapping_div")
  div_leaf.add_param(I64) |> ignore
  let dx = div_leaf.add_param(I32)
  div_leaf.add_result(I32)
  div_leaf.return_([div_leaf.sdiv(dx, div_leaf.iconst_i32(3))])

  let div_wrap = @milkir.FunctionBuilder("div_wrap")
  div_wrap.add_param(I64) |> ignore
  let dwx = div_wrap.add_param(I32)
  div_wrap.add_result(I32)
  div_wrap.return_([@wasm_milkir.call_multi(div_wrap, 2, [I32], [dwx])[0]])

  let caller = @milkir.FunctionBuilder("wrapper_caller")
  caller.add_param(I64) |> ignore
  let arg = caller.add_param(I32)
  caller.add_result(I32)
  let r1 = @wasm_milkir.call_multi(caller, 1, [I32], [arg])[0]
  let r2 = @wasm_milkir.call_multi(caller, 3, [I32], [arg])[0]
  caller.return_([caller.iadd(r1, r2)])

  let context = @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(index) {
      if index >= 0 && index <= 3 {
        Some({ params: [I32], results: [I32], })
      } else {
        None
      }
    },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
  let fn_ir = caller.get_function()
  @optimize.optimize(
    fn_ir,
    context,
    scalar_callees=Map([
      (0, pure_leaf.get_function()),
      (1, pure_wrap.get_function()),
      (2, div_leaf.get_function()),
      (3, div_wrap.get_function()),
    ]),
  )
  |> ignore
  @wasm_milkir.verify_function_with_context(fn_ir, context)
  let printed = fn_ir.print()
  // `pure_wrap -> pure_add` collapses completely; `div_wrap` retains its frame.
  inspect(printed.contains("ext.wasm.call [1]"), content="false")
  inspect(printed.contains("ext.wasm.call [0]"), content="false")
  inspect(printed.contains("ext.wasm.call [3]"), content="true")
}

///|
test "void multi-block store helpers inline, uninlined structured sites keep wrapper frames, and unreachable caller blocks stay valid" {
  // Callee 0: 3-block void conditional 128-bit store helper (`cost > 20`).
  let store128 = @milkir.FunctionBuilder("shift_store128")
  let env0 = store128.add_param(I64)
  let dst = store128.add_param(I32)
  let lo = store128.add_param(I64)
  let hi = store128.add_param(I64)
  let sh = store128.add_param(I32)
  let gv0 = store128
    .get_function()
    .declare_global_value(
      ContextField(ContextField("wasm", 0, [0], Ptr), Stable, Heap(0)),
    )
  let zero_branch = store128.create_block()
  let shift_branch = store128.create_block()
  let write_join = store128.create_block()
  let out_lo = store128.add_block_param(write_join, I64)
  let out_hi = store128.add_block_param(write_join, I64)
  store128.branch(
    store128.icmp_eq(sh, store128.iconst_i32(0)),
    zero_branch,
    [],
    shift_branch,
    [],
  )
  store128.switch_to_block(zero_branch)
  store128.jump(write_join, [lo, hi])
  store128.switch_to_block(shift_branch)
  let sh64 = store128.uextend(I64, store128.band(sh, store128.iconst_i32(63)))
  let inv64 = store128.uextend(
    I64,
    store128.band(
      store128.isub(store128.iconst_i32(64), sh),
      store128.iconst_i32(63),
    ),
  )
  let s_hi = store128.bor(store128.ishl(hi, sh64), store128.ushr(lo, inv64))
  let s_lo = store128.ishl(lo, sh64)
  store128.jump(write_join, [s_lo, s_hi])
  store128.switch_to_block(write_join)
  let heap_ptr = store128.emit_inst(Ptr, GlobalValue(gv0), [env0])
  let addr = store128.iadd(
    store128.bitcast(I64, heap_ptr),
    store128.uextend(I64, dst),
  )
  store128.emit_void_inst(Memory(StoreAt(I64, 0L)), [addr, out_lo])
  store128.emit_void_inst(Memory(StoreAt(I64, 8L)), [addr, out_hi])
  store128.return_([])

  // Callee 1: wrapper forwarding dynamic `sh` (no constant arg!).
  let dyn_wrap = @milkir.FunctionBuilder("dyn_shift_wrap")
  dyn_wrap.add_param(I64) |> ignore
  let wp = dyn_wrap.add_param(I32)
  let wlo = dyn_wrap.add_param(I64)
  let whi = dyn_wrap.add_param(I64)
  let wsh = dyn_wrap.add_param(I32)
  @wasm_milkir.call_multi(dyn_wrap, 0, [], [wp, wlo, whi, wsh]) |> ignore
  dyn_wrap.return_([])

  // Caller has:
  // - a constant-shift call to `store128` (must inline and fold branch!),
  // - a dynamic non-loop call to `dyn_wrap` (`cost > 20 && !has_const`, so it is
  //   skipped and MUST keep `ext.wasm.call [1]` rather than erasing `dyn_wrap`),
  // - an unreachable block calling `store128` (must not break dominance!).
  let caller = @milkir.FunctionBuilder("caller")
  caller.add_param(I64) |> ignore
  let p = caller.add_param(I32)
  let x = caller.add_param(I64)
  let y = caller.add_param(I64)
  let dynamic_sh = caller.add_param(I32)
  let dead_block = caller.create_block()
  @wasm_milkir.call_multi(caller, 0, [], [p, x, y, caller.iconst_i32(8)])
  |> ignore
  @wasm_milkir.call_multi(caller, 1, [], [p, x, y, dynamic_sh]) |> ignore
  caller.return_([])
  caller.switch_to_block(dead_block)
  let dead_val = caller.iadd(p, caller.iconst_i32(16))
  @wasm_milkir.call_multi(caller, 0, [], [dead_val, x, y, caller.iconst_i32(4)])
  |> ignore
  caller.return_([])

  let context = @wasm_milkir.WasmValidationContext::new(
    {
      function_contract: fn(index) {
        match index {
          0 | 1 => Some({ params: [I32, I64, I64, I32], results: [], })
          _ => None
        }
      },
      defined_type_contract: fn(_) { None },
      table_contract: fn(_) { None },
      tag_contract: fn(_) { None },
      memory_exists: fn(idx) { idx == 0 },
      data_segment_exists: fn(_) { false },
      element_segment_type: fn(_) { None },
    },
    single_unshared_memory=true,
  )
  let fn_ir = caller.get_function()
  @optimize.optimize(
    fn_ir,
    context,
    scalar_callees=Map([
      (0, store128.get_function()),
      (1, dyn_wrap.get_function()),
    ]),
  )
  |> ignore
  @wasm_milkir.verify_function_with_context(fn_ir, context)
  let printed = fn_ir.print()
  // Constant call to `0` inlined into `store.i64`, while uninlined dynamic call
  // keeps wrapper `ext.wasm.call [1]` instead of rewriting to `ext.wasm.call [0]`.
  inspect(printed.contains("store.i64"), content="true")
  inspect(printed.contains("ext.wasm.call [0]"), content="false")
  inspect(printed.contains("ext.wasm.call [1]"), content="true")
}
