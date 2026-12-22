///|
fn counted_bounds_fixture(
  step~ : Int32 = 1,
  collecting~ : Bool = false,
  decreasing~ : Bool = false,
  compatibility~ : Bool = false,
) -> @milkir.Function raise @milkir.VerifyError {
  let b = @milkir.FunctionBuilder("two_induction_bounds")
  let start = b.add_param(I32)
  let output_start = b.add_param(I32)
  let limit = b.add_param(I32)
  let length = b.add_param(I32)
  let extra = if compatibility {
    Some((b.add_param(I32), b.add_param(I32)))
  } else {
    None
  }
  b.add_result(I32)
  let header = b.create_block()
  let index = b.add_block_param(header, I32)
  let output = b.add_block_param(header, I32)
  let sum = b.add_block_param(header, I32)
  let first = b.create_block()
  let second = b.create_block()
  let latch = b.create_block()
  let trap = b.create_block()
  let exit = b.create_block()
  let result = b.add_block_param(exit, I32)
  let zero = b.iconst_i32(0)
  b.jump(header, [start, output_start, zero])
  b.switch_to_block(header)
  b.branch(
    if decreasing {
      b.icmp_sge(index, zero)
    } else {
      b.icmp_slt(index, limit)
    },
    first,
    [],
    exit,
    [sum],
  )
  b.switch_to_block(first)
  let output_index = if decreasing {
    b.isub(output, b.iconst_i32(1))
  } else {
    output
  }
  b.branch(b.icmp_ult(output_index, length), second, [], trap, [])
  b.switch_to_block(second)
  if extra is Some((compatible, raw_length)) {
    let select = b.create_block()
    let present = b.create_block()
    let missing = b.create_block()
    let join = b.create_block()
    let selected_length = b.add_block_param(join, I32)
    b.branch(b.icmp_ult(index, length), select, [], trap, [])
    b.switch_to_block(select)
    b.branch(compatible, present, [], missing, [])
    b.switch_to_block(present)
    b.jump(join, [raw_length])
    b.switch_to_block(missing)
    b.jump(join, [b.iadd(raw_length, b.iconst_i32(1))])
    b.switch_to_block(join)
    b.branch(b.icmp_slt(output_index, selected_length), latch, [], trap, [])
  } else {
    b.branch(b.icmp_ult(index, length), latch, [], trap, [])
  }
  b.switch_to_block(latch)
  if collecting {
    let symbol = b.get_function().declare_external_symbol("may_collect")
    b.call_symbol(symbol, None, []) |> ignore
  }
  let next = if decreasing {
    b.isub(index, b.iconst_i32(step))
  } else {
    b.iadd(index, b.iconst_i32(step))
  }
  let next_output = if decreasing {
    output_index
  } else {
    b.iadd(output, b.iconst_i32(1))
  }
  b.jump(header, [next, next_output, b.iadd(sum, output)])
  b.switch_to_block(trap)
  b.trap(MemoryOutOfBounds, message="original bounds trap")
  b.switch_to_block(exit)
  b.return_([result])
  b.finalize()
}

///|
test "counted loop predication removes only proven fast-loop checks" {
  let function = counted_bounds_fixture()
  let original_checks = function.blocks.filter(block => {
    block.terminator is Some(Branch(condition, _, _, _, _)) &&
    function
    .defining_inst(condition)
    .map(inst => inst.opcode is Scalar(IntCompare(Ult)))
    .unwrap_or(false)
  })
  let old_next_block = function.next_block_id
  function.verify()
  assert_true(predicate_counted_loop_bounds(function).changed)
  function.verify()
  for block in original_checks {
    assert_true(block.terminator is Some(Branch(_, _, _, _, _)))
  }
  let fast = @milkir.CFG::build(function)
    .find_loops()
    .filter(loop_ => loop_.header >= old_next_block)
  assert_eq(fast.length(), 1)
  for block in function.blocks {
    if !fast[0].contains(block.id) {
      continue
    }
    if block.terminator is Some(Branch(condition, _, _, _, _)) {
      assert_false(
        function
        .defining_inst(condition)
        .map(inst => inst.opcode is Scalar(IntCompare(Ult)))
        .unwrap_or(false),
      )
    }
  }
}

///|
test "increasing loops guard a shared length with one signed comparison" {
  let function = counted_bounds_fixture()
  let limit = function.params[2].0
  let length = function.params[3].0
  assert_true(predicate_counted_loop_bounds(function).changed)
  function.verify()
  let checks = test_block_instructions(function, function.blocks[0]).filter(inst => {
    inst.args.contains(limit) || inst.args.contains(length)
  })
  guard checks is [check] else { fail("expected a single limit guard") }
  assert_true(check.opcode is Scalar(IntCompare(Sle)))
  assert_eq(check.args, [limit, length])
}

///|
test "counted loop predication rejects unproved steps and collecting fast paths" {
  for
    function in [
      counted_bounds_fixture(step=2),
      counted_bounds_fixture(collecting=true),
    ] {
    function.verify()
    assert_false(predicate_counted_loop_bounds(function).changed)
    function.verify()
  }
}

///|
test "decreasing loop predication proves an offset secondary index" {
  let function = counted_bounds_fixture(decreasing=true)
  let first_new = function.next_block_id
  assert_true(predicate_counted_loop_bounds(function).changed)
  function.verify()
  let fast = @milkir.CFG::build(function)
    .find_loops()
    .filter(loop_ => loop_.header >= first_new)
  assert_eq(fast.length(), 1)
  for block in function.blocks {
    if fast[0].contains(block.id) &&
      block.terminator is Some(Branch(condition, _, _, _, _)) {
      assert_false(
        function
        .defining_inst(condition)
        .map(inst => inst.opcode is Scalar(IntCompare(Ult)))
        .unwrap_or(false),
      )
    }
  }
  let wrong_step = counted_bounds_fixture(step=2, decreasing=true)
  assert_false(predicate_counted_loop_bounds(wrong_step).changed)
}

///|
test "loop predication resolves guarded compatibility joins before signed bounds" {
  let function = counted_bounds_fixture(decreasing=true, compatibility=true)
  let first_new = function.next_block_id
  assert_true(predicate_counted_loop_bounds(function).changed)
  function.verify()
  let fast = @milkir.CFG::build(function)
    .find_loops()
    .filter(loop_ => loop_.header >= first_new)
  assert_eq(fast.length(), 1)
  for block in function.blocks {
    if fast[0].contains(block.id) &&
      block.terminator is Some(Branch(condition, _, _, _, _)) {
      assert_true(
        function
        .defining_inst(condition)
        .map(inst => inst.opcode is Scalar(IntCompare(Sge)))
        .unwrap_or(false),
      )
    }
  }
}

///|
test "a side exit can reach the original bare return with a live accumulator" {
  let b = @milkir.FunctionBuilder("scan")
  let base = b.add_param(I64)
  let limit = b.add_param(I32)
  let stop = b.add_param(I32)
  b.add_result(I32)
  let header = b.create_block()
  let index = b.add_block_param(header, I32)
  let sum = b.add_block_param(header, I32)
  let first = b.create_block()
  let second = b.create_block()
  let check_stop = b.create_block()
  let latch = b.create_block()
  let early = b.create_block()
  let exit = b.create_block()
  let trap = b.create_block()
  let first_length = b.load_ptr_at(I32, base, 0L)
  let second_length = b.load_ptr_at(I32, base, 4L)
  let zero = b.iconst_i32(0)
  b.jump(header, [zero, zero])
  b.switch_to_block(header)
  b.brnz(b.icmp_slt(index, limit), first, exit)
  b.switch_to_block(first)
  b.brnz(b.icmp_sle(index, b.isub(first_length, b.iconst_i32(1))), second, trap)
  b.switch_to_block(second)
  b.brnz(
    b.icmp_sle(index, b.isub(second_length, b.iconst_i32(1))),
    check_stop,
    trap,
  )
  b.switch_to_block(check_stop)
  b.brnz(b.icmp_eq(index, stop), early, latch)
  b.switch_to_block(latch)
  b.jump(header, [b.iadd(index, b.iconst_i32(1)), b.iadd(sum, index)])
  b.switch_to_block(early)
  b.store_ptr_at(I32, base, zero, 8L)
  b.jump(exit, [])
  b.switch_to_block(exit)
  b.return_([sum])
  b.switch_to_block(trap)
  b.trap(Unreachable)
  let f = b.finalize()
  predicate_counted_loop_bounds(f, readonly_lengths=true) |> ignore
  f.verify()
}

///|
test "polling loop versions preserve polls and only reuse SSA bounds" {
  for reload in [false, true] {
    let b = @milkir.FunctionBuilder("poll_bounds")
    let base = b.add_param(I64)
    let limit = b.add_param(I32)
    let header = b.create_block()
    let i = b.add_block_param(header, I32)
    let first = b.create_block()
    let second = b.create_block()
    let latch = b.create_block()
    let exit = b.create_block()
    let trap = b.create_block()
    let x = b.load_ptr_at(I32, base, 0L)
    let y = b.load_ptr_at(I32, base, 4L)
    b.jump(header, [b.iconst_i32(0)])
    b.switch_to_block(header)
    let poll = @milkir.ExtOp("test", "poll", [])
    b.emit_void_ext_inst(poll, [])
    b.brnz(b.icmp_slt(i, limit), first, exit)
    b.switch_to_block(first)
    let bound = if reload { b.load_ptr_at(I32, base, 0L) } else { x }
    b.brnz(b.icmp_sle(i, b.isub(bound, b.iconst_i32(1))), second, trap)
    b.switch_to_block(second)
    b.brnz(b.icmp_sle(i, b.isub(y, b.iconst_i32(1))), latch, trap)
    b.switch_to_block(latch)
    b.jump(header, [b.iadd(i, b.iconst_i32(1))])
    b.switch_to_block(exit)
    b.return_([])
    b.switch_to_block(trap)
    b.trap(Unreachable)
    let f = b.finalize()
    let is_poll = fn(op : @milkir.Opcode) { op is Ext(ext, _) && ext == poll }
    let cfg = @milkir.CFG::build(f)
    let (dom, loops) = cfg.analyze_loops()
    assert_eq(
      predicate_counted_loop_bounds(
        f,
        readonly_lengths=true,
        is_poll~,
        analysis=Some((cfg, dom, loops)),
      ).changed,
      !reload,
    )
    f.verify()
    for loop_ in @milkir.CFG::build(f).find_loops() {
      assert_true(
        f.blocks.any(block => {
          loop_.contains(block.id) &&
          block
          .instruction_ids()
          .any(id => is_poll(f.instruction_by_id(id).unwrap().opcode))
        }),
      )
    }
  }
}
