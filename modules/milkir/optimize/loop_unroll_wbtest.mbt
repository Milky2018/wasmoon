///|
priv struct CanonicalI32LoopFixture {
  func : @milkir.Function
  preheader : @milkir.Block
  header : @milkir.Block
  body : @milkir.Block
  latch : @milkir.Block
  exit : @milkir.Block
  induction : @milkir.Value
  step : @milkir.Value
}

///|
priv struct CarriedEffectLoopFixture {
  func : @milkir.Function
  preheader : @milkir.Block
  header : @milkir.Block
  latch : @milkir.Block
}

///|
priv struct CountedLoopFixture {
  func : @milkir.Function
}

///|
priv enum TestBranchPolarity {
  ContinueOnTrue
  ContinueOnFalseWithBrz
}

///|
fn make_canonical_i32_loop(
  initial : Int32,
  bound_value : Int32,
  step_value : Int32,
) -> CanonicalI32LoopFixture {
  let builder = @milkir.FunctionBuilder("canonical_i32_loop")
  let preheader = builder.current_block()
  let initial_value = builder.iconst_i32(initial)
  let bound = builder.iconst_i32(bound_value)
  let step = builder.iconst_i32(step_value)
  let one = builder.iconst_i32(1)
  let header = builder.create_block()
  let body = builder.create_block()
  let latch = builder.create_block()
  let exit = builder.create_block()
  builder.jump(header, [initial_value])
  let induction = builder.add_block_param(header, I32)
  builder.switch_to_block(header)
  let condition = builder.icmp_slt(induction, bound)
  builder.brnz(condition, body, exit)
  builder.switch_to_block(body)
  let incremented = builder.iadd(induction, one)
  builder.imul(incremented, one) |> ignore
  builder.jump(latch, [])
  builder.switch_to_block(latch)
  let next = builder.iadd(induction, step)
  builder.jump(header, [next])
  builder.switch_to_block(exit)
  builder.return_([])
  {
    func: builder.get_function(),
    preheader,
    header,
    body,
    latch,
    exit,
    induction,
    step,
  }
}

///|
fn make_carried_effect_loop(bound_value : Int32) -> CarriedEffectLoopFixture {
  let builder = @milkir.FunctionBuilder("carried_effect_loop")
  let address = builder.add_param(Ptr)
  let preheader = builder.current_block()
  let initial = builder.iconst_i32(0)
  let bound = builder.iconst_i32(bound_value)
  let step = builder.iconst_i32(1)
  let initial_accumulator = builder.iconst_i32(10)
  let offset = builder.iconst_i64(0L)
  let header = builder.create_block()
  let body = builder.create_block()
  let latch = builder.create_block()
  let exit = builder.create_block()
  builder.jump(header, [initial, initial_accumulator])
  let induction = builder.add_block_param(header, I32)
  let accumulator = builder.add_block_param(header, I32)
  builder.switch_to_block(header)
  let condition = builder.icmp_slt(induction, bound)
  builder.brnz(condition, body, exit)
  builder.switch_to_block(body)
  let func = builder.get_function()
  let pair_symbol = func.declare_external_symbol("effect_pair")
  let effect_symbol = func.declare_external_symbol("effect_sink")
  let first = func.new_value(I32)
  let second = func.new_value(I32)
  let call = func.new_inst(
    Call(Direct(pair_symbol, Signature([], [I32, I32]))),
    [],
    [first, second],
  )
  call.add_metadata(Comment("effect order"))
  body.append_inst(call)
  let pair_sum = func.new_value(I32)
  body.append_inst(
    func.new_inst(Scalar(IntBinary(Add)), [first, second], [pair_sum]),
  )
  let loaded = func.new_value(I32)
  body.append_inst(
    func.new_inst(Memory(Load(I32)), [address, offset], [loaded]),
  )
  let accumulated = func.new_value(I32)
  body.append_inst(
    func.new_inst(Scalar(IntBinary(Add)), [accumulator, pair_sum], [accumulated]),
  )
  let next_accumulator = func.new_value(I32)
  body.append_inst(
    func.new_inst(Scalar(IntBinary(Add)), [accumulated, loaded], [
      next_accumulator,
    ]),
  )
  body.append_inst(
    func.new_inst(Memory(Store(I32)), [address, next_accumulator, offset], []),
  )
  body.append_inst(
    func.new_inst(
      Call(Direct(effect_symbol, Signature([I32], []))),
      [next_accumulator],
      [],
    ),
  )
  builder.jump(latch, [])
  builder.switch_to_block(latch)
  let next_induction = builder.iadd(induction, step)
  builder.jump(header, [next_induction, next_accumulator])
  builder.switch_to_block(exit)
  builder.return_([])
  { func, preheader, header, latch, }
}

///|
fn make_counted_loop(
  ty : @milkir.Type,
  initial_raw : Int64,
  bound_raw : Int64,
  step_raw : Int64,
  cc : @milkir.IntCC,
  update_opcode : @milkir.Opcode,
  reversed_operands : Bool,
  polarity : TestBranchPolarity,
) -> CountedLoopFixture {
  let builder = @milkir.FunctionBuilder("counted_loop")
  let initial = builder.emit_inst(ty, Scalar(IntConst(initial_raw)), [])
  let bound = builder.emit_inst(ty, Scalar(IntConst(bound_raw)), [])
  let step = builder.emit_inst(ty, Scalar(IntConst(step_raw)), [])
  let header = builder.create_block()
  let body = builder.create_block()
  let latch = builder.create_block()
  let exit = builder.create_block()
  builder.jump(header, [initial])
  let induction = builder.add_block_param(header, ty)
  builder.switch_to_block(header)
  let condition = if reversed_operands {
    builder.icmp(cc, bound, induction)
  } else {
    builder.icmp(cc, induction, bound)
  }
  match polarity {
    ContinueOnTrue => builder.brnz(condition, body, exit)
    ContinueOnFalseWithBrz =>
      builder.current_block().set_terminator(Brz(condition, body.id, exit.id))
  }
  builder.switch_to_block(body)
  builder.emit_inst(ty, Scalar(Copy), [induction]) |> ignore
  builder.jump(latch, [])
  builder.switch_to_block(latch)
  let next = builder.emit_inst(ty, update_opcode, [induction, step])
  builder.jump(header, [next])
  builder.switch_to_block(exit)
  builder.return_([])
  { func: builder.get_function(), }
}

///|
fn require_counted_loop_plan(func : @milkir.Function) -> CountedLoopPlan raise {
  let analysis = FunctionAnalysis::build(func)
  let loops = analysis.natural_loops()
  if loops.length() != 1 {
    fail("expected exactly one loop")
  }
  match
    analyze_counted_loop(func, analysis, loops[0], MAX_FACTOR_TWO_TRIP_COUNT) {
    Apply(plan) => plan
    Skip(reason) => fail("expected an unroll plan, got: \{reason}")
  }
}

///|
fn require_counted_trip_count(
  func : @milkir.Function,
  expected : Int32,
) -> Unit raise {
  let plan = require_counted_loop_plan(func)
  if plan.trip_count != expected {
    fail("unexpected counted-loop trip count")
  }
}

///|
fn require_unroll_skip_without_mutation(func : @milkir.Function) -> Unit raise {
  let before = func.print()
  let result = unroll_counted_loops(func)
  if result.changed {
    fail("unsupported loop was transformed")
  }
  if func.print() != before {
    fail("unsupported loop was mutated")
  }
  func.verify()
}

///|
fn evaluate_canonical_instructions(
  instructions : Array[@milkir.Inst],
  values : @hashmap.HashMap[Int32, Int64],
) -> Int32 raise {
  let mut body_executions = 0
  for inst in instructions {
    match inst.opcode {
      Scalar(IntConst(value)) => values.set(inst.results[0].id, value)
      Scalar(IntBinary(Add)) => {
        let lhs = values.get(inst.operands[0].id).unwrap()
        let rhs = values.get(inst.operands[1].id).unwrap()
        values.set(inst.results[0].id, lhs + rhs)
      }
      Scalar(IntBinary(Mul)) => {
        let lhs = values.get(inst.operands[0].id).unwrap()
        let rhs = values.get(inst.operands[1].id).unwrap()
        values.set(inst.results[0].id, lhs * rhs)
        body_executions = body_executions + 1
      }
      _ => fail("unexpected opcode in canonical loop evaluator")
    }
  }
  body_executions
}

///|
fn evaluate_canonical_i32_loop(
  fixture : CanonicalI32LoopFixture,
) -> (Int64, Int32) raise {
  let values : @hashmap.HashMap[Int32, Int64] = HashMap([])
  let mut body_executions = evaluate_canonical_instructions(
    test_block_instructions(fixture.func, fixture.preheader),
    values,
  )
  let bound_value = values
    .get(
      test_block_instructions(fixture.func, fixture.header)[0].operands[1].id,
    )
    .unwrap()
  let mut induction = match fixture.preheader.terminator {
    Some(Jump(_, args)) => values.get(args[0].id).unwrap()
    _ => fail("expected preheader jump")
  }
  let mut iterations = 0
  while induction < bound_value {
    values.set(fixture.induction.id, induction)
    body_executions = body_executions +
      evaluate_canonical_instructions(
        test_block_instructions(fixture.func, fixture.body),
        values,
      )
    body_executions = body_executions +
      evaluate_canonical_instructions(
        test_block_instructions(fixture.func, fixture.latch),
        values,
      )
    induction = match fixture.latch.terminator {
      Some(Jump(_, args)) => values.get(args[0].id).unwrap()
      _ => fail("expected latch jump")
    }
    iterations = iterations + 1
    if iterations > 1000 {
      fail("canonical loop evaluator did not terminate")
    }
  }
  (induction, body_executions)
}

///|
test "full-unroll analysis counts canonical I32 trips from zero through the bound" {
  for expected in 0..<(MAX_FULL_UNROLL_TRIP_COUNT + 1) {
    let fixture = make_canonical_i32_loop(0, expected, 1)
    let plan = require_counted_loop_plan(fixture.func)
    if plan.trip_count != expected {
      fail("expected \{expected} trips, got \{plan.trip_count}")
    }
  }
}

///|
test "full unrolling clones dependent pure instructions with fresh ids" {
  let fixture = make_canonical_i32_loop(0, 3, 1)
  let original_preheader_insts = fixture.preheader.instruction_count()
  let first_fresh_value = fixture.func.next_value_id
  let first_fresh_inst = fixture.func.next_inst_id
  let result = unroll_counted_loops(fixture.func)
  inspect(result.changed, content="true")
  let preheader_instructions = test_block_instructions(
    fixture.func,
    fixture.preheader,
  )
  let cloned = preheader_instructions[original_preheader_insts:]
  inspect(cloned.length(), content="9")
  let mut current_induction = preheader_instructions[0].results[0]
  for iteration in 0..<3 {
    let body_add = cloned[iteration * 3]
    let body_mul = cloned[iteration * 3 + 1]
    let latch_add = cloned[iteration * 3 + 2]
    if body_add.id < first_fresh_inst ||
      body_mul.id < first_fresh_inst ||
      latch_add.id < first_fresh_inst {
      fail("cloned instruction reused an existing id")
    }
    if body_add.results[0].id < first_fresh_value ||
      body_mul.results[0].id < first_fresh_value ||
      latch_add.results[0].id < first_fresh_value {
      fail("cloned instruction reused an existing value id")
    }
    if body_add.operands[0] != current_induction {
      fail("body induction dependency was not rewritten")
    }
    if body_mul.operands[0] != body_add.results[0] {
      fail("intra-iteration dependency was not rewritten")
    }
    if latch_add.operands[0] != current_induction {
      fail("latch induction dependency was not rewritten")
    }
    current_induction = latch_add.results[0]
  }
  match fixture.preheader.terminator {
    Some(Jump(target, args)) => {
      inspect(target, content="1")
      inspect(args.length(), content="1")
      if args[0] != current_induction {
        fail("preheader did not forward the final induction value")
      }
    }
    _ => fail("expected preheader jump")
  }
  fixture.func.verify()
}

///|
test "counted loops preserve direct branch arguments on the exit edge" {
  let builder = @milkir.FunctionBuilder("branch_exit_arguments")
  builder.add_result(I32)
  let initial = builder.iconst_i32(0)
  let bound = builder.iconst_i32(3)
  let step = builder.iconst_i32(1)
  let header = builder.create_block()
  let body = builder.create_block()
  let exit = builder.create_block()
  builder.jump(header, [initial])
  let induction = builder.add_block_param(header, I32)
  let exit_value = builder.add_block_param(exit, I32)
  builder.switch_to_block(header)
  let condition = builder.icmp_slt(induction, bound)
  builder.branch(condition, body, [], exit, [induction])
  builder.switch_to_block(body)
  let next = builder.iadd(induction, step)
  builder.jump(header, [next])
  builder.switch_to_block(exit)
  builder.return_([exit_value])
  let func = builder.get_function()

  inspect(unroll_counted_loops(func).changed, content="true")
  guard header.terminator is Some(Jump(target, [value])) else {
    fail("the final header must jump directly to the exit")
  }
  assert_eq(target, exit.id)
  assert_eq(value, induction)
  assert_false(func.blocks.any(block => block.id == body.id))
  func.verify()
}

///|
test "full unrolling preserves carried values, multi-results, and effect order" {
  let fixture = make_carried_effect_loop(2)
  let original_preheader_insts = fixture.preheader.instruction_count()
  let first_fresh_value = fixture.func.next_value_id
  let first_fresh_inst = fixture.func.next_inst_id
  let result = unroll_counted_loops(fixture.func)
  inspect(result.changed, content="true")
  let preheader_instructions = test_block_instructions(
    fixture.func,
    fixture.preheader,
  )
  let cloned = preheader_instructions[original_preheader_insts:]
  inspect(cloned.length(), content="16")
  let mut current_induction = preheader_instructions[0].results[0]
  let mut current_accumulator = preheader_instructions[3].results[0]
  for iteration in 0..<2 {
    let base = iteration * 8
    let call = cloned[base]
    let pair_sum = cloned[base + 1]
    let load = cloned[base + 2]
    let accumulated = cloned[base + 3]
    let next_accumulator = cloned[base + 4]
    let store = cloned[base + 5]
    let effect = cloned[base + 6]
    let next_induction = cloned[base + 7]
    if !(call.opcode is Call(_)) ||
      pair_sum.opcode != Scalar(IntBinary(Add)) ||
      load.opcode != Memory(Load(I32)) ||
      accumulated.opcode != Scalar(IntBinary(Add)) ||
      next_accumulator.opcode != Scalar(IntBinary(Add)) ||
      store.opcode != Memory(Store(I32)) ||
      !(effect.opcode is Call(_)) ||
      next_induction.opcode != Scalar(IntBinary(Add)) {
      fail("effectful instruction order changed")
    }
    if call.id < first_fresh_inst || call.results.length() != 2 {
      fail("multi-result call was not freshly cloned")
    }
    for value in call.results {
      if value.id < first_fresh_value {
        fail("multi-result call reused an existing value id")
      }
    }
    if pair_sum.operands[0] != call.results[0] ||
      pair_sum.operands[1] != call.results[1] {
      fail("multi-result dependencies were not remapped")
    }
    if accumulated.operands[0] != current_accumulator ||
      accumulated.operands[1] != pair_sum.results[0] ||
      next_accumulator.operands[0] != accumulated.results[0] ||
      next_accumulator.operands[1] != load.results[0] {
      fail("carried accumulator dependencies were not remapped")
    }
    if store.operands[1] != next_accumulator.results[0] ||
      effect.operands[0] != next_accumulator.results[0] {
      fail("effect operands were not remapped")
    }
    if next_induction.operands[0] != current_induction {
      fail("carried induction dependency was not remapped")
    }
    if call.metadata != [Comment("effect order")] {
      fail("instruction metadata was not preserved")
    }
    current_induction = next_induction.results[0]
    current_accumulator = next_accumulator.results[0]
  }
  match fixture.preheader.terminator {
    Some(Jump(target, args)) =>
      if target != fixture.header.id ||
        args.length() != 2 ||
        args[0] != current_induction ||
        args[1] != current_accumulator {
        fail("final carried state was not forwarded to the header")
      }
    _ => fail("expected preheader jump")
  }
  fixture.func.verify()
}

///|
test "full unrolling rejects an unmappable carried edge without mutation" {
  let fixture = make_carried_effect_loop(2)
  let next_induction = test_block_instructions(fixture.func, fixture.latch)[0].results[0]
  let header_condition = test_block_instructions(fixture.func, fixture.header)[0].results[0]
  fixture.latch.set_terminator(
    Jump(fixture.header.id, [next_induction, header_condition]),
  )
  require_unroll_skip_without_mutation(fixture.func)
}

///|
test "factor-two unrolling composes two transitions for an even trip count" {
  let fixture = make_canonical_i32_loop(0, 10, 1)
  let original_preheader_insts = fixture.preheader.instruction_count()
  let original_latch_insts = fixture.latch.instruction_count()
  let first_state = test_block_instructions(fixture.func, fixture.latch)[0].results[0]
  let result = unroll_counted_loops(fixture.func)
  inspect(result.changed, content="true")
  inspect(
    fixture.preheader.instruction_count(),
    content=original_preheader_insts.to_string(),
  )
  inspect(fixture.latch.instruction_count(), content="4")
  let latch_instructions = test_block_instructions(fixture.func, fixture.latch)
  let second_body_add = latch_instructions[original_latch_insts]
  let second_body_mul = latch_instructions[original_latch_insts + 1]
  let second_latch_add = latch_instructions[original_latch_insts + 2]
  if second_body_add.operands[0] != first_state ||
    second_body_mul.operands[0] != second_body_add.results[0] ||
    second_latch_add.operands[0] != first_state {
    fail("factor-two transition did not start from the first transition state")
  }
  match fixture.latch.terminator {
    Some(Jump(target, args)) =>
      if target != fixture.header.id ||
        args.length() != 1 ||
        args[0] != second_latch_add.results[0] {
        fail("factor-two latch did not forward the second transition state")
      }
    _ => fail("expected latch jump")
  }
  fixture.func.verify()
}

///|
test "factor-two unrolling peels one transition for an odd trip count" {
  let fixture = make_canonical_i32_loop(0, 11, 1)
  let original_preheader_insts = fixture.preheader.instruction_count()
  let original_latch_insts = fixture.latch.instruction_count()
  let result = unroll_counted_loops(fixture.func)
  inspect(result.changed, content="true")
  inspect(
    fixture.preheader.instruction_count() - original_preheader_insts,
    content="3",
  )
  inspect(fixture.latch.instruction_count() - original_latch_insts, content="3")
  let preheader_instructions = test_block_instructions(
    fixture.func,
    fixture.preheader,
  )
  let peeled_latch = preheader_instructions[preheader_instructions.length() - 1]
  match fixture.preheader.terminator {
    Some(Jump(target, args)) =>
      if target != fixture.header.id ||
        args.length() != 1 ||
        args[0] != peeled_latch.results[0] {
        fail("odd-trip remainder was not forwarded to the header")
      }
    _ => fail("expected preheader jump")
  }
  fixture.func.verify()
}

///|
test "factor-two policy preserves zero-trip and one-trip loops" {
  let zero = make_canonical_i32_loop(0, 0, 1)
  let zero_before = zero.func.print()
  inspect(unroll_counted_loops(zero.func).changed, content="false")
  if zero.func.print() != zero_before {
    fail("zero-trip loop was mutated")
  }
  let one = make_canonical_i32_loop(0, 1, 1)
  let original_preheader_insts = one.preheader.instruction_count()
  inspect(unroll_counted_loops(one.func).changed, content="true")
  inspect(
    one.preheader.instruction_count() - original_preheader_insts,
    content="3",
  )
  assert_false(one.func.blocks.any(block => block.id == one.latch.id))
  one.func.verify()
}

///|
test "factor-two unrolling preserves carried effects in both transitions" {
  let fixture = make_carried_effect_loop(10)
  let original_latch_insts = fixture.latch.instruction_count()
  let first_state = match fixture.latch.terminator {
    Some(Jump(_, args)) => args
    _ => fail("expected latch jump")
  }
  let result = unroll_counted_loops(fixture.func)
  inspect(result.changed, content="true")
  inspect(fixture.latch.instruction_count() - original_latch_insts, content="8")
  let latch_instructions = test_block_instructions(fixture.func, fixture.latch)
  let call = latch_instructions[original_latch_insts]
  let pair_sum = latch_instructions[original_latch_insts + 1]
  let load = latch_instructions[original_latch_insts + 2]
  let accumulated = latch_instructions[original_latch_insts + 3]
  let next_accumulator = latch_instructions[original_latch_insts + 4]
  let store = latch_instructions[original_latch_insts + 5]
  let effect = latch_instructions[original_latch_insts + 6]
  let next_induction = latch_instructions[original_latch_insts + 7]
  if !(call.opcode is Call(_)) ||
    pair_sum.opcode != Scalar(IntBinary(Add)) ||
    load.opcode != Memory(Load(I32)) ||
    accumulated.opcode != Scalar(IntBinary(Add)) ||
    next_accumulator.opcode != Scalar(IntBinary(Add)) ||
    store.opcode != Memory(Store(I32)) ||
    !(effect.opcode is Call(_)) ||
    next_induction.opcode != Scalar(IntBinary(Add)) {
    fail("factor-two effect order changed")
  }
  if accumulated.operands[0] != first_state[1] ||
    next_induction.operands[0] != first_state[0] ||
    store.operands[1] != next_accumulator.results[0] ||
    effect.operands[0] != next_accumulator.results[0] {
    fail("factor-two carried effects were not remapped")
  }
  match fixture.latch.terminator {
    Some(Jump(_, args)) =>
      if args[0] != next_induction.results[0] ||
        args[1] != next_accumulator.results[0] {
        fail("factor-two latch did not forward the second carried state")
      }
    _ => fail("expected latch jump")
  }
  fixture.func.verify()
}

///|
test "factor-two transformed loops match the original state and body count" {
  for trip_count in [0, 1, 9, 10, 11] {
    let original = make_canonical_i32_loop(0, trip_count, 1)
    let expected = evaluate_canonical_i32_loop(original)
    let transformed = make_canonical_i32_loop(0, trip_count, 1)
    unroll_counted_loops(transformed.func) |> ignore
    let actual = evaluate_canonical_i32_loop(transformed)
    if actual != expected {
      fail("factor-two differential mismatch at trip \{trip_count}")
    }
  }
}

///|
test "counted-loop analysis supports signed and unsigned I32 and I64 relations" {
  let cases : Array[
    (
      @milkir.Type,
      Int64,
      Int64,
      Int64,
      @milkir.IntCC,
      @milkir.Opcode,
      Int32,
      String,
    ),
  ] = [
    (I32, 0L, 10L, 3L, Slt, Scalar(IntBinary(Add)), 4, "i32 slt"),
    (I32, 0L, 10L, 3L, Sle, Scalar(IntBinary(Add)), 4, "i32 sle"),
    (I32, 10L, 0L, 3L, Sgt, Scalar(IntBinary(Sub)), 4, "i32 sgt"),
    (I32, 10L, 0L, 3L, Sge, Scalar(IntBinary(Sub)), 4, "i32 sge"),
    (I32, 0L, 10L, 3L, Ult, Scalar(IntBinary(Add)), 4, "i32 ult"),
    (I32, 10L, 2L, 3L, Uge, Scalar(IntBinary(Sub)), 3, "i32 uge"),
    (I64, 0L, 10L, 3L, Slt, Scalar(IntBinary(Add)), 4, "i64 slt"),
    (I64, 0L, 10L, 3L, Sle, Scalar(IntBinary(Add)), 4, "i64 sle"),
    (I64, 10L, 0L, 3L, Sgt, Scalar(IntBinary(Sub)), 4, "i64 sgt"),
    (I64, 10L, 0L, 3L, Sge, Scalar(IntBinary(Sub)), 4, "i64 sge"),
    (I64, 10L, 0L, -3L, Sgt, Scalar(IntBinary(Add)), 4, "i64 negative add"),
    (I64, 0L, 10L, -3L, Slt, Scalar(IntBinary(Sub)), 4, "i64 negative sub"),
    (I64, 0L, 10L, 3L, Ult, Scalar(IntBinary(Add)), 4, "i64 ult"),
    (I64, 0L, 10L, 3L, Ule, Scalar(IntBinary(Add)), 4, "i64 ule"),
    (I64, 10L, 2L, 3L, Ugt, Scalar(IntBinary(Sub)), 3, "i64 ugt"),
    (I64, 10L, 2L, 3L, Uge, Scalar(IntBinary(Sub)), 3, "i64 uge"),
  ]
  for (ty, initial, bound, step, cc, update, expected, label) in cases {
    let fixture = make_counted_loop(
      ty,
      initial,
      bound,
      step,
      cc,
      update,
      false,
      ContinueOnTrue,
    )
    let analysis = FunctionAnalysis::build(fixture.func)
    let loops = analysis.natural_loops()
    match
      analyze_counted_loop(
        fixture.func,
        analysis,
        loops[0],
        MAX_FACTOR_TWO_TRIP_COUNT,
      ) {
      Apply(plan) =>
        if plan.trip_count != expected {
          fail("unexpected trip count for \{label}")
        }
      Skip(reason) => fail("\{label}: \{reason}")
    }
  }
}

///|
test "counted-loop analysis normalizes reversed operands and branch polarity" {
  let cases = [
    make_counted_loop(
      I64,
      0L,
      10L,
      3L,
      Sgt,
      Scalar(IntBinary(Add)),
      true,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      0L,
      10L,
      3L,
      Sge,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnFalseWithBrz,
    ),
    make_counted_loop(
      I64,
      0L,
      10L,
      3L,
      Sle,
      Scalar(IntBinary(Add)),
      true,
      ContinueOnFalseWithBrz,
    ),
  ]
  for fixture in cases {
    require_counted_trip_count(fixture.func, 4)
    inspect(unroll_counted_loops(fixture.func).changed, content="true")
    fixture.func.verify()
  }
}

///|
test "counted-loop analysis handles valid signed and unsigned boundaries" {
  let signed_i32_high = make_counted_loop(
    I32,
    2147483646L,
    2147483647L,
    1L,
    Slt,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(signed_i32_high.func, 1)
  let unsigned_i32_high = make_counted_loop(
    I32,
    -2L,
    -1L,
    1L,
    Ult,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(unsigned_i32_high.func, 1)
  let signed_high = make_counted_loop(
    I64,
    9223372036854775806L,
    9223372036854775807L,
    1L,
    Slt,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(signed_high.func, 1)
  let signed_low = make_counted_loop(
    I64,
    -9223372036854775807L,
    -9223372036854775808L,
    1L,
    Sgt,
    Scalar(IntBinary(Sub)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(signed_low.func, 1)
  let unsigned_high = make_counted_loop(
    I64,
    -2L,
    -1L,
    1L,
    Ult,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(unsigned_high.func, 1)
  let unsigned_low = make_counted_loop(
    I64,
    1L,
    0L,
    1L,
    Ugt,
    Scalar(IntBinary(Sub)),
    false,
    ContinueOnTrue,
  )
  require_counted_trip_count(unsigned_low.func, 1)
}

///|
test "counted-loop analysis rejects wraparound and invalid directions unchanged" {
  let cases = [
    make_counted_loop(
      I32,
      2147483646L,
      2147483647L,
      2L,
      Slt,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I32,
      -2L,
      -1L,
      2L,
      Ult,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      9223372036854775806L,
      9223372036854775807L,
      2L,
      Slt,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      -9223372036854775807L,
      -9223372036854775808L,
      2L,
      Sgt,
      Scalar(IntBinary(Sub)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      9223372036854775806L,
      9223372036854775807L,
      1L,
      Sle,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      -2L,
      -1L,
      2L,
      Ult,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      -2L,
      -1L,
      1L,
      Ule,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      0L,
      10L,
      0L,
      Slt,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      0L,
      10L,
      1L,
      Slt,
      Scalar(IntBinary(Sub)),
      false,
      ContinueOnTrue,
    ),
    make_counted_loop(
      I64,
      -9223372036854775808L,
      9223372036854775807L,
      1L,
      Slt,
      Scalar(IntBinary(Add)),
      false,
      ContinueOnTrue,
    ),
  ]
  for fixture in cases {
    require_unroll_skip_without_mutation(fixture.func)
  }
  let dynamic = make_counted_loop(
    I64,
    0L,
    10L,
    1L,
    Slt,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  let dynamic_bound = dynamic.func.add_param(I64)
  dynamic.func.block_instruction_at(dynamic.func.blocks[1], 0).unwrap().operands[1] = dynamic_bound
  require_unroll_skip_without_mutation(dynamic.func)
}

///|
test "counted-loop unrolling transforms verified I64 loops" {
  let fixture = make_counted_loop(
    I64,
    0L,
    10L,
    3L,
    Slt,
    Scalar(IntBinary(Add)),
    false,
    ContinueOnTrue,
  )
  inspect(unroll_counted_loops(fixture.func).changed, content="true")
  fixture.func.verify()
}

///|
test "counted-loop analysis follows loop-external constant copies" {
  let fixture = make_canonical_i32_loop(0, 4, 1)
  let initial = match fixture.preheader.terminator {
    Some(Jump(_, args)) => args[0]
    _ => fail("expected preheader jump")
  }
  let copied_initial = fixture.func.new_value(I32)
  fixture.preheader.append_inst(
    fixture.func.new_inst(Scalar(Copy), [initial], [copied_initial]),
  )
  fixture.preheader.set_terminator(Jump(fixture.header.id, [copied_initial]))
  inspect(unroll_counted_loops(fixture.func).changed, content="true")
  fixture.func.verify()
}

///|
test "full and factor-two unrolling keep only the required calls" {
  for (trips, calls, loops) in [(8, 8, 0), (10, 2, 1)] {
    let fixture = make_carried_effect_loop(trips)
    optimize(fixture.func) |> ignore
    let mut pair_calls = 0
    for block in fixture.func.blocks {
      for inst in test_block_instructions(fixture.func, block) {
        if inst.opcode is Call(Direct(symbol, _)) &&
          symbol.name == "effect_pair" {
          pair_calls = pair_calls + 1
        }
      }
    }
    assert_eq(pair_calls, calls)
    assert_eq(@milkir.CFG::build(fixture.func).find_loops().length(), loops)
    fixture.func.verify()
  }
}

///|
test "full-unroll analysis skips reversed predicates and dynamic bounds" {
  let reversed = make_canonical_i32_loop(0, 4, 1)
  let compare = reversed.func.block_instruction_at(reversed.header, 0).unwrap()
  let lhs = compare.operands[0]
  compare.operands[0] = compare.operands[1]
  compare.operands[1] = lhs
  require_unroll_skip_without_mutation(reversed.func)
  let dynamic = make_canonical_i32_loop(0, 4, 1)
  let dynamic_bound = dynamic.func.add_param(I32)
  dynamic.func.block_instruction_at(dynamic.header, 0).unwrap().operands[1] = dynamic_bound
  require_unroll_skip_without_mutation(dynamic.func)
  let header_dependency = make_canonical_i32_loop(0, 4, 1)
  header_dependency.func
  .block_instruction_at(header_dependency.body, 0)
  .unwrap().operands[0] = header_dependency.func
    .block_instruction_at(header_dependency.header, 0)
    .unwrap().results[0]
  require_unroll_skip_without_mutation(header_dependency.func)
}

///|
test "full-unroll analysis skips multiple latches and early exits" {
  let multiple_latches = make_canonical_i32_loop(0, 4, 1)
  let branch_condition = multiple_latches.func.add_param(I32)
  let second_latch = multiple_latches.func.new_block([])
  multiple_latches.body.set_terminator(
    Branch(branch_condition, multiple_latches.latch.id, [], second_latch.id, []),
  )
  let second_next = multiple_latches.func.new_value(I32)
  second_latch.append_inst(
    multiple_latches.func.new_inst(
      Scalar(IntBinary(Add)),
      [multiple_latches.induction, multiple_latches.step],
      [second_next],
    ),
  )
  second_latch.set_terminator(Jump(multiple_latches.header.id, [second_next]))
  require_unroll_skip_without_mutation(multiple_latches.func)
  let early_exit = make_canonical_i32_loop(0, 4, 1)
  let exit_condition = early_exit.func.add_param(I32)
  early_exit.body.set_terminator(
    Branch(exit_condition, early_exit.latch.id, [], early_exit.exit.id, []),
  )
  require_unroll_skip_without_mutation(early_exit.func)
}

///|
test "full-unroll analysis skips unsafe arithmetic and excessive growth" {
  let overflowing = make_canonical_i32_loop(2147483646, 2147483647, 2)
  require_unroll_skip_without_mutation(overflowing.func)
  let too_large = make_canonical_i32_loop(0, MAX_FACTOR_TWO_TRIP_COUNT + 1, 1)
  require_unroll_skip_without_mutation(too_large.func)
  let too_wide = make_canonical_i32_loop(0, MAX_FULL_UNROLL_TRIP_COUNT, 1)
  for _ in 0..<62 {
    let result = too_wide.func.new_value(I32)
    too_wide.body.append_inst(
      too_wide.func.new_inst(
        Scalar(IntBinary(Add)),
        [too_wide.induction, too_wide.step],
        [result],
      ),
    )
  }
  require_unroll_skip_without_mutation(too_wide.func)
}
