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
    let result = b.emit_inst(
      I64,
      Ext(@wasm_milkir.encode(CallRef(7)), Signature([CallableRef, I32], [I64])),
      [reference, argument],
    )
    b.return_([result])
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
      (guard_count, 1, 0, if polled { 1 } else { 0 }),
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
