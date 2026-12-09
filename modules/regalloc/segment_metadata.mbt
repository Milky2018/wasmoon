///|
#derive(Eq)
#valtype
priv enum SegmentLocation {
  SegmentReg(PhysicalReg)
  SegmentSpill
}

///|
priv struct AllocationSegment {
  id : Int32
  value : VirtualReg
  range : ProgramRange
  weight : Int32
  has_fixed_constraint : Bool
  fixed_hint : PhysicalReg?
  preference_hint : PhysicalReg?
  mut location : SegmentLocation?
}

///|
priv struct SegmentMetadata {
  weight : Int32
  has_fixed_constraint : Bool
  fixed_hint : PhysicalReg?
  preference_hint : PhysicalReg?
}

///|
fn use_weight(
  point : ProgramPoint,
  kind : UseKind,
  constraint : UseConstraint,
  loop_depths : Array[Int32],
) -> Int32 {
  let mut depth = if point.block >= 0 && point.block < loop_depths.length() {
    loop_depths[point.block]
  } else {
    0
  }
  if depth < 0 {
    depth = 0
  }
  if depth > 10 {
    depth = 10
  }
  let mut hot_bonus = 1000
  for _ in 0..<depth {
    hot_bonus = hot_bonus * 4
  }
  let def_bonus = match kind {
    LiveDef | LiveUseDef => 2000
    LiveUse => 0
  }
  let constraint_weight = match constraint {
    AnyLocation | PreservedHome => 0
    AnyReg => 1000
    FixedReg(_) => 2000
  }
  hot_bonus + def_bonus + constraint_weight
}

///|
/// Rank a fragment by spill cost per program point. This keeps a sparse,
/// long-lived value from evicting short-lived values used at every instruction.
fn segment_metadata(
  range : LiveRange,
  fragment : ProgramRange,
  loop_depths : Array[Int32],
  ranges : LiveRangeSet,
  allocatable : Array[PhysicalReg],
  use_start~ : Int32 = 0,
  use_end~ : Int32 = -1,
) -> SegmentMetadata {
  let mut use_cost = 0L
  let mut has_fixed_constraint = false
  let mut fixed_hint : PhysicalReg? = None
  let mut preference_regs : Array[PhysicalReg]? = None
  let mut preference_counts : Array[Int32]? = None
  let end = if use_end < 0 { range.uses.length() } else { use_end }
  for use_index in use_start..<end {
    let use_position = range.uses[use_index]
    if fragment.contains(use_position.point, ranges.block_order) {
      use_cost = use_cost +
        use_weight(
          use_position.point,
          use_position.kind,
          use_position.constraint,
          loop_depths,
        ).to_int64()
      if use_position.constraint is FixedReg(_) {
        has_fixed_constraint = true
      }
      if fixed_hint is None && use_position.constraint is FixedReg(reg) {
        fixed_hint = Some(reg)
      }
      if use_position.preference is Preferred(preference) &&
        allocatable.contains(preference) {
        if preference_regs is None {
          preference_regs = Some([])
          preference_counts = Some([])
        }
        let regs = preference_regs.unwrap()
        let counts = preference_counts.unwrap()
        if regs.search(preference) is Some(index) {
          counts[index] = counts[index] + 1
        } else {
          regs.push(preference)
          counts.push(1)
        }
      }
    }
  }
  let length = ranges.program_range_length(fragment)
  let weight = if use_cost == 0L {
    1
  } else {
    ((use_cost + length.to_int64() - 1L) / length.to_int64())
    .max(1L)
    .min(2147483647L)
    .to_int()
  }
  let mut preference_hint : PhysicalReg? = None
  let mut selected_count = 0
  if preference_counts is Some(counts) && preference_regs is Some(regs) {
    for index, count in counts {
      if count > selected_count {
        preference_hint = Some(regs[index])
        selected_count = count
      }
    }
  }
  if !has_fixed_constraint {
    fixed_hint = None
  }
  { weight, has_fixed_constraint, fixed_hint, preference_hint, }
}

///|
fn AllocationSegment::with_range(
  self : AllocationSegment,
  range : ProgramRange,
  live_range : LiveRange,
  loop_depths : Array[Int32],
  ranges : LiveRangeSet,
  allocatable : Array[PhysicalReg],
) -> AllocationSegment {
  let metadata = segment_metadata(
    live_range, range, loop_depths, ranges, allocatable,
  )
  {
    ..self,
    range,
    weight: metadata.weight,
    has_fixed_constraint: metadata.has_fixed_constraint,
    fixed_hint: metadata.fixed_hint,
    preference_hint: metadata.preference_hint,
  }
}

///|
fn build_allocation_segments(
  ranges : LiveRangeSet,
  loop_depths~ : Array[Int32] = [],
  allocatable~ : Array[PhysicalReg] = [],
  preordered~ : Bool = false,
) -> (Array[AllocationSegment], Array[Array[Int32]]) {
  let segments : Array[AllocationSegment] = []
  let segments_by_value : Array[Array[Int32]] = []
  let mut max_value = -1
  for range in ranges.ranges {
    if range.vreg.id > max_value {
      max_value = range.vreg.id
    }
  }
  for _ in 0..<(max_value + 1) {
    segments_by_value.push([])
  }
  for range in ranges.ranges {
    if !preordered {
      range.sort_ranges(ranges.block_order)
      range.uses.sort_by(fn(left, right) {
        left.point.compare_with_order(right.point, ranges.block_order)
      })
    }
    let mut use_start = 0
    for fragment in range.ranges {
      while use_start < range.uses.length() &&
            range.uses[use_start].point.compare_with_order(
              fragment.start,
              ranges.block_order,
            ) <
            0 {
        use_start = use_start + 1
      }
      let mut use_end = use_start
      while use_end < range.uses.length() &&
            range.uses[use_end].point.compare_with_order(
              fragment.end,
              ranges.block_order,
            ) <=
            0 {
        use_end = use_end + 1
      }
      let metadata = segment_metadata(
        range,
        fragment,
        loop_depths,
        ranges,
        allocatable,
        use_start~,
        use_end~,
      )
      let id = segments.length()
      segments.push({
        id,
        value: range.vreg,
        range: fragment,
        weight: metadata.weight,
        has_fixed_constraint: metadata.has_fixed_constraint,
        fixed_hint: metadata.fixed_hint,
        preference_hint: metadata.preference_hint,
        location: None,
      })
      segments_by_value[range.vreg.id].push(id)
    }
  }
  (segments, segments_by_value)
}

///|
fn segment_has_use(range : LiveRange, fragment : ProgramRange) -> Bool {
  range.uses.any(use_position => fragment.contains_natural(use_position.point))
}

///|
fn[F : FunctionView] compute_allocator_loop_depths(
  function : F,
) -> Array[Int32] {
  let block_count = function.block_count()
  let backedge_in = Array::make(block_count, 0)
  let backedge_out = Array::make(block_count, 0)
  for block in 0..<block_count {
    for successor_index in 0..<function.block_successor_count(block) {
      let successor = function.block_successor_at(block, successor_index)
      if successor >= 0 && successor < block_count && successor <= block {
        backedge_in[successor] = backedge_in[successor] + 1
        backedge_out[block] = backedge_out[block] + 1
      }
    }
  }
  let depths : Array[Int32] = []
  let backedge_stack : Array[Int32] = []
  let mut current_depth = 0
  for block in 0..<block_count {
    if backedge_in[block] > 0 {
      current_depth = current_depth + 1
      backedge_stack.push(backedge_in[block])
    }
    depths.push(current_depth)
    let mut outgoing = backedge_out[block]
    while !backedge_stack.is_empty() && outgoing > 0 {
      outgoing = outgoing - 1
      let last = backedge_stack.length() - 1
      backedge_stack[last] = backedge_stack[last] - 1
      if backedge_stack[last] == 0 {
        current_depth = current_depth - 1
        backedge_stack.pop() |> ignore
      }
    }
  }
  depths
}

///|
fn segment_at(
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  value : VirtualReg,
  point : ProgramPoint,
) -> Int32? {
  if value.id < 0 || value.id >= segments_by_value.length() {
    return None
  }
  let value_segments = segments_by_value[value.id]
  let mut lo = 0
  let mut hi = value_segments.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if segments[value_segments[mid]].range.end.compare_natural(point) < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo < value_segments.length() &&
    segments[value_segments[lo]].range.contains_natural(point) {
    Some(value_segments[lo])
  } else {
    None
  }
}
