///|
fn operand_program_point(
  block : Int32,
  instruction : Int32,
  timing : OperandTiming,
) -> ProgramPoint {
  let phase = match timing {
    Early => 0
    Late => 1
  }
  ProgramPoint(block, instruction * 2 + phase)
}

///|
fn close_fragment(
  ranges : LiveRangeSet,
  vreg : VirtualReg,
  point : ProgramPoint,
  open_ends : FixedArray[Int32],
) -> Unit {
  let end = open_ends[vreg.id]
  add_live_range_fragment(
    ranges,
    vreg,
    point,
    ProgramPoint(point.block, if end < 0 { point.inst } else { end }),
  )
  open_ends[vreg.id] = -1
}

///|
fn open_read_fragments(
  operands : ArrayView[Operand],
  timing : OperandTiming,
  inst : Int32,
  open_ends : FixedArray[Int32],
  open_values : Array[Int32],
) -> Unit {
  for operand in operands {
    let { timing: phase, role, vreg, .. } = operand
    if phase == timing && (role is Use || role is UseDef) {
      if open_ends[vreg.id] < 0 {
        open_values.push(vreg.id)
        open_ends[vreg.id] = inst
      }
    }
  }
}

///|
fn[F : FunctionView] collect_function_liveness(
  function : F,
  ranges : LiveRangeSet,
) -> Array[SparseVRegSet] {
  let word_count = (function.value_count() + 63) / 64
  let block_count = function.block_count()
  let width = if block_count == 0 || word_count <= 262144 / block_count {
    Some(word_count)
  } else {
    None
  }
  let block_defs = new_liveness_sets(block_count, width)
  let live_in = new_liveness_sets(block_count, width)
  let predecessors : Array[Array[Int32]] = Array::makei(block_count, _ => [])
  let successors : Array[Array[Int32]] = Array::makei(block_count, _ => [])
  for block in 0..<block_count {
    let definitions = block_defs[block]
    let uses = live_in[block]
    let block_start = ProgramPoint(block, -1)
    for parameter in 0..<function.block_parameter_count(block) {
      let value = function.block_parameter_at(block, parameter)
      definitions.set(value.id, true)
      find_or_create_live_range(ranges, value).add_use(
        UsePosition(block_start, LiveDef, AnyReg),
      )
    }
    if block == 0 {
      for parameter in 0..<function.entry_value_count() {
        let value = function.entry_value_at(parameter)
        definitions.set(value.id, true)
        find_or_create_live_range(ranges, value).add_use(
          UsePosition(block_start, LiveDef, AnyReg),
        )
      }
    }
    let instruction_count = function.block_instruction_count(block)
    for instruction_index in 0..<instruction_count {
      let instruction = function.block_instruction_at(block, instruction_index)
      let operands = function.instruction_operands(instruction)
      let mut late_read = false
      for operand in operands {
        if !(operand.role is Def) {
          if operand.timing is Late {
            late_read = true
          } else if !definitions.contains(operand.vreg.id) {
            uses.set(operand.vreg.id, true)
          }
        }
        let point = operand_program_point(
          block,
          instruction_index,
          operand.timing,
        )
        find_or_create_live_range(ranges, operand.vreg).add_use({
          point,
          kind: use_kind_of_role(operand.role),
          constraint: operand.constraint,
          preference: UsePreference::from_option(operand.preference),
        })
      }
      // Only Late reads need to see Early definitions from this instruction.
      if late_read {
        for operand in operands {
          if operand_writes_early(operand) {
            definitions.set(operand.vreg.id, true)
          }
        }
        for operand in operands {
          if operand_reads_late(operand) &&
            !definitions.contains(operand.vreg.id) {
            uses.set(operand.vreg.id, true)
          }
        }
      }
      for operand in operands {
        if !(operand.role is Use) && (!late_read || operand.timing is Late) {
          definitions.set(operand.vreg.id, true)
        }
      }
    }
    let successor_count = function.block_successor_count(block)
    for successor in 0..<successor_count {
      let target = function.block_successor_at(block, successor)
      if target >= 0 && target < block_count {
        successors[block].push(target)
        predecessors[target].push(block)
      }
      for argument_index in 0..<function.edge_argument_count(block, successor) {
        let argument = function.edge_argument_at(
          block, successor, argument_index,
        )
        if !definitions.contains(argument.id) {
          uses.set(argument.id, true)
        }
      }
    }
  }
  let cfg = DenseCfgEdges::{ preds: predecessors, succs: successors, }
  let rpo = ranges.compute_block_order(cfg)
  propagate_live_sets(rpo, cfg, block_defs, live_in)
}

///|
fn LiveRangeSet::compute_block_order(
  self : LiveRangeSet,
  cfg : DenseCfgEdges,
) -> Array[Int32] {
  let count = cfg.succs.length()
  if count == 0 {
    return []
  }
  // Seed every unvisited block, including cycles without an entry edge.
  // DFS visits block 0 first, so its reachable region is the suffix of RPO.
  let rpo = @allocation_types.verification_block_order(
    cfg.succs,
    Array::make(count, false),
    include_unreachable=false,
  )
  let entry = rpo.search(0).unwrap()
  self.blocks_by_order.reserve_capacity(count)
  for block in rpo[entry:] {
    self.block_order[block] = self.blocks_by_order.length()
    self.blocks_by_order.push(block)
  }
  self.loop_depths.append(
    cfg.loop_depths(self.blocks_by_order, self.block_order),
  )
  // Allocation keeps unreachable blocks cold and in their original ID order.
  if entry > 0 {
    for block, order in self.block_order {
      if order < 0 {
        self.block_order[block] = self.blocks_by_order.length()
        self.blocks_by_order.push(block)
      }
    }
  }
  rpo
}

///|
fn[F : FunctionView] build_function_range_fragments(
  ranges : LiveRangeSet,
  function : F,
  live_out : Array[SparseVRegSet],
) -> Unit {
  // Reads and block exits have nonnegative positions. -1 means closed.
  let open_ends = FixedArray::make(function.value_count(), -1)
  let open_values : Array[Int32] = []
  // Visit blocks in the same reverse order as instructions within each block.
  for order = ranges.blocks_by_order.length() - 1; order >= 0; order = order - 1 {
    let block = ranges.blocks_by_order[order]
    let instruction_count = function.block_instruction_count(block)
    let block_start = ProgramPoint(block, -1)
    let block_end = ProgramPoint(block, instruction_count * 2)
    ranges.block_ends[block] = block_end.inst
    live_out[block].write_sorted_values(open_values)
    for value in open_values {
      open_ends[value] = block_end.inst
    }
    // Parallel edge copies read arguments after every instruction in the block,
    // including its terminator. Empty forwarding blocks have edge uses too.
    for successor in 0..<function.block_successor_count(block) {
      for argument_index in 0..<function.edge_argument_count(block, successor) {
        let argument = function.edge_argument_at(
          block, successor, argument_index,
        )
        if open_ends[argument.id] < 0 {
          open_values.push(argument.id)
          open_ends[argument.id] = block_end.inst
        }
      }
    }
    let mut instruction_index = instruction_count
    while instruction_index > 0 {
      instruction_index = instruction_index - 1
      let instruction = function.block_instruction_at(block, instruction_index)
      let operands = function.instruction_operands(instruction)
      // Walk phases backwards. Ordinary Early reads and Late definitions
      // need just two passes, regardless of their order in the operand list.
      let early = instruction_index * 2
      let late = early + 1
      let mut late_read = false
      let mut early_def = false
      for operand in operands {
        if operand.timing is Late {
          if !(operand.role is Use) {
            close_fragment(
              ranges,
              operand.vreg,
              ProgramPoint(block, late),
              open_ends,
            )
          }
          if !(operand.role is Def) {
            late_read = true
          }
        } else if !(operand.role is Use) {
          early_def = true
        }
      }
      if late_read {
        open_read_fragments(operands, Late, late, open_ends, open_values)
      }
      // Between Late and Early, open values cross the call. A nonlocal
      // return can resume here after a path that appears disjoint in the CFG.
      if function.instruction_returns_twice(instruction) {
        let private_spills = match ranges.private_spills {
          Some(values) => values
          None => {
            let values = FixedArray::make(function.value_count(), false)
            ranges.private_spills = Some(values)
            values
          }
        }
        for value in open_values {
          if open_ends[value] >= 0 {
            private_spills[value] = true
          }
        }
      }
      if early_def {
        for operand in operands {
          if operand_writes_early(operand) {
            close_fragment(
              ranges,
              operand.vreg,
              ProgramPoint(block, early),
              open_ends,
            )
          }
        }
      }
      open_read_fragments(operands, Early, early, open_ends, open_values)
    }
    for parameter_index in 0..<function.block_parameter_count(block) {
      let parameter = function.block_parameter_at(block, parameter_index)
      close_fragment(ranges, parameter, block_start, open_ends)
    }
    if block == 0 {
      for parameter_index in 0..<function.entry_value_count() {
        let parameter = function.entry_value_at(parameter_index)
        close_fragment(ranges, parameter, block_start, open_ends)
      }
    }
    for value_id in open_values {
      if open_ends[value_id] >= 0 {
        close_fragment(
          ranges,
          { id: value_id, class: function.value_class(value_id), },
          block_start,
          open_ends,
        )
      }
    }
  }
  ranges.compute_block_offsets()
  for range in ranges.ranges {
    range.sort_uses(ranges.block_order)
    if range.fragments is Some(items) {
      items.rev_in_place()
    }
  }
}

///|
fn[F : FunctionView] build_function_live_ranges(function : F) -> LiveRangeSet {
  let ranges = LiveRangeSet(Array::make(function.block_count(), -1))
  let live_out = collect_function_liveness(function, ranges)
  build_function_range_fragments(ranges, function, live_out)
  // Allocation orders fragments within each value and bundle. Keep independent
  // values in discovery order so their indices stay equal to their range IDs.
  ranges
}
