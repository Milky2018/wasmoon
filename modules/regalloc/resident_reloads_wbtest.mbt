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
  for segment in segments {
    segment.location = Some(
      if segment.value.id == 0 {
        SegmentReg(reg)
      } else {
        SegmentSpill
      },
    )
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
test "loop header reuses a split value only if the preheader and backedge agree" {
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
  function.operands[2] = [
    Operand::use_reg(other).with_constraint(FixedReg({ id: 0, class: Int, })),
  ]
  debug_inspect(
    loop_reload_positions(function),
    content="[Before(0), Before(1)]",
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
