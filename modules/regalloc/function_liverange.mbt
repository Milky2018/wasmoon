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
fn[F : FunctionView] collect_function_liveness(
  function : F,
  ranges : LiveRangeSet,
) -> Array[Array[Int32]] {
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
      let mut has_late = false
      for operand in operands {
        if operand.timing is Late {
          has_late = true
        }
        let point = operand_program_point(
          block,
          instruction_index,
          operand.timing,
        )
        find_or_create_live_range(ranges, operand.vreg).add_use({
          point,
          kind: use_kind_of_role(operand.role),
          constraint: UseConstraint::from_operand(operand.constraint),
          preference: UsePreference::from_option(operand.preference),
        })
      }
      // Reads precede writes at each phase, including the read of a UseDef.
      for operand in operands {
        if operand.timing is Early &&
          !(operand.role is Def) &&
          !definitions.contains(operand.vreg.id) {
          uses.set(operand.vreg.id, true)
        }
      }
      for operand in operands {
        if operand.timing is Early && !(operand.role is Use) {
          definitions.set(operand.vreg.id, true)
        }
      }
      if has_late {
        for operand in operands {
          if operand.timing is Late &&
            !(operand.role is Def) &&
            !definitions.contains(operand.vreg.id) {
            uses.set(operand.vreg.id, true)
          }
        }
        for operand in operands {
          if operand.timing is Late && !(operand.role is Use) {
            definitions.set(operand.vreg.id, true)
          }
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
  let reachable = @allocation_types.verification_block_order(
    successors,
    Array::make(block_count, true),
    include_unreachable=false,
  )
  for order, block in reachable {
    ranges.block_order[block] = order
  }
  ranges.loop_depths.append(cfg.loop_depths(reachable, ranges.block_order))
  ranges.blocks_by_order.append(reachable)
  for block, order in ranges.block_order {
    if order < 0 {
      ranges.block_order[block] = ranges.blocks_by_order.length()
      ranges.blocks_by_order.push(block)
    }
  }
  propagate_live_sets(block_count, cfg, block_defs, live_in)
}

///|
fn[F : FunctionView] build_function_range_fragments(
  ranges : LiveRangeSet,
  function : F,
  live_out : Array[Array[Int32]],
) -> Unit {
  let block_ends = Array::make(function.block_count(), 0)
  let open_ends = Array::make(function.value_count(), no_program_point())
  let open_values : Array[Int32] = []
  for block in 0..<function.block_count() {
    let instruction_count = function.block_instruction_count(block)
    let block_start = ProgramPoint(block, -1)
    let block_end = ProgramPoint(block, instruction_count * 2)
    block_ends[block] = block_end.inst
    for value in live_out[block] {
      if !open_ends[value].present {
        open_values.push(value)
      }
      open_ends[value] = some_program_point(block_end)
    }
    // Parallel edge copies read arguments after every instruction in the block,
    // including its terminator. Empty forwarding blocks have edge uses too.
    for successor in 0..<function.block_successor_count(block) {
      for argument_index in 0..<function.edge_argument_count(block, successor) {
        let argument = function.edge_argument_at(
          block, successor, argument_index,
        )
        if !open_ends[argument.id].present {
          open_values.push(argument.id)
          open_ends[argument.id] = some_program_point(block_end)
        }
      }
    }
    let mut instruction_index = instruction_count
    while instruction_index > 0 {
      instruction_index = instruction_index - 1
      let instruction = function.block_instruction_at(block, instruction_index)
      let operands = function.instruction_operands(instruction)
      let mut has_late = false
      for operand in operands {
        if operand.timing is Late {
          has_late = true
          break
        }
      }
      if has_late {
        let late_point = ProgramPoint(block, instruction_index * 2 + 1)
        for operand in operands {
          if operand.timing is Late &&
            (operand.role is Def || operand.role is UseDef) {
            let end = open_ends[operand.vreg.id]
            add_live_range_fragment(
              ranges,
              operand.vreg,
              late_point,
              if end.present {
                end.point
              } else {
                late_point
              },
            )
            open_ends[operand.vreg.id] = no_program_point()
          }
        }
        for operand in operands {
          if operand.timing is Late &&
            (operand.role is Use || operand.role is UseDef) {
            if !open_ends[operand.vreg.id].present {
              open_values.push(operand.vreg.id)
              open_ends[operand.vreg.id] = some_program_point(late_point)
            }
          }
        }
      }
      let early_point = ProgramPoint(block, instruction_index * 2)
      for operand in operands {
        if operand.timing is Early &&
          (operand.role is Def || operand.role is UseDef) {
          let end = open_ends[operand.vreg.id]
          add_live_range_fragment(
            ranges,
            operand.vreg,
            early_point,
            if end.present {
              end.point
            } else {
              early_point
            },
          )
          open_ends[operand.vreg.id] = no_program_point()
        }
      }
      for operand in operands {
        if operand.timing is Early &&
          (operand.role is Use || operand.role is UseDef) {
          if !open_ends[operand.vreg.id].present {
            open_values.push(operand.vreg.id)
            open_ends[operand.vreg.id] = some_program_point(early_point)
          }
        }
      }
    }
    for parameter_index in 0..<function.block_parameter_count(block) {
      let parameter = function.block_parameter_at(block, parameter_index)
      let end = open_ends[parameter.id]
      add_live_range_fragment(
        ranges,
        parameter,
        block_start,
        if end.present {
          end.point
        } else {
          block_start
        },
      )
      open_ends[parameter.id] = no_program_point()
    }
    if block == 0 {
      for parameter_index in 0..<function.entry_value_count() {
        let parameter = function.entry_value_at(parameter_index)
        let end = open_ends[parameter.id]
        add_live_range_fragment(
          ranges,
          parameter,
          block_start,
          if end.present {
            end.point
          } else {
            block_start
          },
        )
        open_ends[parameter.id] = no_program_point()
      }
    }
    for value_id in open_values {
      let end = open_ends[value_id]
      if end.present {
        add_live_range_fragment(
          ranges,
          { id: value_id, class: function.value_class(value_id), },
          block_start,
          end.point,
        )
        open_ends[value_id] = no_program_point()
      }
    }
    open_values.clear()
  }
  ranges.record_block_ends(block_ends)
  for range in ranges.ranges {
    range.sort_uses(ranges.block_order)
    range.sort_ranges(ranges.block_order)
    range.coalesce_contiguous_ranges(ranges.block_order, block_ends)
  }
}

///|
fn[F : FunctionView] build_function_live_ranges(function : F) -> LiveRangeSet {
  let ranges = LiveRangeSet(Array::make(function.block_count(), -1))
  let live_out = collect_function_liveness(function, ranges)
  build_function_range_fragments(ranges, function, live_out)
  ranges.ranges.sort_by(fn(a, b) {
    if a.ranges.is_empty() {
      if b.ranges.is_empty() {
        a.vreg.id - b.vreg.id
      } else {
        1
      }
    } else if b.ranges.is_empty() {
      -1
    } else {
      let by_point = a.ranges[0].start.compare_with_order(
        b.ranges[0].start,
        ranges.block_order,
      )
      if by_point != 0 {
        by_point
      } else {
        a.vreg.id - b.vreg.id
      }
    }
  })
  ranges
}
