///|
fn SparseVRegSet::to_sorted_array(self : SparseVRegSet) -> Array[Int32] {
  let values = []
  self.write_sorted_values(values)
  values
}

///|
impl Debug for ProgramPoint with fn to_repr(self) {
  Repr::record({ "block": Repr(self.block), "inst": Repr(self.inst) })
}

///|
impl Debug for ProgramRange with fn to_repr(self) {
  Repr::record({ "start": Repr(self.start), "end": Repr(self.end) })
}

///|
fn UsePosition::with_preference(
  self : UsePosition,
  preference : PhysicalReg?,
) -> UsePosition {
  { ..self, preference: UsePreference::from_option(preference), }
}

///|
test "live range lookup uses a direct per-class dense index" {
  let ranges = LiveRangeSet([])
  let int_reg : VirtualReg = { id: 4096, class: Int, }
  let float_reg : VirtualReg = { id: 4096, class: Float, }
  ranges.add_range(LiveRange(0, int_reg))
  ranges.add_range(LiveRange(1, float_reg))
  let missing_values : Array[VirtualReg] = [
    { id: -1, class: Int, },
    { id: 0, class: Int, },
    { id: 4097, class: Int, },
    { id: 4096, class: Vector, },
  ]
  for missing in missing_values {
    assert_true(ranges.get_by_vreg(missing) is None)
  }
  debug_inspect(
    (
      ranges.int_ranges_by_id.length(),
      ranges.float_ranges_by_id.length(),
      ranges.vector_ranges_by_id.length(),
      ranges.get_by_vreg(int_reg).map(range => range.id),
      ranges.get_by_vreg(float_reg).map(range => range.id),
    ),
    content="(4097, 4097, 0, Some(0), Some(1))",
  )
}

///|
test "sparse vreg set promotes and unions high virtual register ids" {
  let left = SparseVRegSet()
  for id in [0, 64, 128, 192, 256, 320, 384, 448, 512] {
    left.set(id, true)
  }
  let right = SparseVRegSet()
  right.set(1_000_000, true)
  right.set(128, true)
  inspect(left.union_with(right), content="true")
  inspect(left.union_with(right), content="false")
  debug_inspect(
    left.to_sorted_array(),
    content="[0, 64, 128, 192, 256, 320, 384, 448, 512, 1000000]",
  )
  left.set(1_000_000, false)
  debug_inspect(
    left.to_sorted_array(),
    content="[0, 64, 128, 192, 256, 320, 384, 448, 512]",
  )
}

///|
test "sparse live sets preserve defs and successor propagation" {
  let cfg : DenseCfgEdges = { preds: [[], [0], [1]], succs: [[1], [2], []], }
  let defs = [SparseVRegSet(), SparseVRegSet(), SparseVRegSet()]
  let live_in = [SparseVRegSet(), SparseVRegSet(), SparseVRegSet()]
  defs[0].set(1_000_000, true)
  live_in[2].set(1_000_000, true)
  let sets = propagate_live_sets([0, 1, 2], cfg, defs, live_in)
  debug_inspect(
    live_in.map(set => set.to_sorted_array()),
    content="[[], [1000000], [1000000]]",
  )
  debug_inspect(
    sets.map(set => set.to_sorted_array()),
    content="[[1000000], [1000000], []]",
  )
}

///|
test "sparse live sets cover diamond loop and unreachable CFG regions" {
  let cfg : DenseCfgEdges = {
    preds: [[], [0, 3], [0], [1, 2], []],
    succs: [[1, 2], [3], [3], [1], []],
  }
  let defs = [
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
  ]
  let live_in = [
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
    SparseVRegSet(),
  ]
  defs[0].set(7, true)
  live_in[3].set(7, true)
  live_in[4].set(1_000_000, true)
  let sets = propagate_live_sets([0, 2, 1, 3, 4], cfg, defs, live_in)
  debug_inspect(
    live_in.map(set => set.to_sorted_array()),
    content="[[], [7], [7], [7], [1000000]]",
  )
  debug_inspect(
    sets.map(set => set.to_sorted_array()),
    content="[[7], [7], [7], [7], []]",
  )
}

///|
test "compute sparse live sets over reusable CFG model" {
  let cfg : DenseCfgEdges = { preds: [[], [0], [1]], succs: [[1], [2], []], }
  let defs = [SparseVRegSet(), SparseVRegSet(), SparseVRegSet()]
  let live_in = [SparseVRegSet(), SparseVRegSet(), SparseVRegSet()]
  defs[0].set(0, true)
  live_in[1].set(1, true)
  live_in[2].set(0, true)
  let live_sets = propagate_live_sets([0, 1, 2], cfg, defs, live_in)
  debug_inspect(
    live_in.map(set => set.to_sorted_array()),
    content="[[1], [0, 1], [0]]",
  )
  debug_inspect(
    live_sets.map(set => set.to_sorted_array()),
    content="[[0, 1], [0], []]",
  )
}

///|
test "program point ordering is lexicographic across large blocks" {
  inspect(
    ProgramPoint(0, 1_500_000).compare_with_order(ProgramPoint(1, 0), [0, 1]),
    content="-1",
  )
}

///|
test "instruction edit resolution preserves position order and edge edits" {
  let plan = AllocationPlan(4)
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let v0 : VirtualReg = { id: 0, class: Int, }
  let v1 : VirtualReg = { id: 1, class: Int, }
  let v2 : VirtualReg = { id: 2, class: Int, }
  plan.add_edit({
    value: v0,
    from: reg_location(r0),
    to: reg_location(r1),
    position: Before(2),
  })
  plan.add_edit({
    value: v1,
    from: reg_location(r1),
    to: reg_location(r2),
    position: After(0),
  })
  plan.add_edit({
    value: v2,
    from: reg_location(r2),
    to: reg_location(r0),
    position: Before(1),
  })
  plan.add_edit({
    value: v0,
    from: reg_location(r0),
    to: reg_location(r1),
    position: Before(2),
  })
  plan.add_edit({
    value: v1,
    from: reg_location(r1),
    to: reg_location(r0),
    position: Edge(source_block=3, successor_index=1),
  })
  let work = { sink: plan, edits: plan.edits.copy(), }
  plan.edits.clear()
  resolve_instruction_edits(work, MachineEnv([r0, r1, r2], [r2]))
  debug_inspect(
    plan.edits(),
    content=(
      #|[
      #|  {
      #|    value: { id: 0, class: Int },
      #|    from: Reg(p0:int),
      #|    to: Reg(p1:int),
      #|    position: Before(2),
      #|  },
      #|  {
      #|    value: { id: 1, class: Int },
      #|    from: Reg(p1:int),
      #|    to: Reg(p2:int),
      #|    position: After(0),
      #|  },
      #|  {
      #|    value: { id: 2, class: Int },
      #|    from: Reg(p2:int),
      #|    to: Reg(p0:int),
      #|    position: Before(1),
      #|  },
      #|  {
      #|    value: { id: 1, class: Int },
      #|    from: Reg(p1:int),
      #|    to: Reg(p0:int),
      #|    position: Edge(source_block=3, successor_index=1),
      #|  },
      #|]
    ),
  )
}

///|
priv struct VerifierCfgView {
  value_count : Int32
  blocks : Array[Array[Int32]]
  operands : Array[Array[Operand]]
  successors : Array[Array[Int32]]
  entry_values : Array[VirtualReg]
  parameters : Array[Array[VirtualReg]]
  edge_arguments : Array[Array[Array[VirtualReg]]]
  successor_queries : Ref[Int32]
  block_visits : Ref[Int32]
}

///|
impl FunctionView for VerifierCfgView with fn value_count(self) -> Int32 {
  self.value_count
}

///|
impl FunctionView for VerifierCfgView with fn value_class(_self, _value) -> RegClass {
  Int
}

///|
impl FunctionView for VerifierCfgView with fn value_spill_size(_self, _value) -> Int32 {
  8
}

///|
impl FunctionView for VerifierCfgView with fn value_spill_alignment(
  _self,
  _value,
) -> Int32 {
  8
}

///|
impl FunctionView for VerifierCfgView with fn values_share_spill_slot(
  _self,
  _lhs,
  _rhs,
) -> Bool {
  true
}

///|
impl FunctionView for VerifierCfgView with fn entry_value_count(self) -> Int32 {
  self.entry_values.length()
}

///|
impl FunctionView for VerifierCfgView with fn entry_value_at(self, parameter) -> VirtualReg {
  self.entry_values[parameter]
}

///|
impl FunctionView for VerifierCfgView with fn block_count(self) -> Int32 {
  self.blocks.length()
}

///|
impl FunctionView for VerifierCfgView with fn block_id_at(_self, block) -> Int32 {
  block
}

///|
impl FunctionView for VerifierCfgView with fn block_parameter_count(self, block) -> Int32 {
  self.parameters[block].length()
}

///|
impl FunctionView for VerifierCfgView with fn block_parameter_at(
  self,
  block,
  parameter,
) -> VirtualReg {
  self.parameters[block][parameter]
}

///|
impl FunctionView for VerifierCfgView with fn block_instruction_count(
  self,
  block,
) -> Int32 {
  self.block_visits.val = self.block_visits.val + 1
  self.blocks[block].length()
}

///|
impl FunctionView for VerifierCfgView with fn block_instruction_at(
  self,
  block,
  instruction,
) -> Int32 {
  self.blocks[block][instruction]
}

///|
impl FunctionView for VerifierCfgView with fn block_successor_count(self, block) -> Int32 {
  self.successor_queries.val = self.successor_queries.val + 1
  self.successors[block].length()
}

///|
impl FunctionView for VerifierCfgView with fn block_successor_at(
  self,
  block,
  successor,
) -> Int32 {
  self.successors[block][successor]
}

///|
impl FunctionView for VerifierCfgView with fn edge_argument_count(
  self,
  block,
  successor,
) -> Int32 {
  self.edge_arguments[block][successor].length()
}

///|
impl FunctionView for VerifierCfgView with fn edge_argument_at(
  self,
  block,
  successor,
  argument,
) -> VirtualReg {
  self.edge_arguments[block][successor][argument]
}

///|
impl FunctionView for VerifierCfgView with fn instruction_operands(
  self,
  instruction,
) -> ArrayView[Operand] {
  self.operands[instruction][:]
}

///|
impl FunctionView for VerifierCfgView with fn instruction_clobbers(
  _self,
  _instruction,
) -> ArrayView[PhysicalReg] {
  let empty : Array[PhysicalReg] = []
  empty[:]
}

///|
test "liveness coalesces contiguous cross-block fragments" {
  let value : VirtualReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0], [1], [2]],
    operands: [[], [], [Operand::use_reg(value)]],
    successors: [[1], [2], []],
    entry_values: [value],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[]], []],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let range = build_function_live_ranges(function).get_by_vreg(value).unwrap()
  inspect(range.fragment_count, content="1")
  debug_inspect(
    range.fragment_at(0),
    content=(
      #|{ start: { block: 0, inst: -1 }, end: { block: 2, inst: 0 } }
    ),
  )
}

///|
test "live range growth preserves sorted uses and merges the last fragment" {
  let ranges = LiveRangeSet([1, 0])
  let v : VirtualReg = { id: 0, class: Int, }
  let live = find_or_create_live_range(ranges, v)
  live.add_use(UsePosition(ProgramPoint(0, 2), LiveUse, AnyLocation))
  live.add_use(UsePosition(ProgramPoint(1, 5), LiveDef, AnyReg))
  live.sort_uses(ranges.block_order)
  assert_true(live.use_at(0).kind is LiveDef)
  live.add_use(UsePosition(ProgramPoint(1, 7), LiveUseDef, PreservedHome))
  live.sort_uses(ranges.block_order)
  assert_eq(live.use_count, 3)
  assert_eq(live.use_at(0).point, ProgramPoint(1, 5))
  assert_true(live.use_at(1).constraint is PreservedHome)
  assert_true(live.use_at(2).constraint is AnyLocation)
  add_live_range_fragment(ranges, v, ProgramPoint(0, 1), ProgramPoint(0, 2))
  add_live_range_fragment(ranges, v, ProgramPoint(1, 7), ProgramPoint(1, 9))
  add_live_range_fragment(ranges, v, ProgramPoint(1, 5), ProgramPoint(1, 7))
  live.sort_ranges(ranges.block_order)
  assert_eq(live.fragment_count, 2)
  assert_eq(live.fragment_at(0).start, ProgramPoint(1, 5))
  assert_eq(live.fragment_at(0).end, ProgramPoint(1, 9))
  assert_eq(live.fragment_at(1).start, ProgramPoint(0, 1))
}

///|
test "liveness orders repeated definitions across out-of-order blocks" {
  let v : VirtualReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0], [1], [2, 3]],
    operands: [
      [],
      [Operand::use_reg(v)],
      [Operand::use_reg(v)],
      [Operand::def(v)],
    ],
    successors: [[2], [], [1]],
    entry_values: [v],
    parameters: [[], [], []],
    edge_arguments: [[[]], [], [[]]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let range = build_function_live_ranges(function).get_by_vreg(v).unwrap()
  debug_inspect(
    Array::makei(range.fragment_count, i => range.fragment_at(i)),
    content=(
      #|[
      #|  { start: { block: 0, inst: -1 }, end: { block: 2, inst: 0 } },
      #|  { start: { block: 2, inst: 3 }, end: { block: 1, inst: 0 } },
      #|]
    ),
  )
}

///|
test "mixed operands keep a spill resident across a redirected register definition" {
  let spilled : VirtualReg = { id: 0, class: Int, }
  let result : VirtualReg = { id: 1, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[0, 1]],
    operands: [
      [
        Operand::use_reg(spilled),
        Operand::def(result).with_constraint(FixedReg(r2)),
      ],
      [Operand::use_reg(result), Operand::use_reg(spilled)],
    ],
    successors: [[]],
    entry_values: [spilled],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(2)
  let slot = spill_location(plan.create_spill_slot(8, 8))
  plan.assign_value(spilled, slot)
  plan.assign_value(result, reg_location(r0))
  let (segments, by_value) = build_allocation_segments(
    build_function_live_ranges(function),
  )
  for id, segment in segments {
    let reg = if segment.value == spilled { r1 } else { r0 }
    segments[id] = { ..segment, location: SegmentReg(reg), }
  }
  let env = MachineEnv([r0, r1, r2], [])
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    env,
    segments,
    by_value,
  )
  verify_function_allocation(function, env, plan)
  assert_eq(plan.operand_location(1, 0), Some(reg_location(r0)))
  assert_eq(plan.operand_location(1, 1), Some(reg_location(r1)))
  assert_eq(plan.edits(), [
    { value: spilled, from: slot, to: reg_location(r1), position: Before(0), },
    {
      value: result,
      from: reg_location(r2),
      to: reg_location(r0),
      position: After(0),
    },
  ])
}

///|
test "operand assignment reuses a tied group's resident register" {
  let spilled : VirtualReg = { id: 0, class: Int, }
  let resident : VirtualReg = { id: 1, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 2,
    blocks: [[0]],
    operands: [
      [
        Operand::use_reg(spilled).with_constraint(AnyLocation).with_tie(0),
        Operand::def(resident).with_tie(0),
      ],
    ],
    successors: [[]],
    entry_values: [spilled],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(2)
  let slot = plan.create_spill_slot(8, 8)
  plan.assign_value(spilled, spill_location(slot))
  plan.assign_value(resident, reg_location(r0))
  let (segments, segments_by_value) = build_allocation_segments(
    build_function_live_ranges(function),
    allocatable=[r0],
  )
  for id, segment in segments {
    if segment.value == spilled {
      segments[id] = { ..segment, location: SegmentSpill, }
    } else if segment.value == resident {
      segments[id] = { ..segment, location: SegmentReg(r0), }
    }
  }
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    MachineEnv([r0], []),
    segments,
    segments_by_value,
  )
  verify_function_allocation(function, MachineEnv([r0], []), plan)
  debug_inspect(
    (plan.operand_location(0, 0), plan.operand_location(0, 1)),
    content=(
      #|(Some(Reg(p0:int)), Some(Reg(p0:int)))
    ),
  )
}

///|
fn verify_wrong_location(
  function : VerifierCfgView,
  def_instruction : Int32?,
  use_instruction : Int32,
) -> VerifyError? {
  let value : VirtualReg = { id: 0, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(r0))
  if def_instruction is Some(instruction) {
    plan.assign_operand(instruction, 0, reg_location(r0))
  }
  plan.assign_operand(use_instruction, 0, reg_location(r1))
  try {
    verify_function_allocation(function, MachineEnv([r0, r1], []), plan)
    None
  } catch {
    error => Some(error)
  }
}

///|
test "plan verifier rejects a spilled AnyReg operand" {
  let value : VirtualReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [[Operand::use_reg(value)]],
    successors: [[]],
    entry_values: [value],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  let slot = plan.create_spill_slot(8, 8)
  plan.assign_value(value, spill_location(slot))
  plan.assign_operand(0, 0, spill_location(slot))
  let error = try {
    verify_function_allocation(function, MachineEnv([], []), plan)
    None
  } catch {
    error => Some(error)
  }
  debug_inspect(
    error,
    content="Some(InvalidPlan(message=\"register-constrained operand allocated outside a register\"))",
  )
}

///|
test "plan verifier accepts a declared fixed-operand-only register" {
  let value : VirtualReg = { id: 0, class: Int, }
  let home : PhysicalReg = { id: 0, class: Int, }
  let edit_scratch : PhysicalReg = { id: 1, class: Int, }
  let fixed_only : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [[Operand::use_reg(value).with_constraint(FixedReg(fixed_only))]],
    successors: [[]],
    entry_values: [value],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(home))
  plan.assign_operand(0, 0, reg_location(fixed_only))
  plan.add_edit({
    value,
    from: reg_location(home),
    to: reg_location(fixed_only),
    position: Before(0),
  })
  verify_function_allocation(
    function,
    MachineEnv([home], [edit_scratch])
    .with_operand_scratch_regs([])
    .with_fixed_operand_regs([fixed_only]),
    plan,
  )
}

///|
test "plan verifier rejects an unconstrained operand in a fixed-only register" {
  let value : VirtualReg = { id: 0, class: Int, }
  let home : PhysicalReg = { id: 0, class: Int, }
  let fixed_only : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [[Operand::use_reg(value)]],
    successors: [[]],
    entry_values: [value],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(home))
  plan.assign_operand(0, 0, reg_location(fixed_only))
  plan.add_edit({
    value,
    from: reg_location(home),
    to: reg_location(fixed_only),
    position: Before(0),
  })
  let error = try {
    verify_function_allocation(
      function,
      MachineEnv([home], [])
      .with_operand_scratch_regs([])
      .with_fixed_operand_regs([fixed_only]),
      plan,
    )
    None
  } catch {
    error => Some(error)
  }
  debug_inspect(
    error,
    content="Some(InvalidPlan(message=\"illegal operand allocation location for v0\"))",
  )
}

///|
test "plan verifier always enters a self-looping entry block" {
  let value : VirtualReg = { id: 0, class: Int, }
  debug_inspect(
    verify_wrong_location(
      {
        value_count: 1,
        blocks: [[0]],
        operands: [[Operand::use_reg(value)]],
        successors: [[0]],
        entry_values: [value],
        parameters: [[]],
        edge_arguments: [[[]]],
        successor_queries: Ref(0),
        block_visits: Ref(0),
      },
      None,
      0,
    ),
    content=(
      #|Some(IncorrectValue(vreg={ id: 0, class: Int }, location=Reg(p1:int)))
    ),
  )
}

///|
test "plan verifier checks an unreachable cyclic component" {
  let value : VirtualReg = { id: 0, class: Int, }
  debug_inspect(
    verify_wrong_location(
      {
        value_count: 1,
        blocks: [[], [0, 1]],
        operands: [[Operand::def(value)], [Operand::use_reg(value)]],
        successors: [[], [1]],
        entry_values: [],
        parameters: [[], []],
        edge_arguments: [[], [[]]],
        successor_queries: Ref(0),
        block_visits: Ref(0),
      },
      Some(0),
      1,
    ),
    content=(
      #|Some(IncorrectValue(vreg={ id: 0, class: Int }, location=Reg(p1:int)))
    ),
  )
}

///|
test "plan verifier queries each block successor list once" {
  let successor_queries = Ref(0)
  let value : VirtualReg = { id: 0, class: Int, }
  let register : PhysicalReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[], [], [], []],
    operands: [],
    successors: [[1], [2], [3], []],
    entry_values: [value],
    parameters: [[], [], [], []],
    edge_arguments: [[[]], [[]], [[]], []],
    successor_queries,
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(register))
  verify_function_allocation(function, MachineEnv([register], []), plan)
  inspect(successor_queries.val, content="4")
}

///|
test "production fragments cache local allocation metadata" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let range = LiveRange(0, { id: 0, class: Int, })
  range.add_range(ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2)))
  range.add_range(ProgramRange(ProgramPoint(2, 0), ProgramPoint(2, 2)))
  range.add_use(
    UsePosition(ProgramPoint(0, 1), LiveUse, AnyReg).with_preference(Some(r1)),
  )
  range.add_use(
    UsePosition(ProgramPoint(2, 1), LiveUse, FixedReg(r0)).with_preference(
      Some(r0),
    ),
  )
  let ranges = LiveRangeSet([0, 1, 2])
  ranges.add_range(range)
  let (segments, _) = build_allocation_segments(ranges, allocatable=[r0, r1])
  debug_inspect(
    segments.map(segment => {
      (
        segment.weight,
        segment.fixed_hint is Preferred(_),
        segment.fixed_hint.as_option(),
        segment.preference_hint.as_option(),
      )
    }),
    content=(
      #|[
      #|  (667, false, None, Some(p1:int)),
      #|  (1000, true, Some(p0:int), Some(p0:int)),
      #|]
    ),
  )
}

///|
test "any-location definitions materialize in their stable home" {
  let value : VirtualReg = { id: 0, class: Int, }
  let register : PhysicalReg = { id: 0, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [[Operand::def(value).with_constraint(AnyLocation)]],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  let slot = plan.create_spill_slot(8, 8)
  plan.assign_value(value, spill_location(slot))
  let segments : Array[AllocationSegment] = [
    {
      value,
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(register),
    },
  ]
  assign_segment_operands(
    { sink: plan, edits: plan.edits, },
    function,
    MachineEnv([register], []),
    segments,
    [OneSegment(0)],
  )
  |> ignore
  debug_inspect(
    (plan.operand_location(0, 0), plan.edits()),
    content="(Some(Spill(0)), [])",
  )
}

///|
test "physical register index preserves classes and bounded fallback" {
  let int3 : PhysicalReg = { id: 3, class: Int, }
  let float3 : PhysicalReg = { id: 3, class: Float, }
  let dense_registers = [int3, float3]
  let session = AllocationSession()
  let dense = PhysicalRegisterIndex::for_session(session, dense_registers)
  let dense_int = dense.find(dense_registers, int3)
  let dense_float = dense.find(dense_registers, float3)
  let far : PhysicalReg = { id: 300, class: Int, }
  let fallback_registers = [far]
  let fallback = PhysicalRegisterIndex::for_session(session, fallback_registers)
  debug_inspect(
    (dense_int, dense_float, fallback.find(fallback_registers, far)),
    content="(Some(0), Some(1), Some(0))",
  )
}

///|
test "production register allocation index orders updates by range end" {
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 1, class: Int, },
      range: ProgramRange(ProgramPoint(0, 4), ProgramPoint(0, 6)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 8), ProgramPoint(0, 10)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 3, class: Int, },
      range: ProgramRange(ProgramPoint(0, 5), ProgramPoint(0, 7)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let allocations = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    [0, 1, 0, 0],
    Array::make(2, 0),
    [0],
  )
  allocations.insert(0, 2)
  allocations.insert(0, 0)
  debug_inspect(allocations.owner_is_contiguous(0), content="true")
  allocations.insert(0, 1)
  debug_inspect(allocations.owner_is_contiguous(0), content="false")
  let ordered : Array[Int32] = []
  let mut segment = allocations.seek(0, ProgramPoint(0, -1))
  while segment >= 0 {
    ordered.push(segment)
    segment = allocations.nodes[segment].next
  }
  debug_inspect(ordered, content="[0, 1, 2]")
  allocations.remove(0, 1)
  debug_inspect(allocations.owner_is_contiguous(0), content="true")
  allocations.insert(0, 3)
  debug_inspect(allocations.owner_is_contiguous(0), content="true")
  allocations.remove(0, 3)
  debug_inspect(allocations.owner_is_contiguous(0), content="true")
  ordered.clear()
  segment = allocations.seek(0, ProgramPoint(0, -1))
  while segment >= 0 {
    ordered.push(segment)
    segment = allocations.nodes[segment].next
  }
  debug_inspect(ordered, content="[0, 2]")
}

///|
/// ISS-370 regression: `index_plan_edits` buckets by position, and bucket
/// order must preserve the plan's edit order. The three moves below form a
/// dependency chain at one position — each requires the location produced by
/// the previous one — so any reordering inside the bucket fails verification
/// with `IncorrectValue`.
test "plan verifier applies same-position edits in plan order" {
  let value : VirtualReg = { id: 0, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [[Operand::use_reg(value)]],
    successors: [[]],
    entry_values: [value],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(r0))
  plan.add_edit({
    value,
    from: reg_location(r0),
    to: reg_location(r1),
    position: Before(0),
  })
  plan.add_edit({
    value,
    from: reg_location(r1),
    to: reg_location(r2),
    position: Before(0),
  })
  plan.add_edit({
    value,
    from: reg_location(r2),
    to: reg_location(r0),
    position: Before(0),
  })
  plan.assign_operand(0, 0, reg_location(r0))
  verify_function_allocation(function, MachineEnv([r0, r1, r2], []), plan)
}

///|
/// ISS-370 regression: reverse postorder is a topological order on an
/// acyclic CFG, so every join merges all of its incoming states before its
/// block is processed and the whole function verifies in one pass — each
/// block exactly once. The chain of diamonds below refines the dataflow
/// state at every join (each arm publishes the value in a different extra
/// register, and the meet drops it), which is the shape that made the
/// previous LIFO worklist reprocess the downstream chain once per join and
/// grow verification cost with nesting depth.
test "plan verifier processes a deep diamond join chain once per block" {
  let diamonds = 8
  let block_count = 3 * diamonds + 1
  let value : VirtualReg = { id: 0, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let registers : Array[PhysicalReg] = Array::makei(diamonds + 1, id => {
    id,
    class: Int,
  })
  let blocks : Array[Array[Int32]] = Array::makei(block_count, _ => [])
  let successors : Array[Array[Int32]] = Array::makei(block_count, _ => [])
  let parameters : Array[Array[VirtualReg]] = Array::makei(block_count, _ => [])
  let edge_arguments : Array[Array[Array[VirtualReg]]] = Array::makei(
    block_count,
    _ => [],
  )
  let plan = AllocationPlan(1)
  plan.assign_value(value, reg_location(r0))
  for i in 0..<diamonds {
    let top = 3 * i
    let left = 3 * i + 1
    let right = 3 * i + 2
    let join = 3 * i + 3
    successors[top] = [left, right]
    edge_arguments[top] = [[], []]
    successors[left] = [join]
    edge_arguments[left] = [[]]
    successors[right] = [join]
    edge_arguments[right] = [[]]
    // Only the right arm publishes the value in a per-diamond extra
    // register, so every join must drop it — and because the extra register
    // differs per level, a scheduler that enters a join with partial
    // predecessor state has to re-propagate the shrink one level at a time.
    plan.add_edit({
      value,
      from: reg_location(r0),
      to: reg_location(registers[i + 1]),
      position: Edge(source_block=right, successor_index=0),
    })
  }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks,
    operands: [],
    successors,
    entry_values: [value],
    parameters,
    edge_arguments,
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  verify_function_allocation(function, MachineEnv(registers, []), plan)
  inspect(function.block_visits.val, content="25")
  inspect(function.successor_queries.val, content="25")
}

///|
test "late reads see early definitions but precede late writes" {
  let early_value : VirtualReg = { id: 0, class: Int, }
  let prior : VirtualReg = { id: 1, class: Int, }
  let update : VirtualReg = { id: 2, class: Int, }
  let function : VerifierCfgView = {
    value_count: 3,
    blocks: [[], [0]],
    operands: [
      [
        Operand::use_reg(early_value).with_timing(Late),
        Operand::def(early_value).with_timing(Early),
        Operand::def(prior).with_timing(Late),
        Operand::use_reg(prior).with_timing(Late),
        { ..Operand::use_reg(update), role: UseDef, timing: Late, },
      ],
    ],
    successors: [[1], []],
    entry_values: [prior, update],
    parameters: [[], []],
    edge_arguments: [[[]], []],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let live_out = collect_function_liveness(function, LiveRangeSet([-1, -1]))
  assert_false(live_out[0].contains(early_value.id))
  assert_true(live_out[0].contains(prior.id))
  assert_true(live_out[0].contains(update.id))
}

///|
test "liveness records timing and preference while ties stay on source operands" {
  let value : VirtualReg = { id: 0, class: Int, }
  let preference : PhysicalReg = { id: 1, class: Int, }
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0]],
    operands: [
      [
        Operand::use_reg(value)
        .with_constraint(AnyLocation)
        .with_preference(preference)
        .with_tie(7)
        .with_timing(Late),
      ],
    ],
    successors: [[]],
    entry_values: [value],
    parameters: [[]],
    edge_arguments: [[]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let range = build_function_live_ranges(function).get_by_vreg(value).unwrap()
  let position = range.use_at(1)
  assert_true(position.kind is LiveUse)
  assert_eq(position.point, ProgramPoint(0, 1))
  assert_true(position.constraint is AnyLocation)
  assert_true(position.preference is Preferred(reg) && reg == preference)
  assert_eq(FunctionView::instruction_operands(function, 0)[0].tie_id, 7)
}

///|
test "natural program points preserve signed ordering and inclusive bounds" {
  let points = [
    ProgramPoint(-2_147_483_648, 2_147_483_647),
    ProgramPoint(-1, -1),
    ProgramPoint(0, -2_147_483_648),
    ProgramPoint(0, 2_147_483_647),
    ProgramPoint(1, -1),
    ProgramPoint(2_147_483_647, 0),
  ]
  for i in 0..<points.length() {
    for j in 0..<points.length() {
      let expected = if i < j { -1 } else if i > j { 1 } else { 0 }
      assert_eq(points[i].compare_with_order(points[j], []), expected)
    }
  }
  let range = ProgramRange(points[1], points[4])
  for i in 0..<points.length() {
    assert_eq(range.contains(points[i], []), i >= 1 && i <= 4)
  }
  // A caller-supplied block permutation must still override numeric order.
  inspect(
    ProgramPoint(0, 0).compare_with_order(ProgramPoint(1, 0), [1, 0]),
    content="1",
  )
}

///|
test "parallel phi arguments retain equivalent names in a shared home" {
  for used in [1, 2] {
    let value : VirtualReg = { id: 0, class: Int, }
    let left : VirtualReg = { id: 1, class: Int, }
    let right : VirtualReg = { id: 2, class: Int, }
    let r0 : PhysicalReg = { id: 0, class: Int, }
    let function : VerifierCfgView = {
      value_count: 3,
      blocks: [[], [0]],
      operands: [[Operand::use_reg(if used == 1 { left } else { right })]],
      successors: [[1], []],
      entry_values: [value],
      parameters: [[], [left, right]],
      edge_arguments: [[[value, value]], []],
      successor_queries: Ref(0),
      block_visits: Ref(0),
    }
    let plan = AllocationPlan(3)
    for v in [value, left, right] {
      plan.assign_value(v, reg_location(r0))
    }
    plan.assign_operand(0, 0, reg_location(r0))
    verify_function_allocation(function, MachineEnv([r0], []), plan)
  }
}

///|
test "parallel phi alias verification rejects different bits and overwritten aliases" {
  for overwritten in [false, true] {
    let source : VirtualReg = { id: 0, class: Int, }
    let other : VirtualReg = { id: 1, class: Int, }
    let left : VirtualReg = { id: 2, class: Int, }
    let right : VirtualReg = { id: 3, class: Int, }
    let r0 : PhysicalReg = { id: 0, class: Int, }
    let r1 : PhysicalReg = { id: 1, class: Int, }
    let function : VerifierCfgView = {
      value_count: 4,
      blocks: [[], if overwritten { [0, 1] } else { [0] }],
      operands: if overwritten {
        [[Operand::def(left)], [Operand::use_reg(right)]]
      } else {
        [[Operand::use_reg(right)]]
      },
      successors: [[1], []],
      entry_values: [source, other],
      parameters: [[], [left, right]],
      edge_arguments: [[[source, if overwritten { source } else { other }]], []],
      successor_queries: Ref(0),
      block_visits: Ref(0),
    }
    let plan = AllocationPlan(4)
    for value in [source, left, right] {
      plan.assign_value(value, reg_location(r0))
    }
    plan.assign_value(other, reg_location(r1))
    plan.assign_operand(0, 0, reg_location(r0))
    if overwritten {
      plan.assign_operand(1, 0, reg_location(r0))
    }
    let rejected = try {
      verify_function_allocation(function, MachineEnv([r0, r1], []), plan)
      false
    } catch {
      _ => true
    }
    assert_true(rejected)
  }
}

///|
test "aliased occupancy probes follow removals and reuse interior gaps" {
  let segments : Array[AllocationSegment] = Array::makei(5, id => {
    value: { id, class: Int, },
    range: ProgramRange(ProgramPoint(0, id * 3), ProgramPoint(0, id * 3 + 1)),
    uses: { start: 0, end: 0, },
    weight: 1,
    fixed_hint: NoPreference,
    preference_hint: NoPreference,
    location: Unassigned,
  })
  let index = RegisterAllocationIndex::for_session(
    AllocationSession(),
    2,
    segments,
    [0, 1, 2, 3, 4],
    Array::make(5, 0),
    [0],
    aliases=[(1, 0)],
  )
  for id in [4, 2, 0] {
    index.insert(0, id)
  }
  for id in [1, 3] {
    let gap = index.search(1, index.nodes[id].start)
    assert_eq(gap.first, id + 1)
    index.insert(1, id, parent=gap.parent)
    assert_eq(index.seek(0, ProgramPoint(0, id * 3 + 1)), id)
    index.remove(0, id)
    assert_eq(index.seek(1, ProgramPoint(0, id * 3)), id + 1)
  }
  index.remove(1, 4)
  assert_eq(index.seek(0, ProgramPoint(0, 12)), -1)
  index.remove(1, 0)
  assert_eq(index.seek(0, ProgramPoint(0, 0)), 2)
}

///|
test "ordered segment identities retain a shallow allocation index" {
  let count = 1024
  let segments : Array[AllocationSegment] = Array::makei(count, id => {
    value: { id, class: Int, },
    range: ProgramRange(ProgramPoint(0, id * 2), ProgramPoint(0, id * 2 + 1)),
    uses: { start: 0, end: 0, },
    weight: 1,
    fixed_hint: NoPreference,
    preference_hint: NoPreference,
    location: Unassigned,
  })
  for reversed in [false, true] {
    let index = RegisterAllocationIndex::for_session(
      AllocationSession(),
      1,
      segments,
      Array::makei(count, id => id),
      Array::make(count, 0),
      [0],
    )
    for ordinal in 0..<count {
      index.insert(0, if reversed { count - ordinal - 1 } else { ordinal })
    }
    let stack : Array[(Int32, Int32)] = [(index.roots[0], 1)]
    let mut depth = 0
    while stack.pop() is Some((node, current)) {
      depth = depth.max(current)
      if index.nodes[node].left >= 0 {
        stack.push((index.nodes[node].left, current + 1))
      }
      if index.nodes[node].right >= 0 {
        stack.push((index.nodes[node].right, current + 1))
      }
    }
    assert_true(depth <= 64)
    assert_eq(index.seek(0, ProgramPoint(0, 1)), 0)
    assert_eq(index.seek(0, ProgramPoint(0, 2)), 1)
    assert_eq(index.seek(0, ProgramPoint(0, count * 2)), -1)
    // Reinsert into interior gaps and at both ends using the probe's parent.
    for id in [0, 10, 11, 512, count - 1] {
      index.remove(0, id)
    }
    for id in [11, 512, 0, count - 1, 10] {
      let probe = index.search(0, index.nodes[id].start)
      assert_eq(probe.first, if id + 1 == count { -1 } else { id + 1 })
      assert_true(probe.parent >= 0)
      index.insert(0, id, parent=probe.parent)
    }
    let mut cursor = index.seek(0, ProgramPoint(0, -1))
    for id in 0..<count {
      assert_eq(cursor, id)
      assert_eq(index.nodes[cursor].previous, id - 1)
      cursor = index.nodes[cursor].next
    }
    assert_eq(cursor, -1)
    for id in 0..<count {
      index.remove(0, id)
    }
    assert_eq(index.roots[0], -1)
    assert_eq(index.seek(0, ProgramPoint(0, -1)), -1)
  }
}

///|
test "liveness visits disconnected chains and cycles without changing allocation order" {
  // Only 0 and 4 are reachable. The disconnected chain also enters 4.
  let cfg : DenseCfgEdges = {
    succs: [[4], [4], [1], [2], [], [6], [5]],
    preds: [[], [2], [3], [], [0, 1], [6], [5]],
  }
  let ranges = LiveRangeSet(Array::make(7, -1))
  let rpo = ranges.compute_block_order(cfg)
  assert_eq(rpo, [5, 6, 3, 2, 1, 0, 4])
  assert_eq(ranges.blocks_by_order, [0, 4, 1, 2, 3, 5, 6])
  assert_eq(ranges.loop_depths, Array::make(7, 0))
  let defs = new_liveness_sets(7, Some(1))
  let live_in = new_liveness_sets(7, Some(1))
  live_in[4].set(0, true)
  live_in[5].set(1, true)
  let live_out = propagate_live_sets(rpo, cfg, defs, live_in)
  assert_true(live_out[3].contains(0))
  assert_true(live_out[5].contains(1))
}

///|
test "allocator order follows CFG and only weights natural loop members" {
  // The outer header 4 has two latches. Block 2 is an exit, and 3 loops
  // back to itself inside the outer loop. Block 6 is unreachable.
  let function : VerifierCfgView = {
    value_count: 0,
    blocks: [[], [], [], [], [], [], []],
    operands: [],
    successors: [[4], [4], [], [3, 5], [1, 2, 3], [4], [6]],
    entry_values: [],
    parameters: [[], [], [], [], [], [], []],
    edge_arguments: [[[]], [[]], [], [[], []], [[], [], []], [[]], [[]]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let ranges = build_function_live_ranges(function)
  assert_true(ranges.block_order[4] < ranges.block_order[1])
  debug_inspect(ranges.loop_depths, content="[0, 1, 0, 2, 1, 1, 0]")
}
