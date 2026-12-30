///|
/// None means the scan ran out of work budget before deciding this pair.
fn SpillHomeSlot::scan_pair(
  self : SpillHomeSlot,
  ranges : LiveRangeSet,
  lhs : VirtualReg,
  rhs : VirtualReg,
  can_index : Bool,
) -> Bool? {
  guard ranges.get_by_vreg(lhs) is Some(left) &&
    ranges.get_by_vreg(rhs) is Some(right) else {
    return Some(false)
  }
  let mut i = 0
  let mut j = 0
  while i < left.fragment_count && j < right.fragment_count {
    if can_index {
      if self.scan_budget > 0 {
        self.scan_budget -= 1
      } else if self.fragment_count >= 16 {
        // Tiny histories cost less to scan than to look up in a tree.
        return None
      }
    }
    let a = left.fragment_at(i)
    let b = right.fragment_at(j)
    if a.end.compare_with_order(b.start, ranges.block_order) < 0 {
      i += 1
    } else if b.end.compare_with_order(a.start, ranges.block_order) < 0 {
      j += 1
    } else {
      return Some(false)
    }
  }
  Some(true)
}

///|
fn[F : FunctionView] spill_home_types_match(
  function : F,
  lhs : VirtualReg,
  rhs : VirtualReg,
  symmetric~ : Bool = false,
) -> Bool {
  function.values_share_spill_slot(lhs.id, rhs.id) &&
  (symmetric || function.values_share_spill_slot(rhs.id, lhs.id)) &&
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
  private_spills : FixedArray[Bool]?,
) -> (Array[Int32], Array[Array[VirtualReg]]) {
  let group_by_value = Array::make(function.value_count(), -1)
  let classified = function.has_spill_slot_classes()
  let groups : Array[Array[VirtualReg]] = []
  let values_by_spill_set : Array[Array[VirtualReg]?] = Array::make(
    spill_sets.length(),
    None,
  )
  for segment_id, segment in segments {
    if register_homes[segment.value.id] is Some(_) ||
      (private_spills is Some(flags) && flags[segment.value.id]) {
      continue
    }
    let spill_set = segment_spill_set[segment_id]
    // A value starts in one bundle and split segments inherit its spill set.
    // Reuse the output array as a visited mark during collection.
    if spill_set < 0 || group_by_value[segment.value.id] >= 0 {
      continue
    }
    group_by_value[segment.value.id] = spill_set
    match values_by_spill_set[spill_set] {
      None => values_by_spill_set[spill_set] = Some([segment.value])
      Some(values) => values.push(segment.value)
    }
  }
  group_by_value.fill(-1)
  for candidates in values_by_spill_set {
    guard candidates is Some(values) && values.length() > 1 else { continue }
    let compatible_groups : Array[Array[VirtualReg]] = []
    for value in values {
      let mut selected = -1
      for index, group in compatible_groups {
        let compatible = if classified {
          spill_home_types_match(function, value, group[0], symmetric=true)
        } else {
          group.all(grouped_value => {
            spill_home_types_match(function, value, grouped_value)
          })
        }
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
  slot : SpillHomeSlot,
  can_index : Bool,
) -> Bool {
  if can_index && slot.fragments is Some(_) {
    return slot.fits_holes(ranges, candidates)
  }
  let occupants = slot.occupants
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
      if !same_affinity_group {
        match slot.scan_pair(ranges, candidate, occupant, can_index) {
          Some(true) => ()
          Some(false) => return false
          // No candidate has been committed. Recheck the entire group
          // against the index, including the partially scanned pair.
          None => return slot.fits_holes(ranges, candidates)
        }
      }
    }
  }
  true
}

///|
/// At one-based index i, the bounds summarize the first occupant of each
/// slot in [i, i + lowbit(i)). Those occupants stay even when slots are reused.
priv struct SpillHomeSlot {
  id : Int32
  occupants : Array[VirtualReg]
  mut fragment_count : Int32
  mut scan_budget : Int32
  mut indexed_count : Int32
  mut fragments : @sorted_map.SortedMap[Int64, Int64]?
  // Unlike the index below, these bounds cover all fragments in this slot.
  mut min_start : Int64
  mut max_end : Int64
  mut latest_start : Int64
  mut earliest_end : Int64
}

///|
/// The index holds disjoint closed intervals, so the last start at or
/// before end also has the greatest end among possible overlaps.
fn overlapping_spill_fragment(
  index : @sorted_map.SortedMap[Int64, Int64],
  start : Int64,
  end : Int64,
) -> (Int64, Int64)? {
  match index.last_le(end) {
    Some((_, right)) as hit if right >= start => hit
    _ => None
  }
}

///|
/// Keep the union of occupied fragments. Members of the same affinity
/// group can overlap, so a later start must not hide a longer interval.
fn index_spill_fragments(
  index : @sorted_map.SortedMap[Int64, Int64],
  ranges : LiveRangeSet,
  values : ArrayView[VirtualReg],
) -> Unit {
  for value in values {
    let live = ranges.get_by_vreg(value).unwrap()
    for i in 0..<live.fragment_count {
      let fragment = live.fragment_at(i)
      let mut start = ordered_program_point_key(
        fragment.start,
        ranges.block_order,
      )
      let mut end = ordered_program_point_key(fragment.end, ranges.block_order)
      while overlapping_spill_fragment(index, start, end) is Some((left, right)) {
        index.remove(left)
        start = start.min(left)
        end = end.max(right)
      }
      index[start] = end
    }
  }
}

///|
fn SpillHomeSlot::fits_holes(
  self : SpillHomeSlot,
  ranges : LiveRangeSet,
  candidates : Array[VirtualReg],
) -> Bool {
  let index = match self.fragments {
    Some(index) => index
    None => {
      let index = @sorted_map.SortedMap([])
      self.fragments = Some(index)
      index
    }
  }
  // Sequential appends only extend the slot bounds. Catch up on the
  // unindexed suffix when another probe actually needs the holes.
  if self.indexed_count < self.occupants.length() {
    index_spill_fragments(index, ranges, self.occupants[self.indexed_count:])
    self.indexed_count = self.occupants.length()
  }
  for value in candidates {
    let live = ranges.get_by_vreg(value).unwrap()
    for i in 0..<live.fragment_count {
      let fragment = live.fragment_at(i)
      let start = ordered_program_point_key(fragment.start, ranges.block_order)
      let end = ordered_program_point_key(fragment.end, ranges.block_order)
      if overlapping_spill_fragment(index, start, end) is Some(_) {
        return false
      }
    }
  }
  true
}

///|
/// Slots stay in creation order within each compatible class. Views without
/// equivalence classes use a single pool and check every potential match.
priv struct SpillHomePool {
  representative : VirtualReg
  slots : Array[SpillHomeSlot]
  // Summarize the first and last fragments separately across the run.
  mut run_first : Int32
  mut run_limit : Int32
  mut run_latest_start : Int64
  mut run_earliest_end : Int64
  mut tail_latest_start : Int64
  mut tail_earliest_end : Int64
}

///|
fn[F : FunctionView] spill_home_pool(
  pools : Array[SpillHomePool],
  function : F,
  vreg : VirtualReg,
  classified : Bool,
) -> SpillHomePool {
  for pool in pools {
    if !classified ||
      spill_home_types_match(
        function,
        vreg,
        pool.representative,
        symmetric=true,
      ) {
      return pool
    }
  }
  let pool : SpillHomePool = {
    representative: vreg,
    slots: [],
    run_first: 0,
    run_limit: 0,
    run_latest_start: @int64.MIN_VALUE,
    run_earliest_end: @int64.MAX_VALUE,
    tail_latest_start: @int64.MIN_VALUE,
    tail_earliest_end: @int64.MAX_VALUE,
  }
  pools.push(pool)
  pool
}

///|
#valtype
priv struct SpillHomeBounds {
  first_start : Int64
  first_end : Int64
  last_start : Int64
  last_end : Int64
  fragment_count : Int32
}

///|
fn spill_home_bounds(
  ranges : LiveRangeSet,
  vreg : VirtualReg,
) -> SpillHomeBounds {
  // Overlap of any real fragment proves interference. Using the full span
  // of a fragmented lifetime would incorrectly skip slots in its holes.
  if ranges.get_by_vreg(vreg) is Some(live) && live.fragment_count > 0 {
    let r = live.fragment_at(0)
    let first_start = ordered_program_point_key(r.start, ranges.block_order)
    let first_end = ordered_program_point_key(r.end, ranges.block_order)
    if live.fragment_count == 1 {
      return {
        first_start,
        first_end,
        last_start: first_start,
        last_end: first_end,
        fragment_count: 1,
      }
    }
    let last = live.fragment_at(live.fragment_count - 1)
    {
      first_start,
      first_end,
      last_start: ordered_program_point_key(last.start, ranges.block_order),
      last_end: ordered_program_point_key(last.end, ranges.block_order),
      fragment_count: live.fragment_count,
    }
  } else {
    // Missing bounds prove neither interference nor disjointness.
    {
      first_start: @int64.MAX_VALUE,
      first_end: @int64.MIN_VALUE,
      last_start: @int64.MAX_VALUE,
      last_end: @int64.MIN_VALUE,
      fragment_count: 0,
    }
  }
}

///|
fn append_spill_home_slot(
  slots : Array[SpillHomeSlot],
  id : Int32,
  start : Int64,
  end : Int64,
) -> Unit {
  slots.push({
    id,
    occupants: [],
    fragment_count: 0,
    scan_budget: 0,
    indexed_count: 0,
    fragments: None,
    min_start: @int64.MAX_VALUE,
    max_end: @int64.MIN_VALUE,
    latest_start: start,
    earliest_end: end,
  })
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

  let pools : Array[SpillHomePool] = []
  let classified = function.has_spill_slot_classes()
  let (group_by_value, spill_home_groups) = build_spill_home_groups(
    function,
    segments,
    spill_sets,
    segment_spill_set,
    register_homes,
    ranges.private_spills,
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
    if ranges.private_spills is Some(flags) && flags[value] {
      let id = plan.sink.create_spill_slot(
        value,
        function.value_spill_size(value),
        function.value_spill_alignment(value),
      )
      plan.sink.assign_value(vreg, spill_location(id))
      continue
    }
    let group = group_by_value[value]
    if group >= 0 && group_slots[group] is Some(id) {
      plan.sink.assign_value(vreg, spill_location(id))
      continue
    }
    let pool = spill_home_pool(pools, function, vreg, classified)
    let slots = pool.slots
    let candidates = if group >= 0 { spill_home_groups[group] } else { [vreg] }
    let bounds = spill_home_bounds(ranges, vreg)
    let start = bounds.first_start
    let first_end = bounds.first_end
    // One member's real fragment proves a conflict for the whole group.
    // Proving separation requires bounding every member instead.
    let mut fragment_count = bounds.fragment_count
    let mut min_start = if fragment_count == 0 {
      @int64.MIN_VALUE
    } else {
      start
    }
    let mut max_end = if fragment_count == 0 {
      @int64.MAX_VALUE
    } else {
      bounds.last_end
    }
    if group >= 0 {
      for candidate in candidates {
        if candidate.id == value {
          continue
        }
        let other = spill_home_bounds(ranges, candidate)
        if other.fragment_count == 0 {
          min_start = @int64.MIN_VALUE
          max_end = @int64.MAX_VALUE
          break
        }
        min_start = min_start.min(other.first_start)
        max_end = max_end.max(other.last_end)
        fragment_count += other.fragment_count
      }
    }
    // Either fragment must overlap its counterpart in every slot.
    // Mixing the two tests could skip a reusable hole.
    let overlaps_run = (
        start <= pool.run_earliest_end && pool.run_latest_start <= first_end
      ) ||
      (
        bounds.last_start <= pool.tail_earliest_end &&
        pool.tail_latest_start <= bounds.last_end
      )
    let mut slot = 0
    while slot < slots.length() {
      if overlaps_run && pool.run_first <= slot && slot < pool.run_limit {
        slot = pool.run_limit
        continue
      }
      let node = slots[slot]
      if start <= node.earliest_end && node.latest_start <= first_end {
        slot = slot | (slot + 1)
        continue
      }
      // Only strict separation proves that every fragment is disjoint.
      // Inside the span, check the actual fragments to preserve holes.
      if classified && (min_start > node.max_end || max_end < node.min_start) {
        break
      }
      // Missing bounds or pairwise compatibility require exact checks.
      let can_index = classified &&
        min_start != @int64.MIN_VALUE &&
        node.min_start != @int64.MIN_VALUE
      if spill_home_candidates_can_share(
          function, ranges, group_by_value, candidates, node, can_index,
        ) {
        break
      }
      slot += 1
    }
    if slot >= slots.length() {
      let id = plan.sink.create_spill_slot(
        value,
        function.value_spill_size(value),
        function.value_spill_alignment(value),
      )
      slot = slots.length()
      append_spill_home_slot(slots, id, start, first_end)
    }
    let node = slots[slot]
    if group >= 0 {
      group_slots[group] = Some(node.id)
    }
    node.occupants.append(candidates)
    // Each stored fragment pays for two comparisons across all probes.
    // A large group can exhaust the budget within a single probe.
    node.fragment_count += fragment_count
    node.scan_budget += 2 * fragment_count
    if slot == pool.run_limit && overlaps_run {
      pool.run_latest_start = pool.run_latest_start.max(start)
      pool.run_earliest_end = pool.run_earliest_end.min(first_end)
      pool.tail_latest_start = pool.tail_latest_start.max(bounds.last_start)
      pool.tail_earliest_end = pool.tail_earliest_end.min(bounds.last_end)
    } else {
      pool.run_first = slot
      pool.run_latest_start = start
      pool.run_earliest_end = first_end
      pool.tail_latest_start = bounds.last_start
      pool.tail_earliest_end = bounds.last_end
    }
    pool.run_limit = slot + 1
    node.min_start = node.min_start.min(min_start)
    node.max_end = node.max_end.max(max_end)
    plan.sink.assign_value(vreg, spill_location(node.id))
  }
}
