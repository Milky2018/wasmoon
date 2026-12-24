///|
test "scalar callee templates use linked local indices and preserve entry polls" {
  let module_ = @types.Module::simple(
    [I32],
    [I64],
    [LocalGet(0), I64ExtendI32S],
    "extend",
  )
  module_.imports.push({ mod_name: "host", name: "imported", desc: Func(0), })
  for polling in [false, true] {
    let context = @frontend.translation_context_from_module(
      module_,
      { ..native_test_env(), cancellation_safepoints: polling, },
      func_base=10,
      import_remap=[100],
    )
    let templates = @frontend.scalar_callees(context, module_)
    assert_eq(templates.length(), 1)
    assert_false(templates.contains(100))
    let template = templates[11]
    @wasm_milkir.verify_function(template)
    assert_eq(template.blocks.length(), 1)
    let mut polls = 0
    for block in template.blocks {
      for id in template.block_instruction_ids(block) {
        if @wasm_milkir.decode_opcode(
            template.instruction_by_id(id).unwrap().opcode,
          )
          is Some(SafepointPoll) {
          polls += 1
        }
      }
    }
    assert_eq(polls, if polling { 1 } else { 0 })
  }
}

///|
test "scalar callee candidates admit bounded multi-block, short-loop, and wrapper bodies while rejecting memory grow and nested loops" {
  let module_ = @types.Module::simple(
    [I32],
    [I32],
    [
      Block(Value(I32), [
        I32Const(0),
        LocalGet(0),
        I32Const(0),
        I32LtS,
        BrIf(0),
        Drop,
        LocalGet(0),
        I32Const(255),
        I32GtS,
        If(Value(I32), [I32Const(255)], [LocalGet(0)]),
      ]),
    ],
    "clamp",
  )
  // func 1: short single-loop scalar body
  module_.funcs.push(0)
  module_.codes.push({
    locals: [I32, I32],
    body: [
      Block(Empty, [
        Loop(Empty, [
          LocalGet(1),
          LocalGet(0),
          I32GeU,
          BrIf(1),
          LocalGet(2),
          LocalGet(1),
          I32Add,
          LocalSet(2),
          LocalGet(1),
          I32Const(1),
          I32Add,
          LocalSet(1),
          Br(0),
        ]),
      ]),
      LocalGet(2),
    ],
  })
  // func 2: 1-call local forwarding wrapper
  module_.funcs.push(0)
  module_.codes.push({
    locals: [],
    body: [LocalGet(0), I32Const(1), I32Add, Call(0)],
  })
  // func 3: memory.grow is excluded
  module_.funcs.push(0)
  module_.codes.push({ locals: [], body: [LocalGet(0), MemoryGrow(0)], })
  // func 4: nested loops are excluded
  module_.funcs.push(0)
  module_.codes.push({
    locals: [],
    body: [Loop(Empty, [Loop(Empty, [Br(1)])]), LocalGet(0)],
  })
  inspect(@frontend.scalar_callee_candidate(module_, 0), content="true")
  inspect(@frontend.scalar_callee_candidate(module_, 1), content="true")
  inspect(@frontend.scalar_callee_candidate(module_, 2), content="true")
  inspect(@frontend.scalar_callee_candidate(module_, 3), content="false")
  inspect(@frontend.scalar_callee_candidate(module_, 4), content="false")
}
