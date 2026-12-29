///|
priv struct BundleTestFunction {
  classes : Array[RegClass]
  spill_kinds : Array[Int32]
  mut spill_checks : Int32
  successors : Array[Array[Int32]]
  parameters : Array[Array[VirtualReg]]
  edge_arguments : Array[Array[Array[VirtualReg]]]
}

///|
#derive(Debug)
priv struct BundlePlanSnapshot {
  range_to_bundle : Array[Int32]
  segment_to_bundle : Array[Int32]
  bundle_ranges : Array[Array[Int32]]
  bundle_segments : Array[Array[Int32]]
}

///|
fn bundle_plan_snapshot(plan : ProductionBundlePlan) -> BundlePlanSnapshot {
  {
    range_to_bundle: plan.range_to_bundle,
    segment_to_bundle: plan.segment_to_bundle,
    bundle_ranges: plan.bundle_ranges,
    bundle_segments: plan.bundle_segments,
  }
}

///|
impl FunctionView for BundleTestFunction with fn value_count(self) -> Int32 {
  self.classes.length()
}

///|
impl FunctionView for BundleTestFunction with fn value_class(self, value) -> RegClass {
  self.classes[value]
}

///|
impl FunctionView for BundleTestFunction with fn value_spill_size(_self, _value) -> Int32 {
  8
}

///|
impl FunctionView for BundleTestFunction with fn value_spill_alignment(
  _self,
  _value,
) -> Int32 {
  8
}

///|
impl FunctionView for BundleTestFunction with fn values_share_spill_slot(
  self,
  lhs,
  rhs,
) -> Bool {
  self.spill_checks += 1
  self.spill_kinds[lhs] == -1 ||
  self.spill_kinds[rhs] == -1 ||
  self.spill_kinds[lhs] == self.spill_kinds[rhs]
}

///|
impl FunctionView for BundleTestFunction with fn has_spill_slot_classes(self) -> Bool {
  !self.spill_kinds.contains(-1)
}

///|
impl FunctionView for BundleTestFunction with fn entry_value_count(_self) -> Int32 {
  0
}

///|
impl FunctionView for BundleTestFunction with fn entry_value_at(
  _self,
  _parameter,
) -> VirtualReg {
  abort("invalid entry value index")
}

///|
impl FunctionView for BundleTestFunction with fn block_count(self) -> Int32 {
  self.successors.length()
}

///|
impl FunctionView for BundleTestFunction with fn block_id_at(_self, block) -> Int32 {
  block
}

///|
impl FunctionView for BundleTestFunction with fn block_parameter_count(
  self,
  block,
) -> Int32 {
  self.parameters[block].length()
}

///|
impl FunctionView for BundleTestFunction with fn block_parameter_at(
  self,
  block,
  parameter,
) -> VirtualReg {
  self.parameters[block][parameter]
}

///|
impl FunctionView for BundleTestFunction with fn block_instruction_count(
  _self,
  _block,
) -> Int32 {
  0
}

///|
impl FunctionView for BundleTestFunction with fn block_instruction_at(
  _self,
  _block,
  _instruction,
) -> Int32 {
  abort("invalid block instruction index")
}

///|
impl FunctionView for BundleTestFunction with fn block_successor_count(
  self,
  block,
) -> Int32 {
  self.successors[block].length()
}

///|
impl FunctionView for BundleTestFunction with fn block_successor_at(
  self,
  block,
  successor,
) -> Int32 {
  self.successors[block][successor]
}

///|
impl FunctionView for BundleTestFunction with fn edge_argument_count(
  self,
  block,
  successor,
) -> Int32 {
  self.edge_arguments[block][successor].length()
}

///|
impl FunctionView for BundleTestFunction with fn edge_argument_at(
  self,
  block,
  successor,
  argument,
) -> VirtualReg {
  self.edge_arguments[block][successor][argument]
}

///|
impl FunctionView for BundleTestFunction with fn instruction_operands(
  _self,
  _instruction,
) -> ArrayView[Operand] {
  let empty : Array[Operand] = []
  empty[:]
}

///|
impl FunctionView for BundleTestFunction with fn instruction_clobbers(
  _self,
  _instruction,
) -> ArrayView[PhysicalReg] {
  let empty : Array[PhysicalReg] = []
  empty[:]
}

///|
fn bundle_test_range(
  id : Int32,
  class : RegClass,
  start : Int32,
  end : Int32,
  fixed_uses : Array[(UseKind, PhysicalReg)],
) -> LiveRange {
  let range = LiveRange(id, { id, class, })
  range.add_range(ProgramRange(ProgramPoint(0, start), ProgramPoint(0, end)))
  for (kind, reg) in fixed_uses {
    range.add_use(UsePosition(ProgramPoint(0, start), kind, FixedReg(reg)))
  }
  range
}

///|
fn spill_test_homes(
  ranges : LiveRangeSet,
  kinds : Array[Int32],
  groups~ : Array[Array[Int32]] = [],
) -> (Array[Int32], Int32) {
  let count = kinds.length()
  let function : BundleTestFunction = {
    classes: Array::make(count, Int),
    spill_kinds: kinds,
    spill_checks: 0,
    successors: [[]],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let (segments, by_value) = build_allocation_segments(ranges)
  let plan = AllocationPlan(count)
  let set_by_value = Array::make(count, -1)
  for index, group in groups {
    for id in group {
      set_by_value[id] = index
    }
  }
  let segment_spill_set = segments.map(segment => set_by_value[segment.value.id])
  assign_value_homes(
    { sink: plan, edits: plan.edits, },
    function,
    MachineEnv([], []),
    ranges,
    segments,
    by_value,
    Array::make(groups.length(), {
      hint: -1,
      spill_bundle: None,
      remaining_splits: 2,
    }),
    segment_spill_set,
  )
  let slots = [
    for i in 0..<count => plan.value_location(i).unwrap().spill_index().unwrap()
  ]
  (slots, function.spill_checks)
}

///|
test "spill homes skip consecutive reused slots only while all overlap" {
  let width = 32
  let count = 2 * width + 2
  let ranges = LiveRangeSet([0])
  for i in 0..<width {
    ranges.add_range(bundle_test_range(i, Int, 0, 1, []))
  }
  // The second wave overlaps internally but misses every first occupant.
  ranges.add_range(bundle_test_range(width, Int, 4, 8, []))
  for i in 1..<width {
    ranges.add_range(bundle_test_range(width + i, Int, 6, 10, []))
  }
  // Only slot 0 is free at 9. At 5 the first free slot is 1.
  ranges.add_range(bundle_test_range(2 * width, Int, 9, 9, []))
  ranges.add_range(bundle_test_range(2 * width + 1, Int, 5, 5, []))
  let (slots, checks) = spill_test_homes(ranges, Array::make(count, 0))
  for i in 0..<count {
    assert_eq(slots[i], i % width)
  }
  assert_true(checks <= 4 * width, msg="\{checks} spill compatibility checks")
}

///|
test "spill homes skip consecutive slots that conflict on the last fragment" {
  let n = 128
  let ranges = LiveRangeSet([0])
  for i in 0..<n {
    let range = bundle_test_range(i, Int, 2 * i, 2 * i + 1, [])
    let start = 4 * n + i % 2
    range.add_range(
      ProgramRange(ProgramPoint(0, start), ProgramPoint(0, start + 1)),
    )
    ranges.add_range(range)
  }
  // The gap before all the tails remains available in slot zero.
  ranges.add_range(bundle_test_range(n, Int, 3 * n, 3 * n + 1, []))
  let (slots, checks) = spill_test_homes(ranges, Array::make(n + 1, 0))
  for i in 0..<n {
    assert_eq(slots[i], i)
  }
  assert_eq(slots[n], 0)
  assert_true(checks < 4 * n, msg="\{checks} compatibility checks")
}

///|
test "disjoint spill homes reuse each kind in both time directions" {
  let count = 128
  let ranges = LiveRangeSet([0])
  let kinds = [ for i in 0..<count => i % 2 ]
  for i in 0..<count {
    let start = if kinds[i] == 0 { count + i } else { count - i }
    ranges.add_range(bundle_test_range(i, Int, start, start + 1, []))
  }
  let (slots, checks) = spill_test_homes(ranges, kinds)
  assert_eq(slots, kinds)
  assert_true(checks <= 4 * count, msg="\{checks} spill compatibility checks")
}

///|
test "spill homes preserve holes and inclusive fragment endpoints" {
  let ranges = LiveRangeSet([0])
  let first = bundle_test_range(0, Int, 0, 1, [])
  first.add_range(ProgramRange(ProgramPoint(0, 8), ProgramPoint(0, 10)))
  ranges.add_range(first)
  ranges.add_range(bundle_test_range(1, Int, 3, 4, []))
  ranges.add_range(bundle_test_range(2, Int, 10, 11, []))
  let last = bundle_test_range(3, Int, 2, 2, [])
  last.add_range(ProgramRange(ProgramPoint(0, 9), ProgramPoint(0, 9)))
  ranges.add_range(last)
  let (slots, _) = spill_test_homes(ranges, [0, 0, 0, 0])
  debug_inspect(slots, content="[0, 0, 1, 1]")
}

///|
test "interior spill reuse indexes fragments and subsequent additions" {
  let n = 128
  let ranges = LiveRangeSet([0])
  for i in 0..<n {
    let start = if i == 1 { n * 4 } else { 4 * i }
    ranges.add_range(bundle_test_range(i, Int, start, start + 1, []))
  }
  let split = bundle_test_range(n, Int, 2, 3, [])
  split.add_range(ProgramRange(ProgramPoint(0, 10), ProgramPoint(0, 11)))
  ranges.add_range(split)
  ranges.add_range(bundle_test_range(n + 1, Int, 11, 11, []))
  ranges.add_range(bundle_test_range(n + 2, Int, 6, 7, []))
  ranges.add_range(bundle_test_range(n + 3, Int, 7, 7, []))
  let (slots, checks) = spill_test_homes(ranges, Array::make(n + 4, 0))
  for i in 0..<(n + 1) {
    assert_eq(slots[i], 0)
  }
  debug_inspect(slots[n + 1:].to_owned(), content="[1, 0, 1]")
  assert_true(checks < 8 * n, msg="\{checks} compatibility checks")
}

///|
test "ordered spills and a single inversion need at most one history scan" {
  let n = 128
  for swap in [false, true] {
    let ranges = LiveRangeSet([0])
    for i in 0..<n {
      let pos = if swap && (i == 16 || i == 17) { i ^ 1 } else { i }
      ranges.add_range(bundle_test_range(i, Int, 2 * pos, 2 * pos + 1, []))
    }
    let (slots, checks) = spill_test_homes(ranges, Array::make(n, 0))
    assert_true(slots.all(slot => slot == 0))
    // One pool lookup per value after the first. Only the inversion
    // needs a bidirectional check against the 17 previous occupants.
    assert_eq(checks, n - 1 + (if swap { 2 * 17 } else { 0 }))
  }
}

///|
test "interleaved spill groups bound work within the first interior probe" {
  let n = 128
  let ranges = LiveRangeSet([0])
  for i in 0..<(2 * n) {
    ranges.add_range(bundle_test_range(i, Int, 2 * i, 2 * i + 1, []))
  }
  let groups = [[ for i in 0..<n => 2 * i ], [ for i in 0..<n => 2 * i + 1 ]]
  let (slots, checks) = spill_test_homes(ranges, Array::make(2 * n, 0), groups~)
  assert_true(slots.all(slot => slot == 0))
  assert_true(checks <= 8 * n, msg="\{checks} compatibility checks")
}

///|
test "an interrupted fragment scan still catches a late conflict" {
  let n = 32
  let ranges = LiveRangeSet([0])
  for i in 0..<n {
    ranges.add_range(bundle_test_range(i, Int, 256 + 2 * i, 257 + 2 * i, []))
  }
  // Exhaust the budget against the newest occupant, then conflict with
  // the oldest one at the last fragment's inclusive endpoint.
  let split = bundle_test_range(n, Int, 0, 0, [])
  for i in 1..<=128 {
    let point = ProgramPoint(0, 2 * i)
    split.add_range(ProgramRange(point, point))
  }
  ranges.add_range(split)
  let (slots, checks) = spill_test_homes(ranges, Array::make(n + 1, 0))
  assert_eq(slots[n], 1)
  assert_true(checks < 2 * n, msg="\{checks} compatibility checks")
}

///|
test "indexed spill groups retain the longer fragment and later additions" {
  let ranges = LiveRangeSet([0])
  for i in 0..<16 {
    // Repeated interior scans trigger indexing before the late probes.
    let start = if i == 1 { 154 } else { 10 * i }
    ranges.add_range(bundle_test_range(i, Int, start, start + 1, []))
  }
  ranges.add_range(bundle_test_range(16, Int, 2, 8, []))
  ranges.add_range(bundle_test_range(17, Int, 4, 5, []))
  ranges.add_range(bundle_test_range(18, Int, 7, 7, []))
  ranges.add_range(bundle_test_range(19, Int, 160, 164, []))
  ranges.add_range(bundle_test_range(20, Int, 170, 174, []))
  // The last addition misses 162. Only catching up on the full suffix
  // finds the earlier overlapping interval.
  ranges.add_range(bundle_test_range(21, Int, 162, 162, []))
  // The consecutive-slot shortcut no longer covers [2, 8]. The index
  // must still see its tail beyond the nested interval [4, 5].
  ranges.add_range(bundle_test_range(22, Int, 7, 7, []))
  let (slots, _) = spill_test_homes(ranges, Array::make(23, 0), groups=[
    [16, 17],
  ])
  debug_inspect(slots[16:].to_owned(), content="[0, 0, 1, 0, 0, 1, 2]")
}

///|
test "non-transitive spill compatibility checks all occupants" {
  let ranges = LiveRangeSet([0])
  for i in 0..<3 {
    ranges.add_range(bundle_test_range(i, Int, i, i, []))
  }
  // The wildcard shares with either kind, but 0 and 1 cannot share.
  let (slots, _) = spill_test_homes(ranges, [-1, 0, 1])
  debug_inspect(slots, content="[0, 0, 1]")
}

///|
test "a spill group reserves its global slot for every member" {
  let ranges = LiveRangeSet([0])
  ranges.add_range(bundle_test_range(0, Int, 0, 1, []))
  ranges.add_range(bundle_test_range(1, Int, 2, 3, []))
  ranges.add_range(bundle_test_range(2, Int, 8, 9, []))
  ranges.add_range(bundle_test_range(3, Int, 7, 10, []))
  // Value 2 overlaps only the later member of the group in the second pool.
  let (slots, _) = spill_test_homes(ranges, [0, 1, 1, 1], groups=[[1, 3]])
  debug_inspect(slots, content="[0, 1, 2, 1]")
}

///|
test "spill groups skip conflicting slots and reuse holes between members" {
  let width = 64
  let ranges = LiveRangeSet([0])
  let groups = [ for i in 0..<width => [i, width + i] ]
  for i in 0..<width {
    ranges.add_range(bundle_test_range(i, Int, 0, 1, []))
  }
  for i in 0..<width {
    ranges.add_range(bundle_test_range(width + i, Int, 8, 9, []))
  }
  ranges.add_range(bundle_test_range(2 * width, Int, 3, 5, []))
  ranges.add_range(bundle_test_range(2 * width + 1, Int, 9, 10, []))
  let (slots, checks) = spill_test_homes(
    ranges,
    Array::make(2 * width + 2, 0),
    groups~,
  )
  for i in 0..<(2 * width) {
    assert_eq(slots[i], i % width)
  }
  assert_eq(slots[2 * width], 0)
  assert_eq(slots[2 * width + 1], width)
  assert_true(checks <= width * 8, msg="\{checks} compatibility checks")
}

///|
test "a large spill group checks a single class representative" {
  let n = 128
  let ranges = LiveRangeSet([0])
  for i in 0..<n {
    ranges.add_range(bundle_test_range(i, Int, i, i, []))
  }
  let (slots, checks) = spill_test_homes(ranges, Array::make(n, 0), groups=[
    [
      for i in 0..<n => i
    ],
  ])
  assert_true(slots.all(slot => slot == 0))
  assert_true(checks <= 2 * n, msg="\{checks} compatibility checks")
}

///|
test "segment metadata follows custom block order in one use pass" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let ranges = LiveRangeSet([1, 0])
  let range = LiveRange(0, { id: 0, class: Int, })
  range.add_range(ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 1)))
  range.add_range(ProgramRange(ProgramPoint(1, 10), ProgramPoint(1, 11)))
  range.add_use(
    UsePosition(ProgramPoint(0, 0), LiveUse, AnyReg).with_preference(Some(r1)),
  )
  range.add_use(UsePosition(ProgramPoint(1, 10), LiveDef, FixedReg(r0)))
  range.add_use(
    UsePosition(ProgramPoint(0, 1), LiveUse, AnyLocation).with_preference(
      Some(r1),
    ),
  )
  ranges.add_range(range)
  let (segments, _) = build_allocation_segments(ranges, loop_depths=[0], allocatable=[
    r0, r1,
  ])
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
      #|[(2500, true, Some(p0:int), None), (1500, false, None, Some(p1:int))]
    ),
  )
}

///|
test "split metadata includes every use at the boundary in program order" {
  let reg : PhysicalReg = { id: 0, class: Int, }
  let ranges = LiveRangeSet([1, 0])
  let range = LiveRange(0, { id: 0, class: Int, })
  let point = ProgramPoint(0, 2)
  range.add_use(UsePosition(ProgramPoint(1, 3), LiveUse, AnyReg))
  range.add_use(UsePosition(point, LiveUse, FixedReg(reg)))
  range.add_use(UsePosition(point, LiveUse, AnyReg))
  range.add_use(UsePosition(ProgramPoint(0, 3), LiveDef, AnyReg))
  range.add_range(ProgramRange(point, point))
  ranges.add_range(range)
  let (segments, _) = build_allocation_segments(
    ranges,
    allocatable=[reg],
    preordered=true,
  )
  let metadata = segments[0]
  assert_eq(metadata.weight, 5000)
  assert_eq(metadata.fixed_hint.as_option(), Some(reg))
}

///|
test "production bundle plan follows transitive SSA edge affinities" {
  let ranges = LiveRangeSet([0, 1, 2])
  let first = bundle_test_range(0, Int, 0, 2, [])
  first.add_range(ProgramRange(ProgramPoint(0, 12), ProgramPoint(0, 14)))
  ranges.add_range(first)
  ranges.add_range(bundle_test_range(1, Int, 4, 6, []))
  ranges.add_range(bundle_test_range(2, Int, 8, 10, []))
  let (segments, _) = build_allocation_segments(ranges)
  let function : BundleTestFunction = {
    classes: [Int, Int, Int],
    spill_kinds: [0, 0, 0],
    spill_checks: 0,
    successors: [[1], [2], []],
    parameters: [[], [{ id: 1, class: Int, }], [{ id: 2, class: Int, }]],
    edge_arguments: [[[{ id: 0, class: Int, }]], [[{ id: 1, class: Int, }]], []],
  }
  let verified = build_production_bundle_plan(function, ranges, segments)
  let unchecked = build_production_bundle_plan(
    function,
    ranges,
    segments,
    verify=false,
  )
  inspect(unchecked.bundle_segments == verified.bundle_segments, content="true")
  inspect(unchecked.bundle_ranges.is_empty(), content="true")
  inspect(unchecked.segment_to_bundle.is_empty(), content="true")
  debug_inspect(
    bundle_plan_snapshot(verified),
    content=(
      #|{
      #|  range_to_bundle: [0, 0, 0],
      #|  segment_to_bundle: [0, 0, 0, 0],
      #|  bundle_ranges: [[0, 1, 2]],
      #|  bundle_segments: [[0, 2, 3, 1]],
      #|}
    ),
  )
}

///|
test "spill-home groups follow spillset lineage after layout sorting" {
  let ranges = LiveRangeSet([0])
  ranges.add_range(bundle_test_range(2, Int, 4, 6, []))
  ranges.add_range(bundle_test_range(0, Int, 0, 2, []))
  ranges.add_range(bundle_test_range(1, Int, 8, 10, []))
  let (segments, _) = build_allocation_segments(ranges)
  let function : BundleTestFunction = {
    classes: [Int, Int, Int],
    spill_kinds: [0, 0, 1],
    spill_checks: 0,
    successors: [[]],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = build_production_bundle_plan_from_range_edges(ranges, segments, [
    (0, 1),
  ])
  let spill_sets : Array[SpillSet] = plan.bundle_segments.map(_ => {
    hint: -1,
    spill_bundle: None,
    remaining_splits: 2,
  })
  debug_inspect(
    build_spill_home_groups(
      function,
      segments,
      spill_sets,
      plan.segment_to_bundle,
      [None, None, None],
      None,
    ),
    content="([0, 0, -1], [[{ id: 0, class: Int }, { id: 1, class: Int }]])",
  )
  // A value live across a second return cannot share even within a spill set.
  debug_inspect(
    build_spill_home_groups(
      function,
      segments,
      spill_sets,
      plan.segment_to_bundle,
      [None, None, None],
      Some([true, false, false]),
    ),
    content="([-1, -1, -1], [])",
  )
  debug_inspect(
    build_spill_home_groups(
      { ..function, spill_kinds: [0, 1, 2], },
      segments,
      spill_sets,
      plan.segment_to_bundle,
      [None, None, None],
      None,
    ),
    content="([-1, -1, -1], [])",
  )
}

///|
test "bundle conflict search preserves holes and fixed early endpoints" {
  fn span(i : Int32) -> BundlePlanSpan {
    bundle_span(ProgramRange(ProgramPoint(0, i), ProgramPoint(0, i)), [0])
  }
  let run = [ for i in 0..<64 => span(i * 4) ]
  for i in 0..<260 {
    let point = [span(i)]
    assert_eq(
      bundle_spans_conflict(run, false, point, false),
      i <= 252 && i % 4 == 0,
    )
    let fixed = i <= 253 && i % 4 <= 1
    assert_eq(bundle_spans_conflict(run, false, point, true), fixed)
    assert_eq(bundle_spans_conflict(point, true, run, false), fixed)
  }
  assert_false(bundle_spans_conflict([], true, run, true))
  // Alternate short skips and long jumps, ending exactly on a fixed def.
  let gaps = [ for i in 0..<6 => span(i * 20 + 17) ]
  gaps.push(span(249))
  assert_false(bundle_spans_conflict(run, false, gaps, false))
  assert_true(bundle_spans_conflict(run, false, gaps, true))
  assert_true(bundle_spans_conflict(gaps, true, run, false))
}

///|
test "production bundle plan rejects incompatible range contracts" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let ranges = LiveRangeSet([0])
  ranges.add_range(bundle_test_range(0, Int, 0, 2, []))
  ranges.add_range(bundle_test_range(1, Int, 1, 3, []))
  ranges.add_range(bundle_test_range(2, Float, 4, 6, []))
  ranges.add_range(bundle_test_range(3, Int, 4, 6, [(LiveUse, r0)]))
  ranges.add_range(bundle_test_range(4, Int, 8, 10, [(LiveUse, r1)]))
  ranges.add_range(
    bundle_test_range(5, Int, 12, 14, [(LiveUse, r0), (LiveUse, r1)]),
  )
  ranges.add_range(bundle_test_range(6, Int, 16, 18, []))
  ranges.add_range(bundle_test_range(7, Int, 20, 23, []))
  ranges.add_range(bundle_test_range(8, Int, 23, 25, [(LiveDef, r0)]))
  ranges.add_range(bundle_test_range(9, Int, 26, 28, [(LiveUse, r0)]))
  ranges.add_range(bundle_test_range(10, Int, 30, 32, [(LiveUse, r0)]))
  ranges.add_range(bundle_test_range(11, Int, 34, 36, []))
  ranges.add_range(bundle_test_range(12, Int, 37, 39, []))
  let (segments, _) = build_allocation_segments(ranges)
  debug_inspect(
    bundle_plan_snapshot(
      build_production_bundle_plan_from_range_edges(ranges, segments, [
        (0, 1),
        (0, 2),
        (3, 4),
        (5, 6),
        (7, 8),
        (9, 10),
        (11, 12),
      ]),
    ),
    content=(
      #|{
      #|  range_to_bundle: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 10, 10],
      #|  segment_to_bundle: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 10, 10],
      #|  bundle_ranges: [[0], [1], [2], [3], [4], [5], [6], [7], [8], [9, 10], [11, 12]],
      #|  bundle_segments: [[0], [1], [2], [3], [4], [5], [6], [7], [8], [9, 10], [11, 12]],
      #|}
    ),
  )
}

///|
test "segment spill costs do not wrap for deeply nested hot uses" {
  let range = LiveRange(0, { id: 0, class: Int, })
  let fragment = ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2))
  range.add_range(fragment)
  for point in 0..<3 {
    range.add_use(UsePosition(ProgramPoint(0, point), LiveUse, AnyReg))
  }
  let ranges = LiveRangeSet([0])
  ranges.add_range(range)
  let metadata = AllocationSegment(
    range,
    { start: 0, end: range.uses.length(), },
    fragment,
    [10],
    ranges,
    [],
  )
  assert_eq(metadata.weight, 1048577000)
}

///|
test "an early definition conflicts with a use ending at the same point" {
  let ranges = LiveRangeSet([0])
  ranges.add_range(bundle_test_range(0, Int, 0, 2, []))
  ranges.add_range(bundle_test_range(1, Int, 2, 4, []))
  let (segments, _) = build_allocation_segments(ranges)
  for edge in [(0, 1), (1, 0)] {
    let plan = build_production_bundle_plan_from_range_edges(ranges, segments, [
      edge,
    ])
    assert_not_eq(plan.range_to_bundle[0], plan.range_to_bundle[1])
  }
}

///|
fn UsePreference::as_option(self : UsePreference) -> PhysicalReg? {
  match self {
    NoPreference => None
    Preferred(reg) => Some(reg)
  }
}

///|
test "segment preferences favor the first allocatable register on a tie" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let other : PhysicalReg = { id: 2, class: Int, }
  let ranges = LiveRangeSet([0])
  let range = bundle_test_range(0, Int, 0, 4, [])
  let hints = []
  for index, reg in [other, r1, r0, r0, r1] {
    range.add_use(
      UsePosition(ProgramPoint(0, index), LiveUse, AnyReg).with_preference(
        Some(reg),
      ),
    )
    let meta = AllocationSegment(
      range,
      { start: 0, end: range.uses.length(), },
      range.ranges[0],
      [],
      ranges,
      [r0, r1],
    )
    hints.push(meta.preference_hint.as_option().map(reg => reg.id))
  }
  debug_inspect(hints, content="[None, Some(1), Some(1), Some(0), Some(1)]")
}
