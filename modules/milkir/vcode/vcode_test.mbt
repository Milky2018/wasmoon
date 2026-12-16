///|
#derive(Debug)
priv enum TestInst {
  Add
  Call
  Jump
  Return
}

///|
fn build_test_function() -> @vcode.Function[TestInst] raise @vcode.VCodeBuildError {
  let builder : @vcode.Builder[TestInst] = Builder("sum", [I64])
  let entry = builder.entry_block()
  let lhs = builder.parameter(0)
  let exit = builder.create_block([I64])
  let (add, results) = builder.append_body(
    entry,
    Add,
    [@vcode.Input::any(lhs)],
    [@vcode.Output::any(I64)],
    [PhysicalReg(9, Int)],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    Jump,
    [],
    [Edge(exit, [results[0]])],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  builder.set_terminator(
    exit,
    Return,
    [@vcode.Input::any(builder.block_parameter(exit, 0))],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  add |> ignore
  exit |> ignore
  function
}

///|
test "CheckedBuilder rejects incomplete construction at sealing" {
  let builder : @vcode.CheckedBuilder[TestInst] = CheckedBuilder(
    "missing_terminator",
    [],
  )
  try builder.finish() |> ignore catch {
    error => inspect(error, content="MissingTerminator(block=block0)")
  } noraise {
    _ => fail("expected incomplete checked construction to be rejected")
  }
}

///|
test "CheckedBuilder rejects malformed edges before mutation" {
  let builder : @vcode.CheckedBuilder[TestInst] = CheckedBuilder("bad_edge", [])
  let entry = builder.entry_block()
  let exit = builder.create_block([I64])
  try
    builder.set_terminator(
      entry,
      Jump,
      [],
      [Edge(exit, [])],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    error => inspect(error, content="InvalidEdgeArity(block=block1)")
  } noraise {
    _ => fail("expected malformed checked edge to be rejected")
  }
  builder.set_terminator(
    entry,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  builder.set_terminator(
    exit,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  builder.finish() |> ignore
}

///|
test "CheckedBuilder preserves operand checks on the single validation path" {
  let builder : @vcode.CheckedBuilder[TestInst] = CheckedBuilder(
    "checked_operands",
    [I64],
  )
  let foreign : @vcode.CheckedBuilder[TestInst] = CheckedBuilder("foreign", [
    I64,
  ])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  try
    builder.append_body(
      entry,
      Add,
      [@vcode.Input::any(foreign.parameter(0))],
      [@vcode.Output::any(I64)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    ForeignValue(_) => ()
    _ => fail("expected foreign input rejection")
  } noraise {
    _ => fail("expected foreign input rejection")
  }
  try
    builder.append_body(
      entry,
      Add,
      [@vcode.Input::any(value)],
      [@vcode.Output::tied(I64, 0), @vcode.Output::tied(I64, 0)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    InvalidOperandConstraint => ()
    _ => fail("expected duplicate tie rejection")
  } noraise {
    _ => fail("expected duplicate tie rejection")
  }
  builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(value)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  inspect(builder.finish().instruction_count(), content="1")
}

///|
test "CheckedBuilder unconstrained path preserves ownership and VCode facts" {
  let builder : @vcode.CheckedBuilder[TestInst] = CheckedBuilder(
    "checked_unconstrained",
    [I64],
  )
  let foreign : @vcode.CheckedBuilder[TestInst] = CheckedBuilder("foreign", [
    I64,
  ])
  let entry = builder.entry_block()
  try
    builder.append_body_unconstrained(
      entry,
      Add,
      [foreign.parameter(0)],
      [I64],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    ForeignValue(_) => ()
    _ => fail("expected foreign input rejection")
  } noraise {
    _ => fail("expected foreign input rejection")
  }
  let (_, results) = builder.append_body_unconstrained(
    entry,
    Add,
    [builder.parameter(0)],
    [I64],
    [PhysicalReg(9, Int)],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  @vcode.verify_selected(function)
  inspect(
    function.summary(),
    content=(
      #|vcode checked_unconstrained(v0:i64)
      #|block0:
      #|  i0 Add uses=[v0:any@early] defs=[v1:any@late] clobbers=[p9:int]
      #|  i1 Return uses=[v1:any@early]
      #|
    ),
  )
}

///|
test "Builder rejects duplicate tied outputs before mutation" {
  let builder : @vcode.Builder[TestInst] = Builder("duplicate_tie", [I64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  try
    builder.append_body(
      entry,
      Add,
      [@vcode.Input::any(value)],
      [@vcode.Output::tied(I64, 0), @vcode.Output::tied(I64, 0)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    InvalidOperandConstraint => ()
    _ => fail("expected duplicate tie rejection")
  } noraise {
    _ => fail("expected duplicate tie rejection")
  }
  builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(value)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  inspect(builder.finish().instruction_count(), content="1")
}

///|
test "Target VCode snapshots selected SSA and compact allocation facts" {
  let function = build_test_function()
  @vcode.verify_selected(function)
  inspect(
    function.summary(),
    content=(
      #|vcode sum(v0:i64)
      #|block0:
      #|  i0 Add uses=[v0:any@early] defs=[v2:any@late] clobbers=[p9:int]
      #|  i1 Jump -> block1(v2)
      #|block1(v1:i64):
      #|  i2 Return uses=[v1:any@early]
      #|
    ),
  )
}

///|
test "output register preferences remain soft allocation hints" {
  let builder : @vcode.Builder[TestInst] = Builder("preferred_output", [])
  let entry = builder.entry_block()
  let (_, results) = builder.append_body(
    entry,
    Add,
    [],
    [@vcode.Output::any_location(I64).with_preference(PhysicalReg(1, Int))],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  @vcode.verify_selected(function)
  inspect(
    function.summary(),
    content=(
      #|vcode preferred_output()
      #|block0:
      #|  i0 Add defs=[v0:any-location(prefer=p1:int)@late]
      #|  i1 Return uses=[v0:any@early]
      #|
    ),
  )
}

///|
test "instruction and program-point handles survive layout and allocation" {
  let function = build_test_function()
  let before = function.instruction_at(0).unwrap()
  let point = function.before(before).unwrap()
  function.set_layout([function.block_at(1).unwrap(), function.entry_block()])
  let allocation = @vcode.Allocation::for_function(function)
  allocation.assign_value(
    function.value_at(0).unwrap(),
    Register(PhysicalReg(0, Int)),
  )
  |> ignore
  inspect(function.instruction_index(before).unwrap(), content="0")
  inspect(
    function
    .instruction_index(function.program_point_instruction(point).unwrap())
    .unwrap(),
    content="0",
  )
  inspect(allocation.source_instruction_count(), content="3")
}

///|
test "flat function access follows layout without collection snapshots" {
  let function = build_test_function()
  let entry = function.layout_block_at(0).unwrap()
  let exit = function.layout_block_at(1).unwrap()
  inspect(function.block_parameter_count(entry), content="0")
  inspect(function.block_parameter_count(exit), content="1")
  inspect(
    function.value_index(function.block_parameter_at(exit, 0).unwrap()).unwrap(),
    content="1",
  )
  let body = function.block_body_view(entry)
  function.block_body(entry).clear()
  inspect(body.length(), content="1")
  assert_true(body[0] == function.block_instruction_at(entry, 0).unwrap())
  assert_true(function.block_body_view(exit).is_empty())
  assert_true(
    function.block_body_view(build_test_function().entry_block()).is_empty(),
  )
  inspect(function.block_instruction_count(entry), content="2")
  let jump = function.block_instruction_at(entry, 1).unwrap()
  inspect(function.instruction_index(jump).unwrap(), content="1")
  inspect(function.instruction_successor_count(jump), content="1")
  inspect(
    function
    .block_index(function.instruction_successor_target(jump, 0).unwrap())
    .unwrap(),
    content="1",
  )
  inspect(function.instruction_successor_argument_count(jump, 0), content="1")
  inspect(
    function
    .value_index(
      function.instruction_successor_argument_at(jump, 0, 0).unwrap(),
    )
    .unwrap(),
    content="2",
  )
}

///|
test "allocation view resolves successors after layout changes" {
  let function = build_test_function()
  function.set_layout([function.block_at(1).unwrap(), function.entry_block()])
  inspect(function.allocation_layout_block_id_at(0), content="1")
  inspect(function.allocation_layout_block_id_at(1), content="0")
  inspect(function.allocation_block_instruction_count(1), content="2")
  inspect(function.allocation_block_instruction_at(1, 1), content="1")
  inspect(function.allocation_block_successor_count(1), content="1")
  inspect(function.allocation_block_successor_at(1, 0), content="0")
  inspect(function.allocation_edge_argument_count(1, 0), content="1")
  inspect(function.allocation_edge_argument_at(1, 0, 0).id, content="2")
}

///|
test "Allocation remains separate and verifies edits, slots, and safepoints" {
  let builder : @vcode.Builder[TestInst] = Builder("pressure", [GcRef64])
  let entry = builder.entry_block()
  let root = builder.parameter(0)
  let (call, results) = builder.append_body(
    entry,
    Add,
    [@vcode.Input::fixed(root, PhysicalReg(0, Int))],
    [@vcode.Output::tied(GcRef64, 0)],
    [PhysicalReg(1, Int)],
    @vcode.InstructionMetadata::safepoint([root]),
  )
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let operands = function.instruction_operands(call)
  inspect(
    operands[0].constraint == FixedReg(PhysicalReg(0, Int)),
    content="true",
  )
  inspect(operands[1].constraint == AnyReg, content="true")
  inspect(
    operands[0].tie_id >= 0 && operands[0].tie_id == operands[1].tie_id,
    content="true",
  )
  let allocation = @vcode.Allocation::for_function(function)
  let slot = allocation.create_stack_slot(GcRef64, 8, 8)
  allocation.assign_value(root, Stack(slot)) |> ignore
  allocation.assign_value(results[0], Stack(slot)) |> ignore
  allocation.assign_operand(call, 0, PhysicalReg(0, Int)) |> ignore
  allocation.assign_operand(call, 1, PhysicalReg(0, Int)) |> ignore
  allocation.assign_operand(return_inst, 0, PhysicalReg(0, Int)) |> ignore
  allocation.add_edit(
    @vcode.Edit::reload(
      function.before(call).unwrap(),
      root,
      slot,
      PhysicalReg(0, Int),
    ),
  )
  |> ignore
  allocation.add_edit(
    @vcode.Edit::spill(
      function.after(call).unwrap(),
      results[0],
      PhysicalReg(0, Int),
      slot,
    ),
  )
  |> ignore
  allocation.add_edit(
    @vcode.Edit::reload(
      function.before(return_inst).unwrap(),
      results[0],
      slot,
      PhysicalReg(0, Int),
    ),
  )
  |> ignore
  allocation.add_safepoint_root(call, root, Stack(slot)) |> ignore
  @vcode.verify_allocated(function, allocation)
  debug_inspect(
    allocation.statistics(),
    content=(
      #|{
      #|  spill_slots: 1,
      #|  spills: 1,
      #|  reloads: 2,
      #|  reg_moves: 0,
      #|  spill_to_spill: 0,
      #|}
    ),
  )
  let frame = @vcode.FrameLayout(function, allocation, 16, 16)
  frame.place_slot(slot, 0) |> ignore
  let foreign_allocation = @vcode.Allocation::for_function(function)
  let foreign_slot = foreign_allocation.create_stack_slot(GcRef64, 8, 8)
  assert_false(frame.place_slot(foreign_slot, 8))
  @vcode.verify_framed(function, allocation, frame)
  @vcode.verify_emission_input(function, allocation, frame)
  inspect(
    allocation.summary(),
    content=(
      #|allocation pressure
      #|  v0:gcref64 -> stack0:gcref64(size=8, align=8)
      #|  v1:gcref64 -> stack0:gcref64(size=8, align=8)
      #|  i0 operand0 -> p0:int
      #|  i0 operand1 -> p0:int
      #|  i1 operand0 -> p0:int
      #|  before(i0): reload v0 stack0 -> p0:int
      #|  after(i0): spill v1 p0:int -> stack0
      #|  before(i1): reload v1 stack0 -> p0:int
      #|  i0 root v0 -> stack0
      #|
    ),
  )
}

///|
test "Allocation checker requires indexed reload and spill edits" {
  let builder : @vcode.Builder[TestInst] = Builder("indexed_edits", [I64])
  let entry = builder.entry_block()
  let parameter = builder.parameter(0)
  let (add, results) = builder.append_body(
    entry,
    Add,
    [@vcode.Input::any(parameter)],
    [@vcode.Output::any(I64)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any_location(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let parameter_slot = allocation.create_stack_slot(I64, 8, 8)
  let result_slot = allocation.create_stack_slot(I64, 8, 8)
  let transfer_reg = @vcode.PhysicalReg(0, Int)
  allocation.assign_value(parameter, Stack(parameter_slot)) |> ignore
  allocation.assign_value(results[0], Stack(result_slot)) |> ignore
  allocation.assign_operand(add, 0, transfer_reg) |> ignore
  allocation.assign_operand(add, 1, transfer_reg) |> ignore
  allocation.assign_operand_location(return_inst, 0, Stack(result_slot))
  |> ignore
  @vcode.verify_allocated(function, allocation) catch {
    error => inspect(error, content="MissingReload(instruction=i0, operand=0)")
  }
  allocation.add_edit(
    @vcode.Edit::reload(
      function.before(add).unwrap(),
      parameter,
      parameter_slot,
      transfer_reg,
    ),
  )
  |> ignore
  @vcode.verify_allocated(function, allocation) catch {
    error => inspect(error, content="MissingReload(instruction=i1, operand=0)")
  }
  allocation.add_edit(
    @vcode.Edit::spill(
      function.after(add).unwrap(),
      results[0],
      transfer_reg,
      result_slot,
    ),
  )
  |> ignore
  debug_inspect(
    allocation.edits_at(add, Before).map(edit => edit.kind),
    content=(
      #|[Reload(value=v0, slot=stack0, reg=p0:int)]
    ),
  )
  debug_inspect(
    allocation.edits_at(add, After).map(edit => edit.kind),
    content=(
      #|[Spill(value=v1, reg=p0:int, slot=stack1)]
    ),
  )
  assert_eq(@vcode.allocation_edit_moves(function, allocation, add, Before), [
    ParallelMove(I64, Stack(parameter_slot), Register(transfer_reg)),
  ])
  assert_eq(@vcode.allocation_edit_moves(function, allocation, add, After), [
    ParallelMove(I64, Register(transfer_reg), Stack(result_slot)),
  ])
  @vcode.verify_allocated(function, allocation)
}

///|
test "Allocation checker rejects a live reference in a clobbered integer register" {
  let builder : @vcode.Builder[TestInst] = Builder("clobber", [GcRef64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  let (call, _) = builder.append_body(
    entry,
    Add,
    [],
    [],
    [PhysicalReg(0, Int)],
    @vcode.InstructionMetadata::empty(),
  )
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(value)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  allocation.assign_value(value, Register(PhysicalReg(0, Int))) |> ignore
  allocation.assign_operand(return_inst, 0, PhysicalReg(0, Int)) |> ignore
  @vcode.verify_allocated(function, allocation) catch {
    error =>
      inspect(error, content="ClobberViolation(instruction=i0, value=v0)")
  }
  inspect(function.instruction_index(call).unwrap(), content="0")
}

///|
test "Allocation checker permits a late definition in a clobbered register" {
  let builder : @vcode.Builder[TestInst] = Builder("late_clobber_def", [])
  let entry = builder.entry_block()
  let (instruction, results) = builder.append_body(
    entry,
    Add,
    [],
    [@vcode.Output::fixed(I64, PhysicalReg(0, Int))],
    [PhysicalReg(0, Int)],
    @vcode.InstructionMetadata::empty(),
  )
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  allocation.assign_value(results[0], Register(PhysicalReg(0, Int))) |> ignore
  allocation.assign_operand(instruction, 0, PhysicalReg(0, Int)) |> ignore
  allocation.assign_operand(return_inst, 0, PhysicalReg(0, Int)) |> ignore
  inspect(@vcode.verify_allocated(function, allocation), content="()")
}

///|
test "Allocation checker rejects interfering values in one location" {
  let builder : @vcode.Builder[TestInst] = Builder("interference", [I64, I64])
  let entry = builder.entry_block()
  let lhs = builder.parameter(0)
  let rhs = builder.parameter(1)
  let (add, result) = builder.append_body(
    entry,
    Add,
    [@vcode.Input::any(lhs), @vcode.Input::any(rhs)],
    [@vcode.Output::any(I64)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(result[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  allocation.assign_value(lhs, Register(PhysicalReg(0, Int))) |> ignore
  allocation.assign_value(rhs, Register(PhysicalReg(0, Int))) |> ignore
  allocation.assign_value(result[0], Register(PhysicalReg(1, Int))) |> ignore
  allocation.assign_operand(add, 0, PhysicalReg(0, Int)) |> ignore
  allocation.assign_operand(add, 1, PhysicalReg(0, Int)) |> ignore
  allocation.assign_operand(add, 2, PhysicalReg(1, Int)) |> ignore
  allocation.assign_operand(return_inst, 0, PhysicalReg(1, Int)) |> ignore
  @vcode.verify_allocated(function, allocation) catch {
    error =>
      inspect(error, content="Interference(left=v0, right=v1, location=p0:int)")
  }
}

///|
test "Allocation checker keeps register-only and location-aware inputs distinct" {
  let builder : @vcode.Builder[TestInst] = Builder("operand_location", [I64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  let return_inst = builder.set_terminator(
    entry,
    Return,
    [@vcode.Input::any(value)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let slot = allocation.create_stack_slot(I64, 8, 8)
  allocation.assign_value(value, Stack(slot)) |> ignore
  allocation.assign_operand_location(return_inst, 0, Stack(slot)) |> ignore
  let error = try {
    @vcode.verify_allocated(function, allocation)
    "accepted"
  } catch {
    error => error.to_string()
  }
  inspect(
    error,
    content="RegisterConstraintViolation(instruction=i0, operand=0)",
  )
}

///|
test "Allocation checker requires and validates edge parallel moves" {
  let builder : @vcode.Builder[TestInst] = Builder("edge_move", [I64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  let exit = builder.create_block([I64])
  builder.set_terminator(
    entry,
    Jump,
    [],
    [Edge(exit, [value])],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let parameter = builder.block_parameter(exit, 0)
  let return_inst = builder.set_terminator(
    exit,
    Return,
    [@vcode.Input::any(parameter)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let source : @vcode.Location = Register(PhysicalReg(0, Int))
  let destination : @vcode.Location = Register(PhysicalReg(1, Int))
  allocation.assign_value(value, source) |> ignore
  allocation.assign_value(parameter, destination) |> ignore
  allocation.assign_operand(return_inst, 0, PhysicalReg(1, Int)) |> ignore
  @vcode.verify_allocated(function, allocation) catch {
    error => inspect(error, content="InvalidEdgeMove(index=-1)")
  }
  allocation.add_edit(
    @vcode.Edit::edge_move(entry, 0, value, source, destination),
  )
  |> ignore
  assert_eq(allocation.edge_edits_at(entry, 0).length(), 1)
  assert_true(allocation.edge_edits_at(entry, 1).is_empty())
  assert_eq(@vcode.allocation_edge_moves(function, allocation, entry, 0), [
    ParallelMove(I64, source, destination),
  ])
  let foreign = build_test_function()
  assert_true(allocation.edge_edits_at(foreign.entry_block(), 0).is_empty())
  @vcode.verify_allocated(function, allocation)
  inspect(
    allocation.summary(),
    content=(
      #|allocation edge_move
      #|  v0:i64 -> p0:int
      #|  v1:i64 -> p1:int
      #|  i1 operand0 -> p1:int
      #|  edge(block0, 0): move v0 p0:int -> p1:int
      #|
    ),
  )
}

///|
test "verifier checkpoints return structured stage errors" {
  let function = build_test_function()
  let allocation = @vcode.Allocation::for_function(function)
  @vcode.verify_allocated(function, allocation) catch {
    error => inspect(error, content="MissingValueLocation(value=v0)")
  }
  let frame = @vcode.FrameLayout(function, allocation, 16, 16)
  @vcode.verify_framed(function, allocation, frame) catch {
    error =>
      inspect(
        error,
        content="AllocationFailure(cause=MissingValueLocation(value=v0))",
      )
  }
  @vcode.verify_emission_input(function, allocation, frame) catch {
    error =>
      inspect(
        error,
        content="FrameFailure(cause=AllocationFailure(cause=MissingValueLocation(value=v0)))",
      )
  }
}

///|
test "Allocation mutation rejects foreign handles without changing data" {
  let function = build_test_function()
  let foreign = build_test_function()
  let allocation = @vcode.Allocation::for_function(function)
  let foreign_allocation = @vcode.Allocation::for_function(foreign)
  let foreign_slot = foreign_allocation.create_stack_slot(I64, 8, 8)
  assert_false(
    allocation.assign_value(
      foreign.value_at(0).unwrap(),
      Register(PhysicalReg(0, Int)),
    ),
  )
  assert_false(
    allocation.assign_operand(
      foreign.instruction_at(0).unwrap(),
      0,
      PhysicalReg(0, Int),
    ),
  )
  assert_false(
    allocation.assign_value(function.value_at(0).unwrap(), Stack(foreign_slot)),
  )
  assert_false(
    allocation.assign_operand_location(
      function.instruction_at(0).unwrap(),
      0,
      Stack(foreign_slot),
    ),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation sum
      #|
    ),
  )
}

///|
test "Builder rejects body instructions after a terminator without mutation" {
  let builder : @vcode.Builder[TestInst] = Builder("terminated", [])
  let entry = builder.entry_block()
  builder.set_terminator(
    entry,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  try
    builder.append_body(
      entry,
      Add,
      [],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
  catch {
    error => inspect(error, content="BlockAlreadyTerminated(block=block0)")
  } noraise {
    _ => fail("expected an instruction after a terminator to be rejected")
  }
  inspect(
    builder.finish().summary(),
    content=(
      #|vcode terminated()
      #|block0:
      #|  i0 Return
      #|
    ),
  )
}

///|
test "VCode preserves typed source trap safepoint and symbol metadata" {
  let builder : @vcode.Builder[TestInst] = Builder("metadata", [GcRef64])
  let entry = builder.entry_block()
  let root = builder.parameter(0)
  builder.append_body(
    entry,
    Call,
    [@vcode.Input::any(root)],
    [],
    [],
    InstructionMetadata(
      source=SourceLocation("fixture.wat", 7, 11),
      trap=MemoryOutOfBounds,
      safepoint=GcAndCancellation,
      live_gc_roots=[root],
      symbol=External(ExternalSymbol("runtime.grow")),
    ),
  )
  |> ignore
  builder.set_terminator(
    entry,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  @vcode.verify_selected(function)
  inspect(
    function.summary(),
    content=(
      #|vcode metadata(v0:gcref64)
      #|block0:
      #|  i0 Call uses=[v0:any@early] source={
      #|  file: "fixture.wat",
      #|  line: 7,
      #|  column: 11,
      #|  byte_offset: None,
      #|  inline_origin: None,
      #|} trap=MemoryOutOfBounds safepoint=GcAndCancellation roots=[v0] symbol=External({ name: "runtime.grow" })
      #|  i1 Return
      #|
    ),
  )
}

///|
test "selected allocation output rejects incomplete and invalid assignments" {
  let source : @vcode.Builder[Unit] = Builder("sink_validation", [I64])
  source.set_terminator(
    source.entry_block(),
    (),
    [@vcode.Input::any(source.parameter(0))],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let output = @vcode.AllocationBuilder::for_selected_function(source.finish())
  let location = @vcode.AllocationLocation::reg(PhysicalReg(0, Int))
  assert_true(output.finish_selected() is None)
  assert_false(output.assign_value(0, @vcode.AllocationLocation::spill(0)))
  assert_false(
    output.assign_value(
      0,
      @vcode.AllocationLocation::reg(PhysicalReg(0, FpVector)),
    ),
  )
  assert_true(output.assign_value(0, location))
  assert_true(output.finish_selected() is None)
  assert_false(output.assign_operand(0, 1, location))
  assert_true(output.assign_operand(0, 0, location))
  assert_true(output.finish_selected() is Some(_))
}

///|
test "allocation verification preserves aliases of parallel block parameters" {
  for used in [0, 1] {
    let builder : @vcode.Builder[TestInst] = Builder("phi_aliases", [I64])
    let entry = builder.entry_block()
    let source = builder.parameter(0)
    let exit = builder.create_block([I64, I64])
    builder.set_terminator(
      entry,
      Jump,
      [],
      [Edge(exit, [source, source])],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore
    let parameter = builder.block_parameter(exit, used)
    let ret = builder.set_terminator(
      exit,
      Return,
      [@vcode.Input::any(parameter)],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let function = builder.finish()
    let allocation = @vcode.Allocation::for_function(function)
    let register = @vcode.PhysicalReg(0, Int)
    for
      value in [
        source,
        builder.block_parameter(exit, 0),
        builder.block_parameter(exit, 1),
      ] {
      allocation.assign_value(value, Register(register)) |> ignore
    }
    allocation.assign_operand(ret, 0, register) |> ignore
    @vcode.verify_allocated(function, allocation)
  }
}

///|
test "safepoint lookup indexes interleaved roots without losing ownership or order" {
  let b : @vcode.Builder[TestInst] = Builder("root_lookup", [GcRef64, GcRef64])
  let a = b.parameter(0)
  let z = b.parameter(1)
  let entry = b.entry_block()
  let (first, _) = b.append_body(
    entry,
    Call,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let (second, _) = b.append_body(
    entry,
    Call,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let empty = b.set_terminator(
    entry,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = b.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let slot = allocation.create_stack_slot(GcRef64, 8, 8)
  let location = @vcode.Location::Stack(slot)
  assert_true(allocation.add_safepoint_root(first, a, location))
  assert_true(allocation.add_safepoint_root(second, z, location))
  assert_eq(allocation.safepoint_roots(first).map(root => root.0), [a])
  assert_true(allocation.add_safepoint_root(first, z, location))
  assert_eq(allocation.safepoint_roots(first).map(root => root.0), [a, z])
  assert_eq(allocation.safepoint_roots(second).map(root => root.0), [z])
  assert_eq(allocation.safepoint_roots(empty), [])
  let foreign_builder : @vcode.Builder[TestInst] = Builder("foreign", [])
  let foreign = foreign_builder.set_terminator(
    foreign_builder.entry_block(),
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  assert_eq(allocation.safepoint_roots(foreign), [])
  assert_false(allocation.add_safepoint_root(foreign, a, location))
  assert_eq(allocation.safepoint_roots(first).map(root => root.0), [a, z])
}

///|
fn detached_instruction() -> @vcode.Instruction raise @vcode.VCodeBuildError {
  build_test_function().instruction_at(0).unwrap()
}

///|
test "instruction handles retain ownership after function release and container transport" {
  let original = [detached_instruction()]
  let copied = original.copy()
  original.clear()
  let captured = detached_instruction()
  let retained = fn() { captured }
  // Each creating function is gone; no value or block handle keeps its owner
  // alive. New functions reuse index zero but must still reject these handles.
  for _ in 0..<128 {
    let function = build_test_function()
    for instruction in [copied[0], retained()] {
      assert_false(instruction == function.instruction_at(0).unwrap())
      assert_true(function.instruction_index(instruction) is None)
      assert_true(function.instruction(instruction) is None)
    }
  }
}

///|
test "read-only emission annotations preserve ownership and snapshot isolation" {
  let builder : @vcode.Builder[TestInst] = Builder("queries", [GcRef64])
  let root = builder.parameter(0)
  let source = @native.SourceLocation("queries.wat", 3, 9)
  let stack_map = @native.StackMapMetadata(0, argument_root_count=1)
  let (call, _) = builder.append_body(
    builder.entry_block(),
    Call,
    [@vcode.Input::any(root)],
    [],
    [],
    InstructionMetadata(
      source~,
      trap=MemoryOutOfBounds,
      safepoint=GcAndCancellation,
      live_gc_roots=[root],
      stack_map~,
    ),
  )
  let ret = builder.set_terminator(
    builder.entry_block(),
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let foreign : @vcode.Builder[TestInst] = Builder("foreign", [])
  let foreign_ret = foreign.set_terminator(
    foreign.entry_block(),
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let annotations = function.instruction_annotations(call).unwrap()
  assert_true(annotations.source() == Some(source))
  assert_true(annotations.trap() == Some(MemoryOutOfBounds))
  assert_true(annotations.safepoint() == Some(GcAndCancellation))
  assert_true(annotations.stack_map() == Some(stack_map))
  let empty = function.instruction_annotations(ret).unwrap()
  assert_true(empty.source() is None)
  assert_true(empty.trap() is None)
  assert_true(empty.safepoint() is None)
  assert_true(empty.stack_map() is None)
  assert_true(function.instruction_annotations(foreign_ret) is None)
  let snapshot = function.instruction_metadata(call).unwrap()
  snapshot.live_gc_roots.clear()
  assert_eq(
    function.instruction_metadata(call).unwrap().live_gc_roots.length(),
    1,
  )
  assert_true(
    function.instruction_metadata(call).unwrap().live_gc_roots[0] == root,
  )
  let detached = {
    let temporary : @vcode.Builder[TestInst] = Builder("detached", [])
    let instruction = temporary.set_terminator(
      temporary.entry_block(),
      Return,
      [],
      [],
      [],
      InstructionMetadata(source=SourceLocation("detached.wat", 5, 2)),
    )
    temporary.finish().instruction_annotations(instruction).unwrap()
  }
  assert_true(detached.source() == Some(SourceLocation("detached.wat", 5, 2)))
  assert_true(detached.trap() is None)
  assert_true(detached.safepoint() is None)
  assert_true(detached.stack_map() is None)
  @vcode.verify_selected(function)
}

///|
test "borrowed results remain stable across appends and owned results are independent" {
  let builder : @vcode.CheckedBuilder[TestInst] = CheckedBuilder("results", [])
  let block = builder.entry_block()
  let metadata = @vcode.InstructionMetadata::empty()
  let first = builder.append_unconstrained_results(
    block,
    Add,
    [],
    [I32, I64],
    metadata,
  )
  for _ in 0..<16 {
    builder.append_unconstrained_results(block, Add, [], [I32], metadata)
    |> ignore
  }
  let (inst, owned) = builder.append_body_unconstrained(
    block,
    Add,
    [],
    [I64],
    [],
    metadata,
  )
  let last = owned[0]
  owned.clear()
  builder.set_terminator(block, Return, [], [], [], metadata) |> ignore
  let function = builder.finish()
  assert_eq(first.length(), 2)
  assert_eq(function.value_type(first[0]), Some(I32))
  assert_eq(function.value_type(first[1]), Some(I64))
  assert_true(function.instruction_results(inst) == [last])
}

///|
test "allocation operand ranges keep implicit roots separate from the next instruction" {
  let builder : @vcode.Builder[Unit] = Builder("operand_ranges", [GcRef64])
  let entry = builder.entry_block()
  let root = builder.parameter(0)
  let (call, _) = builder.append_body(
    entry,
    (),
    [],
    [],
    [],
    @vcode.InstructionMetadata::safepoint([root]),
  )
  let ret = builder.set_terminator(
    entry,
    (),
    [@vcode.Input::any(root)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let home = @vcode.AllocationLocation::reg(PhysicalReg(0, Int))
  let other = @vcode.AllocationLocation::reg(PhysicalReg(1, Int))
  let explicit = @vcode.AllocationBuilder(function)
  assert_false(explicit.assign_operand(0, 0, home))
  assert_true(explicit.assign_operand(1, 0, other))
  assert_true(explicit.finish().allocated_operand_location_at(0, 0) is None)
  assert_true(explicit.assign_value(0, home))
  assert_true(explicit.finish_selected() is Some(_))
  let selected = @vcode.AllocationBuilder::for_selected_function(function)
  assert_true(selected.assign_operand(1, 0, other))
  assert_true(selected.assign_value(0, home))
  assert_false(
    selected.assign_operand(0, 0, @vcode.AllocationLocation::spill(0)),
  )
  assert_true(selected.finish_selected() is None)
  assert_true(selected.assign_operand(0, 0, home))
  assert_false(selected.assign_operand(0, 1, other))
  let output = selected.finish_selected().unwrap()
  assert_eq(output.allocated_operand_location_at(0, 0), Some(home))
  assert_true(output.operand_location(call, 0) is None)
  assert_eq(
    output.operand_location(ret, 0),
    Some(Register(PhysicalReg(1, Int))),
  )
}

///|
test "safepoint root membership includes the instruction, value and home" {
  let builder : @vcode.Builder[Unit] = Builder("roots", [GcRef64, GcRef64])
  let entry = builder.entry_block()
  let x = builder.parameter(0)
  let y = builder.parameter(1)
  let (first, _) = builder.append_body(
    entry,
    (),
    [],
    [],
    [],
    @vcode.InstructionMetadata::safepoint([x, y]),
  )
  let last = builder.set_terminator(
    entry,
    (),
    [],
    [],
    [],
    @vcode.InstructionMetadata::safepoint([x]),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let a = @vcode.Location::Register(PhysicalReg(0, Int))
  let b = @vcode.Location::Register(PhysicalReg(1, Int))
  allocation.assign_value(x, a) |> ignore
  allocation.assign_value(y, b) |> ignore
  allocation.add_safepoint_root(first, y, b) |> ignore
  allocation.add_safepoint_root(first, x, a) |> ignore
  allocation.add_safepoint_root(last, x, b) |> ignore
  try @vcode.verify_allocated(function, allocation) catch {
    MissingSafepointRoot(instruction~, value~) => {
      assert_eq(instruction, last)
      assert_eq(value, x)
    }
    error => fail("\{error}")
  } noraise {
    _ => fail("expected a missing root at the last instruction")
  }
  allocation.add_safepoint_root(last, x, a) |> ignore
  @vcode.verify_allocated(function, allocation)
  allocation.add_safepoint_root(last, y, b) |> ignore
  try @vcode.verify_allocated(function, allocation) catch {
    UnexpectedSafepointRoot(instruction~, value~) => {
      assert_eq(instruction, last)
      assert_eq(value, y)
    }
    error => fail("\{error}")
  } noraise {
    _ =>
      fail(
        "expected a root declared only at the first instruction to be rejected",
      )
  }
}
