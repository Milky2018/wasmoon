///|
#valtype
priv enum SegmentLocation {
  Unassigned
  SegmentReg(PhysicalReg)
  SegmentSpill
}

///|
/// Half-open indices into the live range's sorted uses.
#valtype
priv struct SegmentUses {
  start : Int32
  end : Int32
}

///|
#valtype
priv struct AllocationSegment {
  value : VirtualReg
  uses : SegmentUses
  range : ProgramRange
  weight : Int32
  fixed_hint : UsePreference
  preference_hint : UsePreference
  location : SegmentLocation
}

///|
fn use_weight(
  point : ProgramPoint,
  kind : UseKind,
  constraint : OperandConstraint,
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
  let hot_bonus = 1000 << (2 * depth)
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
/// Allocation sorts use positions in program order before any splits.
fn LiveRange::first_use_at_or_after(
  self : LiveRange,
  uses : SegmentUses,
  point : ProgramPoint,
  block_order : Array[Int32],
) -> Int32 {
  let mut lo = uses.start
  let mut hi = uses.end
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if self.use_at(mid).point.compare_with_order(point, block_order) < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// Rank a fragment by spill cost per program point. This keeps a sparse,
/// long-lived value from evicting short-lived values used at every instruction.
fn AllocationSegment::AllocationSegment(
  range : LiveRange,
  uses : SegmentUses,
  fragment : ProgramRange,
  loop_depths : Array[Int32],
  ranges : LiveRangeSet,
  allocatable : Array[PhysicalReg],
  location~ : SegmentLocation = Unassigned,
) -> AllocationSegment {
  let mut use_cost = 0L
  let mut fixed_hint : UsePreference = NoPreference
  let mut preference_hint : UsePreference = NoPreference
  let mut selected_count = 0
  let mut preference_regs : Array[PhysicalReg]? = None
  let mut preference_counts : Array[Int32]? = None
  for use_index in uses.start..<uses.end {
    let use_position = range.use_at(use_index)
    use_cost = use_cost +
      use_weight(
        use_position.point,
        use_position.kind,
        use_position.constraint,
        loop_depths,
      ).to_int64()
    if fixed_hint is NoPreference && use_position.constraint is FixedReg(reg) {
      fixed_hint = Preferred(reg)
    }
    if use_position.preference is Preferred(preference) &&
      allocatable.contains(preference) {
      // Count the first candidate inline. Later candidates must beat it
      // strictly, so a tie still favors the first preference encountered.
      guard preference_hint is Preferred(first) && first != preference else {
        preference_hint = use_position.preference
        selected_count += 1
        continue
      }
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
  let length = ranges.program_range_length(fragment)
  let weight = if use_cost == 0L {
    1
  } else {
    ((use_cost + length.to_int64() - 1L) / length.to_int64())
    .max(1L)
    .min(2147483647L)
    .to_int()
  }
  if preference_counts is Some(counts) && preference_regs is Some(regs) {
    for index, count in counts {
      if count > selected_count {
        preference_hint = Preferred(regs[index])
        selected_count = count
      }
    }
  }
  {
    value: range.vreg,
    uses,
    range: fragment,
    weight,
    fixed_hint,
    preference_hint,
    location,
  }
}

///|
#valtype
priv enum ValueSegments {
  NoSegments
  OneSegment(Int32)
  SeveralSegments(Array[Int32])
}

///|
// Most values have one fragment. Materialize a list only for a second
// fragment or a split, preserving the original order in both cases.
fn add_value_segment(
  by_value : FixedArray[ValueSegments],
  value : Int32,
  id : Int32,
  capacity~ : Int32 = 2,
) -> Unit {
  match by_value[value] {
    NoSegments => by_value[value] = OneSegment(id)
    OneSegment(first) => {
      let ids = Array(capacity=capacity.max(2))
      ids.push(first)
      ids.push(id)
      by_value[value] = SeveralSegments(ids)
    }
    SeveralSegments(ids) => ids.push(id)
  }
}

///|
fn build_allocation_segments(
  ranges : LiveRangeSet,
  loop_depths~ : Array[Int32] = [],
  allocatable~ : Array[PhysicalReg] = [],
  preordered~ : Bool = false,
  segments~ : Array[AllocationSegment] = [],
) -> (Array[AllocationSegment], FixedArray[ValueSegments]) {
  segments.clear()
  segments.reserve_capacity(ranges.length())
  let mut max_value = -1
  for range in ranges.ranges {
    if range.vreg.id > max_value {
      max_value = range.vreg.id
    }
  }
  let segments_by_value = FixedArray::make(max_value + 1, NoSegments)
  for range in ranges.ranges {
    if !preordered {
      range.sort_ranges(ranges.block_order)
      range.sort_uses(ranges.block_order)
    }
    let capacity = range.fragment_count
    let mut use_start = 0
    let use_count = range.use_count
    for i in 0..<capacity {
      let fragment = range.fragment_at(i)
      while use_start < use_count &&
            range.use_at(use_start).point.compare_with_order(
              fragment.start,
              ranges.block_order,
            ) <
            0 {
        use_start = use_start + 1
      }
      let mut use_end = use_start
      while use_end < use_count &&
            range.use_at(use_end).point.compare_with_order(
              fragment.end,
              ranges.block_order,
            ) <=
            0 {
        use_end = use_end + 1
      }
      let uses : SegmentUses = { start: use_start, end: use_end, }
      let id = segments.length()
      segments.push(
        AllocationSegment(
          range, uses, fragment, loop_depths, ranges, allocatable,
        ),
      )
      add_value_segment(segments_by_value, range.vreg.id, id, capacity~)
    }
  }
  (segments, segments_by_value)
}

///|
fn segment_at(
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  value : VirtualReg,
  point : ProgramPoint,
  block_order : Array[Int32],
) -> Int32? {
  if value.id < 0 || value.id >= segments_by_value.length() {
    return None
  }
  let id = match segments_by_value[value.id] {
    NoSegments => return None
    OneSegment(id) => id
    SeveralSegments(ids) => {
      let mut lo = 0
      let mut hi = ids.length()
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if segments[ids[mid]].range.end.compare_with_order(point, block_order) <
          0 {
          lo = mid + 1
        } else {
          hi = mid
        }
      }
      guard lo < ids.length() else { return None }
      ids[lo]
    }
  }
  if segments[id].range.contains(point, block_order) {
    Some(id)
  } else {
    None
  }
}
