///|
/// Force a spill home with a register fragment so the test exercises operand
/// assignment independently of spill heuristics.
fn loop_reload_positions(
  function : VerifierCfgView,
) -> Array[EditPosition] raise VerifyError {
  let reg : PhysicalReg = { id: 0, class: Int, }
  let environment = MachineEnv([reg], [])
  let plan = AllocationPlan(function.value_count)
  for id in 0..<function.value_count {
    plan.assign_value(
      { id, class: Int, },
      spill_location(plan.create_spill_slot(8, 8)),
    )
  }
  let (segments, by_value) = build_allocation_segments(
    build_function_live_ranges(function),
  )
  for i, segment in segments {
    let location : SegmentLocation = if segment.value.id == 0 {
      SegmentReg(reg)
    } else {
      SegmentSpill
    }
    segments[i] = { ..segment, location, }
  }
  let work = { sink: plan, edits: plan.edits, }
  assign_segment_operands(work, function, environment, segments, by_value)
  assign_edge_transfers(work, function)
  verify_function_allocation(function, environment, plan)
  plan.edits
  .filter(edit => {
    edit.from.is_spill() && edit.to.is_register() && edit.value.id == 0
  })
  .map(edit => edit.position)
}

///|
test "loop headers reload only on predecessors missing the split value" {
  let value : VirtualReg = { id: 0, class: Int, }
  let other : VirtualReg = { id: 1, class: Int, }
  let read = Operand::use_reg(value)
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[0], [1], [2]],
    operands: [[read], [read], []],
    successors: [[1], [2], [1]],
    entry_values: [value, other],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[]], [[]]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  debug_inspect(loop_reload_positions(function), content="[Before(0)]")
  function.operands[0] = []
  debug_inspect(
    loop_reload_positions(function),
    content="[Edge(source_block=0, successor_index=0)]",
  )
  function.operands[0] = [read]
  function.operands[2] = [
    Operand::use_reg(other).with_constraint(FixedReg({ id: 0, class: Int, })),
  ]
  debug_inspect(
    loop_reload_positions(function),
    content="[Before(0), Edge(source_block=2, successor_index=0)]",
  )
}

///|
test "loop parameter reloads its incoming argument on each iteration" {
  let parameter : VirtualReg = { id: 0, class: Int, }
  let argument : VirtualReg = { id: 1, class: Int, }
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[], [0], [1]],
    operands: [[Operand::use_reg(parameter)], [Operand::use_reg(parameter)]],
    successors: [[1], [2], [1]],
    entry_values: [argument],
    parameters: [[], [parameter], []],
    edge_arguments: [[[argument]], [[]], [[argument]]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  debug_inspect(loop_reload_positions(function), content="[Before(0)]")
}

///|
test "a register change across an edge forwards the value without stack traffic" {
  let value : VirtualReg = { id: 0, class: Int, }
  let source : PhysicalReg = { id: 1, class: Int, }
  let target : PhysicalReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0], [1]],
    operands: [
      [Operand::def(value).with_constraint(FixedReg(source))],
      [Operand::use_reg(value)],
    ],
    successors: [[1], []],
    entry_values: [],
    parameters: [[], []],
    edge_arguments: [[[]], []],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, spill_location(plan.create_spill_slot(8, 8)))
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    segments[i] = { ..segment, location: SegmentReg(target), }
  }
  let env = MachineEnv([source, target], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  verify_function_allocation(function, env, plan)
  assert_eq(plan.edits.length(), 1)
  let edit = plan.edits[0]
  assert_true(
    edit.from == reg_location(source) && edit.to == reg_location(target),
  )
  assert_true(edit.position == Edge(source_block=0, successor_index=0))
}

///|
test "a shared physical register forwards the resident's typed register view" {
  let v : VirtualReg = { id: 0, class: Float, }
  let x : VirtualReg = { id: 1, class: FpVector, }
  let f0 : PhysicalReg = { id: 0, class: Float, }
  let x0 : PhysicalReg = { id: 0, class: FpVector, }
  let x1 : PhysicalReg = { id: 1, class: FpVector, }
  let function : ClobberIndexTestFunction = {
    classes: [Float, FpVector],
    blocks: [[0, 1], [2]],
    successors: [[1], []],
    clobbers: [[], [], []],
    operands: [
      [Operand::def(v).with_constraint(FixedReg(f0))],
      [Operand::def(x).with_constraint(FixedReg(x0))],
      [Operand::use_reg(x)],
    ],
  }
  let plan = AllocationPlan(2)
  plan.assign_value(v, spill_location(plan.create_spill_slot(8, 8)))
  plan.assign_value(x, spill_location(plan.create_spill_slot(16, 16)))
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    segments[i] = {
      ..segment,
      location: SegmentReg(if segment.value == v { f0 } else { x1 }),
    }
  }
  let env = MachineEnv([f0, x0, x1], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  verify_function_allocation(function, env, plan)
  assert_eq(plan.edits.length(), 1)
  assert_eq(plan.edits[0].from, reg_location(x0))
  assert_eq(plan.edits[0].to, reg_location(x1))
}

///|
test "edge reloads preserve aliased sources of successor entry moves" {
  let v : VirtualReg = { id: 0, class: Float, }
  let x : VirtualReg = { id: 1, class: FpVector, }
  let f0 : PhysicalReg = { id: 0, class: Float, }
  let f2 : PhysicalReg = { id: 2, class: Float, }
  let x0 : PhysicalReg = { id: 0, class: FpVector, }
  let x1 : PhysicalReg = { id: 1, class: FpVector, }
  let function : ClobberIndexTestFunction = {
    classes: [Float, FpVector],
    blocks: [[0, 1], [2, 3, 4]],
    successors: [[1], []],
    clobbers: [[], [], [], [x0, x1], []],
    operands: [
      [Operand::def(v).with_constraint(FixedReg(f0))],
      [Operand::def(x).with_constraint(FixedReg(x1))],
      [
        Operand::use_reg(v).with_constraint(FixedReg(f2)),
        Operand::use_reg(x).with_constraint(FixedReg(x0)).with_timing(Late),
      ],
      [],
      [Operand::use_reg(x)],
    ],
  }
  let env = MachineEnv([f0, x0, x1], []).with_fixed_operand_regs([f2])
  allocate_function(function, env) |> ignore
}

///|
test "single-block spilled value reuses its resident register and drops dead spill" {
  let value : VirtualReg = { id: 0, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0, 1]],
    operands: [
      [Operand::def(value).with_constraint(FixedReg(r1))],
      [Operand::use_reg(value)],
    ],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, spill_location(plan.create_spill_slot(8, 8)))
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    segments[i] = { ..segment, location: SegmentSpill, }
  }
  let env = MachineEnv([r0, r1], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  verify_function_allocation(function, env, plan)
  assert_eq(plan.edits.length(), 0)
  assert_eq(plan.operand_location(1, 0), Some(reg_location(r1)))
}

///|
test "single-block fixed-register change forwards from resident register without stack traffic" {
  let value : VirtualReg = { id: 0, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0, 1]],
    operands: [
      [Operand::def(value).with_constraint(FixedReg(r1))],
      [Operand::use_reg(value).with_constraint(FixedReg(r0))],
    ],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, spill_location(plan.create_spill_slot(8, 8)))
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    segments[i] = { ..segment, location: SegmentSpill, }
  }
  let env = MachineEnv([r0, r1], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  verify_function_allocation(function, env, plan)
  assert_eq(plan.edits.length(), 1)
  assert_eq(plan.edits[0].from, reg_location(r1))
  assert_eq(plan.edits[0].to, reg_location(r0))
  assert_eq(plan.edits[0].position, Before(1))
}

///|
test "intra-block reload forwards without cycle across non-cyclic batch edits" {
  let v0 : VirtualReg = { id: 0, class: Int, }
  let v1 : VirtualReg = { id: 1, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[0, 1]],
    operands: [
      [Operand::def(v0).with_constraint(FixedReg(r1))],
      [
        Operand::use_reg(v0).with_constraint(FixedReg(r0)),
        Operand::use_reg(v1).with_constraint(FixedReg(r1)),
      ],
    ],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(2)
  let s0 = plan.create_spill_slot(8, 8)
  let s1 = plan.create_spill_slot(8, 8)
  plan.assign_value(v0, spill_location(s0))
  plan.assign_value(v1, spill_location(s1))
  plan.assign_operand(0, 0, reg_location(r1))
  plan.assign_operand(1, 0, reg_location(r0))
  plan.assign_operand(1, 1, reg_location(r1))
  plan.edits.push({
    value: v0,
    from: spill_location(s0),
    to: reg_location(r0),
    position: Before(1),
  })
  plan.edits.push({
    value: v1,
    from: spill_location(s1),
    to: reg_location(r1),
    position: Before(1),
  })
  let env = MachineEnv([r0, r1, r2], [])
  // Seed v0 residency in r1 at inst 0, then run place_split_transfers:
  // v1 writes r1 (src) while v0 targets r0 (no path back to r1), so v0 forwards.
  let edits_before = [
    {
      value: v0,
      from: reg_location(r1),
      to: spill_location(s0),
      position: After(0),
    },
    plan.edits[0],
    plan.edits[1],
  ]
  plan.edits.clear()
  plan.edits.append(edits_before)
  place_split_transfers(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    PhysicalRegisterIndex::for_session(
      AllocationSession(),
      env.allocatable_regs,
    ),
    [[]],
    [false],
    [0],
  )
  assert_true(
    plan.edits.any(edit => {
      edit.position == Before(1) &&
      edit.value == v0 &&
      edit.from == reg_location(r1) &&
      edit.to == reg_location(r0)
    }),
  )
  // Negative check: when another batch edit reads r0 and writes r1, forwarding
  // v0 from r1 -> r0 would form a cycle, so the stack reload must be preserved.
  plan.edits.clear()
  plan.edits.push({
    value: v0,
    from: reg_location(r1),
    to: spill_location(s0),
    position: After(0),
  })
  plan.edits.push({
    value: v0,
    from: spill_location(s0),
    to: reg_location(r0),
    position: Before(1),
  })
  plan.edits.push({
    value: v1,
    from: reg_location(r0),
    to: reg_location(r1),
    position: Before(1),
  })
  place_split_transfers(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    PhysicalRegisterIndex::for_session(
      AllocationSession(),
      env.allocatable_regs,
    ),
    [[]],
    [false],
    [0],
  )
  assert_true(
    plan.edits.any(edit => {
      edit.position == Before(1) &&
      edit.value == v0 &&
      edit.from == spill_location(s0) &&
      edit.to == reg_location(r0)
    }),
  )
}

///|
test "borrowed registers use LRU selection so interleaved spilled values stay cached" {
  let v0 : VirtualReg = { id: 0, class: Int, }
  let v1 : VirtualReg = { id: 1, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[0, 1, 2, 3]],
    operands: [
      [Operand::def(v0)],
      [Operand::def(v1)],
      [Operand::use_reg(v0)],
      [Operand::use_reg(v1)],
    ],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(2)
  plan.assign_value(v0, spill_location(plan.create_spill_slot(8, 8)))
  plan.assign_value(v1, spill_location(plan.create_spill_slot(8, 8)))
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    segments[i] = { ..segment, location: SegmentSpill, }
  }
  let env = MachineEnv([r0, r1], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  verify_function_allocation(function, env, plan)
  // Both v0 and v1 should stay resident in r0 and r1 without stack reloads.
  assert_false(
    plan.edits.any(edit => edit.from.is_spill() && edit.to.is_register()),
  )
  assert_not_eq(plan.operand_location(2, 0), plan.operand_location(3, 0))
}

///|
test "hoisting an entry reload updates incoming residency for later batch reloads" {
  let v_a : VirtualReg = { id: 0, class: Int, }
  let v_b : VirtualReg = { id: 1, class: Int, }
  let v_c : VirtualReg = { id: 2, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 3,
    blocks: [[0, 1], [2], [3]],
    operands: [
      [Operand::def(v_b).with_constraint(FixedReg(r2))],
      [Operand::def(v_a).with_constraint(FixedReg(r0))],
      [Operand::def(v_a).with_constraint(FixedReg(r0))],
      [
        Operand::use_reg(v_b).with_constraint(FixedReg(r0)),
        Operand::use_reg(v_a).with_constraint(FixedReg(r1)),
        Operand::use_reg(v_c).with_constraint(FixedReg(r2)),
      ],
    ],
    successors: [[2], [2], []],
    entry_values: [v_c],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[]], []],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(3)
  let s_a = plan.create_spill_slot(8, 8)
  let s_b = plan.create_spill_slot(8, 8)
  let s_c = plan.create_spill_slot(8, 8)
  plan.assign_value(v_a, spill_location(s_a))
  plan.assign_value(v_b, spill_location(s_b))
  plan.assign_value(v_c, spill_location(s_c))
  plan.assign_operand(0, 0, reg_location(r2))
  plan.assign_operand(1, 0, reg_location(r0))
  plan.assign_operand(2, 0, reg_location(r0))
  plan.assign_operand(3, 0, reg_location(r0))
  plan.assign_operand(3, 1, reg_location(r1))
  plan.assign_operand(3, 2, reg_location(r2))
  // block0 exits with r0=v_a, r2=v_b. block1 exits with r0=v_a.
  // At block2 entry (inst 3):
  // - v_b (s_b -> r0) hoists to incoming edges (edge0 copies r2 -> r0, edge1 reloads s_b -> r0).
  // - v_a (s_a -> r1) stays in Before(3) because v_c reads r1 (r1 -> r2).
  // Updating incoming[block2][r0] = v_b prevents v_a from forwarding from stale r0.
  plan.edits.push({
    value: v_b,
    from: reg_location(r2),
    to: spill_location(s_b),
    position: After(0),
  })
  plan.edits.push({
    value: v_a,
    from: reg_location(r0),
    to: spill_location(s_a),
    position: After(1),
  })
  plan.edits.push({
    value: v_b,
    from: spill_location(s_b),
    to: reg_location(r0),
    position: Before(3),
  })
  plan.edits.push({
    value: v_a,
    from: spill_location(s_a),
    to: reg_location(r1),
    position: Before(3),
  })
  plan.edits.push({
    value: v_c,
    from: reg_location(r1),
    to: reg_location(r2),
    position: Before(3),
  })
  let env = MachineEnv([r0, r1, r2], [])
  place_split_transfers(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    PhysicalRegisterIndex::for_session(
      AllocationSession(),
      env.allocatable_regs,
    ),
    [[2], [2], []],
    [false, true, true],
    [0, 0, 0],
  )
  assert_true(
    plan.edits.any(edit => {
      edit.position == Edge(source_block=0, successor_index=0) &&
      edit.value == v_b &&
      edit.from == reg_location(r2) &&
      edit.to == reg_location(r0)
    }),
  )
  assert_true(
    plan.edits.any(edit => {
      edit.position == Before(3) &&
      edit.value == v_a &&
      edit.from == spill_location(s_a) &&
      edit.to == reg_location(r1)
    }),
  )
}

///|
priv struct ReusableBorrowTestFunction {
  cfg : VerifierCfgView
  reusable : Array[Int32]
  clobbers : Array[Array[PhysicalReg]]
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_count(self) {
  FunctionView::block_count(self.cfg)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_id_at(
  self,
  block,
) {
  FunctionView::block_id_at(self.cfg, block)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_successor_count(
  self,
  block,
) {
  FunctionView::block_successor_count(self.cfg, block)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_successor_at(
  self,
  block,
  index,
) {
  FunctionView::block_successor_at(self.cfg, block, index)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_parameter_count(
  self,
  block,
) {
  FunctionView::block_parameter_count(self.cfg, block)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_parameter_at(
  self,
  block,
  index,
) {
  FunctionView::block_parameter_at(self.cfg, block, index)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn edge_argument_count(
  self,
  block,
  successor,
) {
  FunctionView::edge_argument_count(self.cfg, block, successor)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn edge_argument_at(
  self,
  block,
  successor,
  index,
) {
  FunctionView::edge_argument_at(self.cfg, block, successor, index)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_instruction_count(
  self,
  block,
) {
  FunctionView::block_instruction_count(self.cfg, block)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn block_instruction_at(
  self,
  block,
  index,
) {
  FunctionView::block_instruction_at(self.cfg, block, index)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn entry_value_count(self) {
  FunctionView::entry_value_count(self.cfg)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn entry_value_at(
  self,
  index,
) {
  FunctionView::entry_value_at(self.cfg, index)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn value_count(self) {
  FunctionView::value_count(self.cfg)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn value_class(
  self,
  value,
) {
  FunctionView::value_class(self.cfg, value)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn value_spill_size(
  self,
  value,
) {
  FunctionView::value_spill_size(self.cfg, value)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn value_spill_alignment(
  self,
  value,
) {
  FunctionView::value_spill_alignment(self.cfg, value)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn values_share_spill_slot(
  self,
  lhs,
  rhs,
) {
  FunctionView::values_share_spill_slot(self.cfg, lhs, rhs)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn instruction_operands(
  self,
  instruction,
) {
  FunctionView::instruction_operands(self.cfg, instruction)
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn instruction_clobbers(
  self,
  instruction,
) {
  self.clobbers[instruction][:]
}

///|
impl FunctionView for ReusableBorrowTestFunction with fn instruction_reusable_inputs(
  self,
  instruction,
) {
  self.reusable[instruction]
}

///|
test "two-address borrow preference ignores non-allocatable fixed input registers" {
  let v0 : VirtualReg = { id: 0, class: Int, }
  let v1 : VirtualReg = { id: 1, class: Int, }
  let v_live : VirtualReg = { id: 2, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let fixed : PhysicalReg = { id: 1, class: Int, }
  let function : ReusableBorrowTestFunction = {
    cfg: {
      value_count: 3,
      blocks: [[0, 1, 2, 3, 4]],
      operands: [
        [Operand::def(v0)],
        [Operand::def(v_live).with_constraint(FixedReg(r0))],
        [
          Operand::use_reg(v0).with_constraint(FixedReg(fixed)),
          Operand::def(v1),
        ],
        [Operand::use_reg(v1)],
        [Operand::use_reg(v_live)],
      ],
      successors: [[]],
      entry_values: [],
      parameters: [[]],
      edge_arguments: [[]],
      successor_queries: Ref(0),
      block_visits: Ref(0),
    },
    reusable: [0, 0, 1, 0, 0],
    clobbers: [[], [], [fixed], [], []],
  }
  let env = MachineEnv([r0], []).with_fixed_operand_regs([fixed])
  let plan = allocate_function(function, env)
  // v1 has AnyReg constraint and must borrow allocatable r0 rather than clobbered fixed.
  assert_eq(plan.operand_location(2, 1), Some(reg_location(r0)))
}

///|
test "entry reload follows each missing edge through an empty block" {
  let value : VirtualReg = { id: 0, class: Int, }
  let read = Operand::use_reg(value)
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0], [1], [], [2]],
    operands: [[], [read], [read]],
    successors: [[1, 2], [3], [3, 3], []],
    entry_values: [value],
    parameters: [[], [], [], []],
    edge_arguments: [[[], []], [[]], [[], []], []],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  debug_inspect(
    loop_reload_positions(function),
    content=(
      #|[
      #|  Before(1),
      #|  Edge(source_block=2, successor_index=0),
      #|  Edge(source_block=2, successor_index=1),
      #|]
    ),
  )
}
