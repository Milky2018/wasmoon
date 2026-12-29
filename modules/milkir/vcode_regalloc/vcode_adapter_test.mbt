///|
test "allocation environment owns its register lists" {
  let regs : Array[@vcode.PhysicalReg] = [PhysicalReg(0, Int)]
  let environment = @vcode_regalloc.VCodeAllocationEnvironment(regs, regs).with_fixed_operand_regs(
    regs,
  )
  regs.clear()
  environment.allocatable_regs().clear()
  environment.spill_scratch_regs().clear()
  environment.fixed_operand_regs().clear()
  let expected : Array[@vcode.PhysicalReg] = [PhysicalReg(0, Int)]
  assert_eq(environment.allocatable_regs(), expected)
  assert_eq(environment.spill_scratch_regs(), expected)
  assert_eq(environment.fixed_operand_regs(), expected)
}

///|
test "generic adapter allocates Target VCode without reading target instructions" {
  let builder : @vcode.Builder[Unit] = Builder("adapter", [I64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  let (_, results) = builder.append_body(
    entry,
    (),
    [@vcode.Input::any(value)],
    [@vcode.Output::any(I64)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    (),
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  let allocation = @vcode_regalloc.allocate_vcode(
    function,
    VCodeAllocationEnvironment([PhysicalReg(0, Int)], [PhysicalReg(1, Int)]),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation adapter
      #|  v0:i64 -> p0:int
      #|  v1:i64 -> p0:int
      #|  i0 operand0 -> p0:int
      #|  i0 operand1 -> p0:int
      #|  i1 operand0 -> p0:int
      #|
    ),
  )
}

///|
test "location-aware inputs remain in spill slots without scratch reloads" {
  let builder : @vcode.Builder[Unit] = Builder("location_aware_inputs", [
    I64,
    I64,
  ])
  let entry = builder.entry_block()
  builder.set_terminator(
    entry,
    (),
    [
      @vcode.Input::any_location(builder.parameter(0)),
      @vcode.Input::any_location(builder.parameter(1)),
    ],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    VCodeAllocationEnvironment([PhysicalReg(0, Int)], []),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation location_aware_inputs
      #|  v0:i64 -> p0:int
      #|  v1:i64 -> stack0:i64(size=8, align=8)
      #|  i0 operand0 -> p0:int
      #|  i0 operand1 -> stack0
      #|
    ),
  )
}

///|
test "floating-point and SIMD values share one physical register bank" {
  let builder : @vcode.Builder[Unit] = Builder("fp_vector_alias", [F64, V128])
  let entry = builder.entry_block()
  builder.append_body(
    entry,
    (),
    [
      @vcode.Input::any(builder.parameter(0)),
      @vcode.Input::any(builder.parameter(1)),
    ],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  builder.set_terminator(
    entry,
    (),
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    VCodeAllocationEnvironment(
      [PhysicalReg(0, FpVector), PhysicalReg(1, FpVector)],
      [PhysicalReg(2, FpVector)],
    ),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation fp_vector_alias
      #|  v0:f64 -> p0:fpvec
      #|  v1:v128 -> p1:fpvec
      #|  i0 operand0 -> p0:fpvec
      #|  i0 operand1 -> p1:fpvec
      #|
    ),
  )
}

///|
test "fixed operands are instruction-point constraints rather than value homes" {
  let builder : @vcode.Builder[Unit] = Builder("fixed_point", [I64, I64])
  let entry = builder.entry_block()
  let (_, results) = builder.append_body(
    entry,
    (),
    [
      @vcode.Input::fixed(builder.parameter(0), PhysicalReg(0, Int)),
      @vcode.Input::fixed(builder.parameter(1), PhysicalReg(2, Int)),
    ],
    [@vcode.Output::fixed(I64, PhysicalReg(0, Int))],
    [PhysicalReg(1, Int)],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    (),
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    VCodeAllocationEnvironment([PhysicalReg(0, Int), PhysicalReg(1, Int)], [
      PhysicalReg(2, Int),
    ]),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation fixed_point
      #|  v0:i64 -> p0:int
      #|  v1:i64 -> p1:int
      #|  v2:i64 -> p0:int
      #|  i0 operand0 -> p0:int
      #|  i0 operand1 -> p2:int
      #|  i0 operand2 -> p0:int
      #|  i1 operand0 -> p0:int
      #|  before(i0): move v1 p1:int -> p2:int
      #|
    ),
  )
}

///|
test "fixed-only operands do not become allocator scratch registers" {
  let home = @vcode.PhysicalReg(0, Int)
  let fixed_only = @vcode.PhysicalReg(2, Int)
  let builder : @vcode.Builder[Unit] = Builder("fixed_only_operand", [I64])
  let entry = builder.entry_block()
  builder.set_terminator(
    entry,
    (),
    [@vcode.Input::fixed(builder.parameter(0), fixed_only)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    @vcode_regalloc.VCodeAllocationEnvironment([home], []).with_fixed_operand_regs([
        fixed_only,
      ],
    ),
  )
  inspect(
    allocation.summary(),
    content=(
      #|allocation fixed_only_operand
      #|  v0:i64 -> p0:int
      #|  i0 operand0 -> p2:int
      #|  before(i0): move v0 p0:int -> p2:int
      #|
    ),
  )
}

///|
test "generic adapter validates selected VCode before allocation" {
  let builder : @vcode.Builder[Unit] = Builder("invalid_selected", [])
  let error = try {
    @vcode_regalloc.allocate_vcode(
      builder.finish(),
      VCodeAllocationEnvironment([], []),
    )
    |> ignore
    "accepted"
  } catch {
    error => error.to_string()
  }
  inspect(
    error,
    content="InvalidSelected(cause=MissingTerminator(block=block0))",
  )
}

///|
test "direct output preserves implicit GC operands and spilled root homes" {
  let builder : @vcode.Builder[Unit] = Builder("direct_gc_output", [
    GcRef64,
    I64,
    I64,
  ])
  let entry = builder.entry_block()
  let root = builder.parameter(0)
  let (call, _) = builder.append_body(
    entry,
    (),
    [],
    [],
    [PhysicalReg(0, Int)],
    @vcode.InstructionMetadata::safepoint([root]),
  )
  builder.set_terminator(
    entry,
    (),
    [
      @vcode.Input::any_location(root),
      @vcode.Input::any_location(builder.parameter(1)),
      @vcode.Input::any_location(builder.parameter(2)),
    ],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  let environment = @vcode_regalloc.VCodeAllocationEnvironment(
    [PhysicalReg(0, Int)],
    [PhysicalReg(1, Int)],
  )
  let session = @vcode_regalloc.AllocationSession()
  let checked = @vcode_regalloc.allocate_vcode(function, environment)
  let unchecked = session.allocate_selected_vcode(
    function,
    environment,
    verify=false,
  )
  assert_eq(checked.summary(), unchecked.summary())
  assert_true(checked.stack_slot_count() > 0)
  assert_eq(checked.safepoint_roots(call).length(), 1)
  // The call has no explicit operands: operand zero is the allocator's GC root.
  assert_true(checked.allocated_operand_location_at(0, 0) is Some(_))
  @vcode.verify_allocation_invariants(function, unchecked)
  let again = session.allocate_selected_vcode(function, environment)
  assert_eq(again.summary(), checked.summary())
}

///|
test "only returns-twice calls isolate a spill needed on the second return" {
  let builder : @vcode.Builder[Bool] = Builder("second_return", [I64])
  let saved = builder.parameter(0)
  let entry = builder.entry_block()
  let body = builder.create_block([])
  let handler = builder.create_block([])
  let metadata = @vcode.InstructionMetadata::empty()
  builder.append_body(entry, true, [], [], [], metadata) |> ignore
  builder.set_terminator(
    entry,
    false,
    [],
    [Edge(body, []), Edge(handler, [])],
    [],
    metadata,
  )
  |> ignore
  let (_, results) = builder.append_body(
    body,
    false,
    [],
    [@vcode.Output::any_location(I64)],
    [],
    metadata,
  )
  builder.set_terminator(
    body,
    false,
    [@vcode.Input::any_location(results[0])],
    [],
    [],
    metadata,
  )
  |> ignore
  builder.set_terminator(
    handler,
    false,
    [@vcode.Input::any_location(saved)],
    [],
    [],
    metadata,
  )
  |> ignore
  let function = builder.finish()
  let environment = @vcode_regalloc.VCodeAllocationEnvironment([], [])
  let ordinary = @vcode_regalloc.allocate_vcode(function, environment)
  let twice = @vcode_regalloc.allocate_vcode(function, environment, returns_twice=op =>
    op)
  inspect(ordinary.stack_slot_count(), content="1")
  inspect(twice.stack_slot_count(), content="2")
}

///|
test "forced integer and vector spills retain byte sizes and alignments" {
  let builder : @vcode.Builder[Unit] = Builder("mixed_spill_layouts", [
    I64,
    V128,
  ])
  let integer = builder.parameter(0)
  let vector = builder.parameter(1)
  builder.set_terminator(
    builder.entry_block(),
    (),
    [@vcode.Input::any_location(integer), @vcode.Input::any_location(vector)],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  let allocation = @vcode_regalloc.allocate_vcode(
    function,
    VCodeAllocationEnvironment([], []),
  )
  guard allocation.value_location(integer) is Some(Stack(integer_slot)) else {
    fail("expected an integer spill")
  }
  guard allocation.value_location(vector) is Some(Stack(vector_slot)) else {
    fail("expected a vector spill")
  }
  assert_eq(allocation.stack_slot_count(), 2)
  assert_false(integer_slot == vector_slot)
  assert_eq(allocation.stack_slot_size(integer_slot), Some(8))
  assert_eq(allocation.stack_slot_alignment(integer_slot), Some(8))
  assert_eq(allocation.stack_slot_size(vector_slot), Some(16))
  assert_eq(allocation.stack_slot_alignment(vector_slot), Some(16))
}

///|
test "loop backedge keeps an unused parameter distinct at block entry" {
  let builder : @vcode.Builder[Unit] = Builder("backedge", [I64, I64])
  let header = builder.create_block([I64, I64])
  let preheader = builder.create_block([])
  let unused = builder.block_parameter(header, 0)
  let live = builder.block_parameter(header, 1)
  let metadata = @vcode.InstructionMetadata::empty()
  builder.set_terminator(
    builder.entry_block(),
    (),
    [],
    [Edge(preheader, [])],
    [],
    metadata,
  )
  |> ignore
  builder.set_terminator(
    preheader,
    (),
    [],
    [Edge(header, [builder.parameter(0), builder.parameter(1)])],
    [],
    metadata,
  )
  |> ignore
  builder.set_terminator(
    header,
    (),
    [@vcode.Input::any(live)],
    [Edge(header, [live, live])],
    [],
    metadata,
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    VCodeAllocationEnvironment([PhysicalReg(0, Int), PhysicalReg(1, Int)], [
      PhysicalReg(2, Int),
    ]),
  )
  assert_not_eq(
    allocation.value_location(unused),
    allocation.value_location(live),
  )
}

///|
test "both stateless entry points forward the home-read classifier" {
  let b : @vcode.Builder[Bool] = Builder("home_reads", [])
  let entry = b.entry_block()
  let header = b.create_block([])
  let exit = b.create_block([])
  let r0 = @vcode.PhysicalReg(0, Int)
  let meta = @vcode.InstructionMetadata::empty()
  let (def, values) = b.append_body(
    entry,
    false,
    [],
    [@vcode.Output::any(I64)],
    [],
    meta,
  )
  let read = @vcode.Input::any(values[0])
  b.set_terminator(entry, false, [], [Edge(header, [])], [], meta) |> ignore
  b.set_terminator(
    header,
    false,
    [read],
    [Edge(header, []), Edge(exit, [])],
    [],
    meta,
  )
  |> ignore
  b.append_body(exit, false, [], [], [r0], meta) |> ignore
  b.set_terminator(exit, true, [read], [], [], meta) |> ignore
  let function = b.finish()
  let environment = @vcode_regalloc.VCodeAllocationEnvironment([r0], [
    PhysicalReg(1, Int),
  ])
  let conservative = @vcode_regalloc.allocate_vcode(function, environment)
  assert_eq(conservative.edits_at(def, After).length(), 1)
  let allocation = @vcode_regalloc.allocate_vcode(function, environment, reads_value_homes=inst =>
    inst)
  assert_eq(allocation.edits_at(def, After).length(), 0)
  assert_eq(allocation.edge_edits_at(header, 1).length(), 1)
}

///|
test "a tied output inherits its input's fixed-only register" {
  let home = @vcode.PhysicalReg(0, Int)
  let fixed = @vcode.PhysicalReg(2, Int)
  let builder : @vcode.Builder[Unit] = Builder("fixed_tie", [I64])
  let entry = builder.entry_block()
  let (inst, results) = builder.append_body(
    entry,
    (),
    [@vcode.Input::fixed(builder.parameter(0), fixed)],
    [@vcode.Output::tied(I64, 0)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    (),
    [@vcode.Input::any(results[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let allocation = @vcode_regalloc.allocate_vcode(
    builder.finish(),
    @vcode_regalloc.VCodeAllocationEnvironment([home], []).with_fixed_operand_regs([
        fixed,
      ],
    ),
  )
  assert_eq(allocation.operand_location(inst, 0), Some(Register(fixed)))
  assert_eq(
    allocation.operand_location(inst, 1),
    allocation.operand_location(inst, 0),
  )
}

///|
test "both stateless entry points forward the reusable-inputs classifier" {
  let r0 = @vcode.PhysicalReg(0, Int)
  let r1 = @vcode.PhysicalReg(1, Int)
  let builder : @vcode.Builder[Int32] = Builder("reuse_inputs", [I64, I64])
  let entry = builder.entry_block()
  let (_, out) = builder.append_body(
    entry,
    1,
    [
      @vcode.Input::any(builder.parameter(0)),
      @vcode.Input::any(builder.parameter(1)),
    ],
    [@vcode.Output::any(I64)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  builder.set_terminator(
    entry,
    0,
    [@vcode.Input::any(out[0])],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  let environment = @vcode_regalloc.VCodeAllocationEnvironment([r0, r1], [])
  // Without reusable_inputs, r0 is free first and assigned to out[0].
  let plain = @vcode_regalloc.allocate_vcode(function, environment)
  assert_eq(plain.value_location(out[0]), Some(Register(r0)))
  // With reusable_inputs selecting input 1 (parameter 1 in r1), out[0] prefers r1.
  let hinted = @vcode_regalloc.allocate_vcode(function, environment, reusable_inputs=op => {
    if op == 1 {
      2
    } else {
      0
    }
  })
  assert_eq(hinted.value_location(out[0]), Some(Register(r1)))
}

//|

///|
test "allocation preserves a live value across a clobber in a reordered block" {
  let b : @vcode.Builder[Unit] = Builder("layout", [])
  let entry = b.entry_block()
  let middle = b.create_block([])
  let exit = b.create_block([])
  let meta = @vcode.InstructionMetadata::empty()
  let r0 = @vcode.PhysicalReg(0, Int)
  let (_, values) = b.append_body(
    entry,
    (),
    [],
    [@vcode.Output::any(I64)],
    [],
    meta,
  )
  let input = @vcode.Input::any(values[0])
  let last = b.set_terminator(exit, (), [input], [], [], meta)
  b.append_body(middle, (), [], [], [r0], meta) |> ignore
  b.set_terminator(entry, (), [], [Edge(middle, [])], [], meta) |> ignore
  b.set_terminator(middle, (), [], [Edge(exit, [])], [], meta) |> ignore
  let function = b.finish()
  function.set_layout([entry, exit, middle])
  let allocation = @vcode_regalloc.allocate_vcode(
    function,
    VCodeAllocationEnvironment([r0], [PhysicalReg(1, Int)]),
  )
  assert_true(allocation.operand_location(last, 0) is Some(Register(_)))
}
