///|
fn spill_homes_can_share(
  ranges : LiveRangeSet,
  lhs : VirtualReg,
  rhs : VirtualReg,
) -> Bool {
  // A value has one stable spill home. Fragment liveness alone does not prove
  // the stored value across CFG edges, so compact only linear lifetimes in one
  // block until cross-block spill-slot contents are modeled explicitly.
  match (ranges.get_by_vreg(lhs), ranges.get_by_vreg(rhs)) {
    (Some(left), Some(right)) => {
      guard left.range_count() == 1 && right.range_count() == 1 else { false }
      let left_range = left.range_at(0).unwrap()
      let right_range = right.range_at(0).unwrap()
      left_range.start.block == right_range.start.block &&
      !left_range.overlaps(right_range, ranges.block_order)
    }
    _ => false
  }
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
  needs_spill : Array[Bool],
) -> (Array[Int32], Array[Array[VirtualReg]]) {
  let group_by_value = Array::make(function.value_count(), -1)
  let groups : Array[Array[VirtualReg]] = []
  let values_by_spill_set : Array[Array[VirtualReg]] = [
    for _ in spill_sets => []
  ]
  for segment in segments {
    let spill_set = segment_spill_set[segment.id]
    if spill_set >= 0 && !values_by_spill_set[spill_set].contains(segment.value) {
      values_by_spill_set[spill_set].push(segment.value)
    }
  }
  for values in values_by_spill_set {
    let compatible_groups : Array[Array[VirtualReg]] = []
    for value in values {
      if !needs_spill[value.id] {
        continue
      }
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
    for occupant in occupants {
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
fn[F : FunctionView, S : AllocationSink] assign_value_homes(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  ranges : LiveRangeSet,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  spill_sets : Array[SpillSet],
  segment_spill_set : Array[Int32],
) -> Unit {
  let needs_spill = Array::make(function.value_count(), false)
  let forbidden_home_regs : Array[Array[PhysicalReg]?] = Array::make(
    function.value_count(),
    None,
  )
  let home_reg_is_forbidden = fn(value : Int32, reg : PhysicalReg) -> Bool {
    match forbidden_home_regs[value] {
      Some(regs) => regs.contains(reg)
      None => false
    }
  }
  for block in 0..<function.block_count() {
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      for operand in function.instruction_operands(instruction) {
        if operand.constraint is PreservedHome {
          for clobber in function.instruction_clobbers(instruction) {
            if clobber.class == operand.vreg.class &&
              !home_reg_is_forbidden(operand.vreg.id, clobber) {
              match forbidden_home_regs[operand.vreg.id] {
                Some(regs) => regs.push(clobber)
                None => forbidden_home_regs[operand.vreg.id] = Some([clobber])
              }
            }
          }
        }
      }
    }
  }
  let register_homes : Array[PhysicalReg?] = Array::make(
    function.value_count(),
    None,
  )
  for value in 0..<function.value_count() {
    let mut common : PhysicalReg? = None
    let mut split = false
    if value < segments_by_value.length() {
      for segment_id in segments_by_value[value] {
        match segments[segment_id].location {
          Some(SegmentReg(reg)) =>
            match common {
              None => common = Some(reg)
              Some(previous) => if previous != reg { split = true }
            }
          Some(SegmentSpill) | None => split = true
        }
      }
    }
    if common is Some(reg) && home_reg_is_forbidden(value, reg) {
      split = true
    }
    if split {
      needs_spill[value] = true
    } else if common is Some(reg) {
      register_homes[value] = Some(reg)
    } else {
      for reg in environment.allocatable_regs {
        if reg.class == function.value_class(value) &&
          !home_reg_is_forbidden(value, reg) {
          register_homes[value] = Some(reg)
          break
        }
      }
      if register_homes[value] is None {
        needs_spill[value] = true
      }
    }
  }

  let slot_values : Array[Array[VirtualReg]] = []
  let (group_by_value, spill_home_groups) = build_spill_home_groups(
    function, segments, spill_sets, segment_spill_set, needs_spill,
  )
  let group_slots : Array[Int32?] = Array::make(
    spill_home_groups.length(),
    None,
  )
  for value in 0..<function.value_count() {
    let vreg : VirtualReg = { id: value, class: function.value_class(value), }
    if !needs_spill[value] {
      plan.sink.assign_value(vreg, reg_location(register_homes[value].unwrap()))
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
      for slot, occupants in slot_values {
        if occupants.is_empty() {
          continue
        }
        if spill_home_candidates_can_share(
            function, ranges, group_by_value, candidates, occupants,
          ) {
          selected = slot
          break
        }
      }
    }
    if selected < 0 {
      selected = plan.sink.create_spill_slot(
        value,
        function.value_spill_size(value),
        function.value_spill_alignment(value),
      )
      slot_values.push([])
    }
    if group >= 0 {
      if group_slots[group] is None {
        group_slots[group] = Some(selected)
        for grouped_value in candidates {
          slot_values[selected].push(grouped_value)
        }
      }
    } else {
      slot_values[selected].push(vreg)
    }
    plan.sink.assign_value(vreg, spill_location(selected))
  }
}
