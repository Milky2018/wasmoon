///|
test "cheap rematerialization accepts only one-lane integer constants" {
  let func = @milkir.Function("rematerialization_cost")
  let make = fn(opcode : @milkir.Opcode, ty : @milkir.Type) {
    func.new_inst(opcode, [], [func.new_value(ty)])
  }
  debug_inspect(
    [
      is_cheap_rematerializable_constant(make(Scalar(IntConst(0L)), I64)),
      is_cheap_rematerializable_constant(make(Scalar(IntConst(65535L)), I64)),
      is_cheap_rematerializable_constant(make(Scalar(IntConst(65536L)), I64)),
      is_cheap_rematerializable_constant(
        make(Scalar(IntConst(65535L << 32)), I64),
      ),
      is_cheap_rematerializable_constant(
        make(Scalar(IntConst(4294967295L)), I64),
      ),
      is_cheap_rematerializable_constant(
        make(Scalar(IntConst(305419896L)), I64),
      ),
      is_cheap_rematerializable_constant(make(Scalar(FloatConst64(0UL)), F64)),
    ],
    content="[true, true, true, true, false, false, false]",
  )
}

///|
test "single-use materialization sinks without cloning multi-use values" {
  let builder = @milkir.FunctionBuilder("sink_materialization")
  let condition = builder.add_param(I32)
  builder.add_result(I32)
  let use_block = builder.create_block()
  let other_block = builder.create_block()
  let single = builder.iconst_i32(65535)
  let shared = builder.iconst_i32(7)
  builder.brnz(condition, use_block, other_block)
  builder.switch_to_block(use_block)
  let with_single = builder.iadd(condition, single)
  let with_shared = builder.imul(with_single, shared)
  builder.return_([with_shared])
  builder.switch_to_block(other_block)
  builder.return_([shared])
  let func = builder.get_function()

  inspect(optimize_with_level(func, O2).changed, content="true")
  inspect(
    func.print(),
    content=(
      #|function sink_materialization(v0:i32) -> i32 {
      #|block0:
      #|    v2:i32 = iconst 7
      #|    brnz v0, block1, block2
      #|block1:
      #|    v5:i32 = iconst 65535
      #|    v3:i32 = iadd v0, v5
      #|    v4:i32 = imul v3, v2
      #|    return v4
      #|block2:
      #|    return v2
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "sinking preserves each block prefix and places clones before their uses" {
  let b = @milkir.FunctionBuilder("sink_multiple_blocks")
  let cond = b.add_param(I32)
  b.add_result(I32)
  let yes = b.create_block()
  let no = b.create_block()
  let a = b.iconst_i32(11)
  let c = b.iconst_i32(22)
  let fallback = b.iconst_i32(33)
  b.brnz(cond, yes, no)
  b.switch_to_block(yes)
  let prefix = b.iadd(cond, cond)
  b.return_([b.iadd(prefix, b.imul(a, c))])
  b.switch_to_block(no)
  b.return_([fallback])
  let func = b.finalize()
  assert_true(sink_single_use_materializations(func).changed)
  inspect(yes.instruction_count(), content="5")
  inspect(no.instruction_count(), content="1")
  func.verify()
}

///|
test "O2 keeps repeated cheap address recipes local" {
  let builder = @milkir.FunctionBuilder("local_address_recipes")
  builder.add_result(I64)
  builder.add_result(I64)
  let first = builder.uextend(I64, builder.iconst_i32(4))
  let second = builder.uextend(I64, builder.iconst_i32(4))
  builder.return_([first, second])
  let func = builder.get_function()

  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function local_address_recipes() -> i64, i64 {
      #|block0:
      #|    v1:i64 = iconst 4
      #|    v3:i64 = iconst 4
      #|    return v1, v3
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "materialization sinking preserves a loop invariant" {
  let builder = @milkir.FunctionBuilder("loop_materialization")
  let bound = builder.add_param(I32)
  builder.add_result(I32)
  let initial = builder.iconst_i32(0)
  let factor = builder.iconst_i32(10)
  let header = builder.create_block()
  let body = builder.create_block()
  let exit = builder.create_block()
  let induction = builder.add_block_param(header, I32)
  builder.jump(header, [initial])
  builder.switch_to_block(header)
  let condition = builder.icmp(Slt, induction, bound)
  builder.brnz(condition, body, exit)
  builder.switch_to_block(body)
  let product = builder.imul(induction, factor)
  builder.jump(header, [product])
  builder.switch_to_block(exit)
  builder.return_([induction])
  let func = builder.get_function()
  inspect(sink_single_use_materializations(func).changed, content="false")
  func.verify()
}

///|
test "short loop hoists invariant arithmetic and keeps a potentially trapping division" {
  let builder = @milkir.FunctionBuilder("maybe_loop")
  let left = builder.add_param(I32)
  let right = builder.add_param(I32)
  let entry = builder.current_block()
  let body = builder.create_block()
  let exit = builder.create_block()
  builder.brnz(right, body, exit)
  builder.switch_to_block(body)
  let invariant = builder.iadd(left, right)
  let quotient = builder.sdiv(invariant, right)
  builder.brnz(quotient, body, exit)
  builder.switch_to_block(exit)
  builder.return_([])
  let func = builder.finalize()
  assert_true(
    hoist_single_block_arithmetic(func, FunctionAnalysis::build(func)),
  )
  assert_true(
    entry.instruction_ids().contains(func.defining_inst(invariant).unwrap().id),
  )
  assert_true(
    body.instruction_ids().contains(func.defining_inst(quotient).unwrap().id),
  )
  func.verify()
}

///|
test "sinking terminator operands preserves the prefix of each block" {
  let b = @milkir.FunctionBuilder("sink_prefix")
  let x = b.add_param(I32)
  b.add_result(I32)
  b.add_result(I32)
  let yes = b.create_block()
  let no = b.create_block()
  let a = b.iconst_i32(11)
  let c = b.iconst_i32(13)
  b.brnz(x, yes, no)
  b.switch_to_block(yes)
  b.return_([b.iadd(x, x), a])
  b.switch_to_block(no)
  b.return_([b.imul(x, x), c])
  let f = b.get_function()
  let prefix = [yes.instruction_ids()[0], no.instruction_ids()[0]]
  inspect(sink_single_use_materializations(f).changed, content="true")
  f.verify()
  for i, block in [yes, no] {
    inspect(block.instruction_count(), content="2")
    inspect(block.instruction_ids()[0] == prefix[i], content="true")
  }
}
