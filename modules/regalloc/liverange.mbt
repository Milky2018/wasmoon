///|
#derive(Eq)
#valtype
priv struct ProgramPoint {
  block : Int32
  inst : Int32
}

///|
fn ProgramPoint::ProgramPoint(block : Int32, inst : Int32) -> ProgramPoint {
  { block, inst, }
}

///|
fn ProgramPoint::compare_with_order(
  self : ProgramPoint,
  other : ProgramPoint,
  block_order : Array[Int32],
) -> Int32 {
  let lhs_block = if self.block >= 0 && self.block < block_order.length() {
    block_order[self.block]
  } else {
    self.block
  }
  let rhs_block = if other.block >= 0 && other.block < block_order.length() {
    block_order[other.block]
  } else {
    other.block
  }
  compare_program_positions(lhs_block, self.inst, rhs_block, other.inst)
}

///|
fn compare_program_positions(
  lhs_block : Int32,
  lhs_inst : Int32,
  rhs_block : Int32,
  rhs_inst : Int32,
) -> Int32 {
  if lhs_block < rhs_block {
    -1
  } else if lhs_block > rhs_block {
    1
  } else if lhs_inst < rhs_inst {
    -1
  } else if lhs_inst > rhs_inst {
    1
  } else {
    0
  }
}

///|
#valtype
priv struct ProgramRange {
  start : ProgramPoint
  end : ProgramPoint
}

///|
fn ProgramRange::ProgramRange(
  start : ProgramPoint,
  end : ProgramPoint,
) -> ProgramRange {
  { start, end, }
}

///|
fn ProgramRange::contains(
  self : ProgramRange,
  point : ProgramPoint,
  block_order : Array[Int32],
) -> Bool {
  self.start.compare_with_order(point, block_order) <= 0 &&
  point.compare_with_order(self.end, block_order) <= 0
}

///|
priv enum UseKind {
  LiveDef
  LiveUse
  LiveUseDef
}

///|
#valtype
priv enum UsePreference {
  NoPreference
  Preferred(PhysicalReg)
}

///|
fn UsePreference::from_option(preference : PhysicalReg?) -> UsePreference {
  match preference {
    None => NoPreference
    Some(reg) => Preferred(reg)
  }
}

///|
#valtype
priv struct UsePosition {
  point : ProgramPoint
  kind : UseKind
  constraint : OperandConstraint
  preference : UsePreference
}

///|
fn UsePosition::UsePosition(
  point : ProgramPoint,
  kind : UseKind,
  constraint : OperandConstraint,
) -> UsePosition {
  { point, kind, constraint, preference: NoPreference, }
}

///|
// Most values have a single fragment and at most a definition and one read.
// Keep these in the live range itself. Only grow arrays on overflow.
priv struct LiveRange {
  id : Int32
  vreg : VirtualReg
  mut fragment_count : Int32
  mut fragment : ProgramRange
  mut fragments : Array[ProgramRange]?
  mut use_count : Int32
  mut first_use : UsePosition
  mut second_use : UsePosition
  mut uses : Array[UsePosition]?
}

///|
fn LiveRange::LiveRange(id : Int32, vreg : VirtualReg) -> LiveRange {
  let point = ProgramPoint(0, 0)
  let unused = UsePosition(point, LiveDef, AnyReg)
  {
    id,
    vreg,
    fragment_count: 0,
    fragment: ProgramRange(point, point),
    fragments: None,
    use_count: 0,
    first_use: unused,
    second_use: unused,
    uses: None,
  }
}

///|
#inline
fn LiveRange::fragment_at(self : LiveRange, i : Int32) -> ProgramRange {
  if self.fragments is Some(items) {
    items[i]
  } else {
    guard i == 0 && self.fragment_count == 1 else {
      abort("invalid fragment index")
    }
    self.fragment
  }
}

///|
#inline
fn LiveRange::use_at(self : LiveRange, i : Int32) -> UsePosition {
  if self.uses is Some(items) {
    items[i]
  } else {
    guard i >= 0 && i < self.use_count else { abort("invalid use index") }
    if i == 0 {
      self.first_use
    } else {
      self.second_use
    }
  }
}

///|
fn LiveRange::add_range(self : LiveRange, range : ProgramRange) -> Unit {
  match self.fragment_count {
    0 => self.fragment = range
    1 => self.fragments = Some([self.fragment, range])
    _ => self.fragments.unwrap().push(range)
  }
  self.fragment_count += 1
}

///|
#inline
fn LiveRange::replace_last_fragment(
  self : LiveRange,
  range : ProgramRange,
) -> Unit {
  if self.fragments is Some(items) {
    items[self.fragment_count - 1] = range
  } else {
    self.fragment = range
  }
}

///|
#inline
fn LiveRange::reverse_fragments(self : LiveRange) -> Unit {
  if self.fragments is Some(items) {
    items.rev_in_place()
  }
}

///|
fn LiveRange::sort_uses(self : LiveRange, block_order : Array[Int32]) -> Unit {
  guard self.uses is Some(uses) else {
    if self.use_count == 2 &&
      self.first_use.point.compare_with_order(
        self.second_use.point,
        block_order,
      ) >
      0 {
      let first = self.first_use
      self.first_use = self.second_use
      self.second_use = first
    }
    return
  }
  let count = uses.length()
  let mut sorted = true
  for i in 1..<count {
    if uses[i - 1].point.compare_with_order(uses[i].point, block_order) > 0 {
      sorted = false
      break
    }
  }
  if !sorted {
    uses.sort_by((a, b) => a.point.compare_with_order(b.point, block_order))
  }
}

///|
fn LiveRange::sort_ranges(self : LiveRange, block_order : Array[Int32]) -> Unit {
  guard self.fragments is Some(items) else { return }
  let count = items.length()
  let mut sorted = true
  for i in 1..<count {
    let prev = items[i - 1]
    let curr = items[i]
    let by_start = prev.start.compare_with_order(curr.start, block_order)
    if by_start > 0 ||
      (by_start == 0 && prev.end.compare_with_order(curr.end, block_order) > 0) {
      sorted = false
      break
    }
  }
  if !sorted {
    items.sort_by(fn(a, b) {
      let by_start = a.start.compare_with_order(b.start, block_order)
      if by_start != 0 {
        by_start
      } else {
        a.end.compare_with_order(b.end, block_order)
      }
    })
  }
}

///|
fn LiveRange::add_use(self : LiveRange, use_pos : UsePosition) -> Unit {
  match self.use_count {
    0 => self.first_use = use_pos
    1 => self.second_use = use_pos
    2 => self.uses = Some([self.first_use, self.second_use, use_pos])
    _ => self.uses.unwrap().push(use_pos)
  }
  self.use_count += 1
}

///|
priv struct LiveRangeSet {
  ranges : Array[LiveRange]
  mut private_spills : FixedArray[Bool]?
  block_order : Array[Int32]
  block_ends : Array[Int32]
  blocks_by_order : Array[Int32]
  loop_depths : Array[Int32]
  block_offsets : Array[Int64]
  int_ranges_by_id : Array[LiveRange?]
  float_ranges_by_id : Array[LiveRange?]
  vector_ranges_by_id : Array[LiveRange?]
}

///|
fn LiveRangeSet::LiveRangeSet(block_order : Array[Int32]) -> LiveRangeSet {
  {
    ranges: [],
    private_spills: None,
    block_order,
    block_ends: Array::make(block_order.length(), -1),
    blocks_by_order: [],
    loop_depths: [],
    block_offsets: Array::make(block_order.length(), 0L),
    int_ranges_by_id: [],
    float_ranges_by_id: [],
    vector_ranges_by_id: [],
  }
}

///|
fn LiveRangeSet::compute_block_offsets(self : LiveRangeSet) -> Unit {
  let mut offset = 0L
  for block in self.blocks_by_order {
    if block >= 0 {
      self.block_offsets[block] = offset
      offset = offset + self.block_ends[block].to_int64() + 2L
    }
  }
}

///|
fn LiveRangeSet::program_range_length(
  self : LiveRangeSet,
  range : ProgramRange,
) -> Int32 {
  if range.start.block == range.end.block {
    return (range.end.inst - range.start.inst).abs() + 1
  }
  let start_block = range.start.block
  let end_block = range.end.block
  if start_block < 0 ||
    start_block >= self.block_offsets.length() ||
    end_block < 0 ||
    end_block >= self.block_offsets.length() {
    return 1
  }
  let start = self.block_offsets[start_block] + range.start.inst.to_int64() + 1L
  let end = self.block_offsets[end_block] + range.end.inst.to_int64() + 1L
  (end - start + 1L).max(1L).min(2_147_483_647L).to_int()
}

///|
fn LiveRangeSet::ranges_by_id_for_class(
  self : LiveRangeSet,
  class : RegClass,
) -> Array[LiveRange?] {
  match class {
    Int => self.int_ranges_by_id
    Float => self.float_ranges_by_id
    Vector => self.vector_ranges_by_id
    FpVector => self.float_ranges_by_id
  }
}

///|
fn LiveRangeSet::add_range(self : LiveRangeSet, range : LiveRange) -> Unit {
  self.ranges.push(range)
  if range.vreg.id >= 0 {
    let ranges_by_id = self.ranges_by_id_for_class(range.vreg.class)
    while range.vreg.id >= ranges_by_id.length() {
      ranges_by_id.push(None)
    }
    ranges_by_id[range.vreg.id] = Some(range)
  }
}

///|
fn LiveRangeSet::length(self : LiveRangeSet) -> Int32 {
  self.ranges.length()
}

///|
fn LiveRangeSet::get_by_vreg(
  self : LiveRangeSet,
  vreg : VirtualReg,
) -> LiveRange? {
  if vreg.id < 0 {
    return None
  }
  match vreg.class {
    Int => range_at(self.int_ranges_by_id, vreg.id)
    Float | FpVector => range_at(self.float_ranges_by_id, vreg.id)
    Vector => range_at(self.vector_ranges_by_id, vreg.id)
  }
}

///|
#inline
fn range_at(ranges : Array[LiveRange?], id : Int32) -> LiveRange? {
  if id < ranges.length() {
    ranges[id]
  } else {
    None
  }
}

///|
fn use_kind_of_role(role : OperandRole) -> UseKind {
  match role {
    Def => LiveDef
    Use => LiveUse
    UseDef => LiveUseDef
  }
}

///|
fn find_or_create_live_range(
  ranges : LiveRangeSet,
  vreg : VirtualReg,
) -> LiveRange {
  match ranges.get_by_vreg(vreg) {
    Some(range) => range
    None => {
      let range = LiveRange(ranges.ranges.length(), vreg)
      ranges.add_range(range)
      range
    }
  }
}

///|
fn add_live_range_fragment(
  ranges : LiveRangeSet,
  vreg : VirtualReg,
  start : ProgramPoint,
  end : ProgramPoint,
) -> Unit {
  // Fragments arrive in reverse program order. A UseDef shares its point
  // with the next fragment, and live-through blocks meet at their boundaries.
  let live = find_or_create_live_range(ranges, vreg)
  let last = live.fragment_count - 1
  if last >= 0 {
    let next = live.fragment_at(last)
    if end == next.start ||
      (
        next.start.inst == -1 &&
        end.inst == ranges.block_ends[end.block] &&
        ranges.block_order[next.start.block] ==
        ranges.block_order[end.block] + 1
      ) {
      live.replace_last_fragment(ProgramRange(start, next.end))
      return
    }
  }
  live.add_range(ProgramRange(start, end))
}
