///|
fn spill_homes_can_share(
  ranges : LiveRangeSet,
  lhs : VirtualReg,
  rhs : VirtualReg,
) -> Bool {
  guard ranges.get_by_vreg(lhs) is Some(left) &&
    ranges.get_by_vreg(rhs) is Some(right) else {
    return false
  }
  let mut i = 0
  let mut j = 0
  while i < left.ranges.length() && j < right.ranges.length() {
    let a = left.ranges[i]
    let b = right.ranges[j]
    if a.end.compare_with_order(b.start, ranges.block_order) < 0 {
      i += 1
    } else if b.end.compare_with_order(a.start, ranges.block_order) < 0 {
      j += 1
    } else {
      return false
    }
  }
  true
}

///|
fn[F : FunctionView] spill_home_types_match(
  function : F,
  lhs : VirtualReg,
  rhs : VirtualReg,
) -> Bool {
  function.values_share_spill_slot(lhs.id, rhs.id) &&
  function.values_share_spill_slot(rhs.id, lhs.id) &&
  function.value_spill_size(lhs.id) == function.value_spill_size(rhs.id) &&
  function.value_spill_alignment(lhs.id) ==
  function.value_spill_alignment(rhs.id)
}

///|
fn[F : FunctionView] build_spill_home_groups(
  function : F,
  segments : Array[AllocationSegment],
  spill_sets : Array[SpillSet],
  segment_spill_set : Array[Int32],
  register_homes : FixedArray[PhysicalReg?],
) -> (Array[Int32], Array[Array[VirtualReg]]) {
  let group_by_value = Array::make(function.value_count(), -1)
  let groups : Array[Array[VirtualReg]] = []
  let values_by_spill_set : Array[Array[VirtualReg]?] = Array::make(
    spill_sets.length(),
    None,
  )
  for segment_id, segment in segments {
    if register_homes[segment.value.id] is Some(_) {
      continue
    }
    let spill_set = segment_spill_set[segment_id]
    if spill_set < 0 {
      continue
    }
    match values_by_spill_set[spill_set] {
      None => values_by_spill_set[spill_set] = Some([segment.value])
      Some(values) =>
        if !values.contains(segment.value) {
          values.push(segment.value)
        }
    }
  }
  for candidates in values_by_spill_set {
    guard candidates is Some(values) && values.length() > 1 else { continue }
    let compatible_groups : Array[Array[VirtualReg]] = []
    for value in values {
      let mut selected = -1
      for index, group in compatible_groups {
        let compatible = group.all(grouped_value => {
          spill_home_types_match(function, value, grouped_value)
        })
        if compatible {
          selected = index
          break
        }
      }
      if selected < 0 {
        compatible_groups.push([value])
      } else {
        compatible_groups[selected].push(value)
      }
    }
    for group in compatible_groups {
      if group.length() < 2 {
        continue
      }
      let group_id = groups.length()
      groups.push(group)
      for value in group {
        group_by_value[value.id] = group_id
      }
    }
  }
  (group_by_value, groups)
}

///|
fn[F : FunctionView] spill_home_candidates_can_share(
  function : F,
  ranges : LiveRangeSet,
  group_by_value : Array[Int32],
  candidates : Array[VirtualReg],
  occupants : Array[VirtualReg],
) -> Bool {
  for candidate in candidates {
    // Recent occupants are more likely to overlap. Keep first-fit slot order
    // and check the entire history before accepting a slot.
    for i = occupants.length() - 1; i >= 0; i = i - 1 {
      let occupant = occupants[i]
      if !spill_home_types_match(function, candidate, occupant) {
        return false
      }
      let same_affinity_group = group_by_value[candidate.id] >= 0 &&
        group_by_value[candidate.id] == group_by_value[occupant.id]
      if !same_affinity_group &&
        !spill_homes_can_share(ranges, candidate, occupant) {
        return false
      }
    }
  }
  true
}

///|
/// At one-based index i, the bounds summarize the first occupant of each
/// slot in [i, i + lowbit(i)). Those occupants stay even when slots are reused.
priv struct SpillHomeSlot {
  occupants : Array[VirtualReg]
  mut latest_start : Int64
  mut earliest_end : Int64
}

///|
fn spill_home_bounds(
  ranges : LiveRangeSet,
  vreg : VirtualReg,
) -> (Int64, Int64) {
  // Overlap of any real fragment proves interference. Using the full span
  // of a fragmented lifetime would incorrectly skip slots in its holes.
  if ranges.get_by_vreg(vreg) is Some(live) && live.ranges is [r, ..] {
    (
      ordered_program_point_key(r.start, ranges.block_order),
      ordered_program_point_key(r.end, ranges.block_order),
    )
  } else {
    // Without a fragment the index cannot prove interference.
    (@int64.MAX_VALUE, @int64.MIN_VALUE)
  }
}

///|
fn append_spill_home_slot(
  slots : Array[SpillHomeSlot],
  start : Int64,
  end : Int64,
) -> Unit {
  slots.push({ occupants: [], latest_start: start, earliest_end: end, })
  // Clearing the lowest set bit visits exactly the enclosing slot ranges.
  let index = slots.length()
  for parent = index & (index - 1); parent > 0; parent = parent & (parent - 1) {
    let node = slots[parent - 1]
    node.latest_start = node.latest_start.max(start)
    node.earliest_end = node.earliest_end.min(end)
  }
}

///|
fn[F : FunctionView, S : AllocationSink] assign_value_homes(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  ranges : LiveRangeSet,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  spill_sets : Array[SpillSet],
  segment_spill_set : Array[Int32],
) -> Unit {
  let forbidden_home_regs : Array[Array[PhysicalReg]?] = Array::make(
    function.value_count(),
    None,
  )
  let home_reg_is_forbidden = fn(value : Int32, reg : PhysicalReg) -> Bool {
    match forbidden_home_regs[value] {
      Some(regs) => contains_physical_register(regs, reg)
      None => false
    }
  }
  fn forbid_home(value : Int32, reg : PhysicalReg) -> Unit {
    if !home_reg_is_forbidden(value, reg) {
      match forbidden_home_regs[value] {
        Some(regs) => regs.push(reg)
        None => forbidden_home_regs[value] = Some([reg])
      }
    }
  }
  let forwarded : Array[Bool] = []
  for block in 0..<function.block_count() {
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      let clobbers = function.instruction_clobbers(instruction)
      let operands = function.instruction_operands(instruction)
      if operands.any(op => op.constraint is FixedReg(_)) &&
        operands.any(op => op.tie_id >= 0) {
        let operands = link_internal_reads(operands, forwarded)
        for fixed in operands {
          guard fixed.tie_id >= 0 && fixed.constraint is FixedReg(reg) else {
            continue
          }
          for input in operands {
            if input.tie_id == fixed.tie_id &&
              tied_write_destroys_live_input(
                function,
                block,
                instruction_index,
                operands,
                input,
                segments,
                segments_by_value,
                ranges.block_order,
              ) {
              forbid_home(input.vreg.id, reg)
            }
          }
        }
      }
      if clobbers.is_empty() {
        continue
      }
      let late = operand_program_point(block, instruction_index, Late)
      for operand in operands {
        if operand.constraint is PreservedHome ||
          operand_crosses_clobber(
            operand,
            operands,
            late,
            segments,
            segments_by_value,
            ranges.block_order,
          ) {
          for clobber in clobbers {
            if physical_register_class_index(clobber.class) ==
              physical_register_class_index(operand.vreg.class) {
              forbid_home(operand.vreg.id, clobber)
            }
          }
        }
      }
    }
  }
  // Values without a common register need a spill home.
  let register_homes : FixedArray[PhysicalReg?] = FixedArray::make(
    function.value_count(),
    None,
  )
  for value in 0..<function.value_count() {
    let mut common : SegmentLocation = Unassigned
    let entry = if value < segments_by_value.length() {
      segments_by_value[value]
    } else {
      NoSegments
    }
    if entry is OneSegment(id) {
      guard segments[id].location is SegmentReg(reg) else { continue }
      common = SegmentReg(reg)
    } else if entry is SeveralSegments(ids) {
      for index, segment_id in ids {
        let segment = segments[segment_id]
        guard segment.location is SegmentReg(reg) else {
          common = SegmentSpill
          break
        }
        if index == 0 {
          common = segment.location
          continue
        }
        guard common is SegmentReg(previous) && previous == reg else {
          common = SegmentSpill
          break
        }
        // A cut between Early and Late can leave both children in
        // the same caller-saved register on opposite sides of a call.
        let left = segments[ids[index - 1]].range.end
        let right = segment.range.start
        if left.block == right.block &&
          left.inst >= 0 &&
          left.inst % 2 == 0 &&
          right.inst == left.inst + 1 &&
          contains_physical_register(
            function.instruction_clobbers(
              function.block_instruction_at(left.block, left.inst / 2),
            ),
            reg,
          ) {
          common = SegmentSpill
          break
        }
      }
    }
    match common {
      SegmentSpill => continue
      SegmentReg(reg) =>
        if !home_reg_is_forbidden(value, reg) {
          register_homes[value] = Some(reg)
        }
      Unassigned =>
        for reg in environment.allocatable_regs {
          if reg.class == function.value_class(value) &&
            !home_reg_is_forbidden(value, reg) {
            register_homes[value] = Some(reg)
            break
          }
        }
    }
  }

  let slots : Array[SpillHomeSlot] = []
  // The index covers first occupants. Also remember one real fragment per
  // slot in the most recent consecutive run [run_first, run_limit).
  let mut run_first = 0
  let mut run_limit = 0
  let mut run_latest_start = @int64.MIN_VALUE
  let mut run_earliest_end = @int64.MAX_VALUE
  let (group_by_value, spill_home_groups) = build_spill_home_groups(
    function, segments, spill_sets, segment_spill_set, register_homes,
  )
  let group_slots : Array[Int32?] = Array::make(
    spill_home_groups.length(),
    None,
  )
  for value in 0..<function.value_count() {
    let vreg : VirtualReg = { id: value, class: function.value_class(value), }
    if register_homes[value] is Some(reg) {
      plan.sink.assign_value(vreg, reg_location(reg))
      continue
    }
    let group = group_by_value[value]
    let candidates = if group >= 0 { spill_home_groups[group] } else { [vreg] }
    let mut selected = if group >= 0 {
      group_slots[group].unwrap_or(-1)
    } else {
      -1
    }
    if selected < 0 {
      let (start, end) = spill_home_bounds(ranges, vreg)
      // Both bounds are inclusive. A hit proves an overlap in every slot
      // of the run, even if an index jump lands partway through it.
      let overlaps_run = start <= run_earliest_end && run_latest_start <= end
      let mut slot = 0
      while slot < slots.length() {
        if group < 0 && overlaps_run && run_first <= slot && slot < run_limit {
          slot = run_limit
          continue
        }
        let node = slots[slot]
        // An ungrouped value conflicts with every slot whose first occupant
        // overlaps it. Jump to the next range, keeping first-fit order.
        if group < 0 && start <= node.earliest_end && node.latest_start <= end {
          slot = slot | (slot + 1)
          continue
        }
        if spill_home_candidates_can_share(
            function,
            ranges,
            group_by_value,
            candidates,
            node.occupants,
          ) {
          selected = slot
          break
        }
        slot += 1
      }
      if selected < 0 {
        selected = plan.sink.create_spill_slot(
          value,
          function.value_spill_size(value),
          function.value_spill_alignment(value),
        )
        append_spill_home_slot(slots, start, end)
      }
      if group < 0 {
        if selected == run_limit && overlaps_run {
          run_latest_start = run_latest_start.max(start)
          run_earliest_end = run_earliest_end.min(end)
        } else {
          run_first = selected
          run_latest_start = start
          run_earliest_end = end
        }
        run_limit = selected + 1
      }
    }
    if group >= 0 {
      if group_slots[group] is None {
        group_slots[group] = Some(selected)
        for grouped_value in candidates {
          slots[selected].occupants.push(grouped_value)
        }
      }
    } else {
      slots[selected].occupants.push(vreg)
    }
    plan.sink.assign_value(vreg, spill_location(selected))
  }
}
