///|
#derive(Debug)
priv enum BundleStateSnapshot {
  SnapshotPending
  SnapshotReg(PhysicalReg)
  SnapshotDeferredSpill
  SnapshotSpill
  SnapshotSplit
}

///|
#derive(Debug)
priv enum SegmentLocationSnapshot {
  SnapshotUnallocated
  SnapshotSegmentReg(PhysicalReg)
  SnapshotSegmentSpill
}

///|
#derive(Debug)
priv struct BundleSnapshot {
  id : Int32
  segments : Array[Int32]
  priority : Int32
  weight : Int32
  has_fixed_constraint : Bool
  state : BundleStateSnapshot
}

///|
#derive(Debug)
priv struct BundleQueueSnapshot {
  bundles : Array[BundleSnapshot]
  order : Array[Int32]
}

///|
#derive(Debug)
priv struct BundleAllocationSnapshot {
  bundles : Array[BundleSnapshot]
  segment_owner : Array[Int32]
  segment_locations : Array[SegmentLocationSnapshot]
}

///|
#derive(Debug)
priv struct BundleProbeSnapshot {
  conflicts : Array[Int32]
  conflict_cost : Int32
  first_conflict : ProgramPoint?
  clobbered : Bool
  can_evict : Bool
}

///|
#derive(Debug)
priv struct BundleEvictionSnapshot {
  bundles : Array[BundleSnapshot]
  segment_locations : Array[SegmentLocationSnapshot]
  occupied : Array[Array[Int32]]
  requeued : Array[Int32]
}

///|
#derive(Debug)
priv struct GapSplitSnapshot {
  before : Int32?
  spill : Int32
  after : Int32?
  ranges : Array[ProgramRange]
  owners : Array[Int32]
  spill_sets : Array[Int32]
  use_free : Array[Bool]
  weights : Array[Int32]
}

///|
fn optional_program_point_snapshot(
  value : OptionalProgramPoint,
) -> ProgramPoint? {
  if value.present {
    Some(value.point)
  } else {
    None
  }
}

///|
fn probe_first_conflict_snapshot(probe : BundleRegisterProbe) -> ProgramPoint? {
  if probe.has_first_conflict {
    Some(probe.first_conflict)
  } else {
    None
  }
}

///|
fn snapshot_bundle_state(state : AllocationBundleState) -> BundleStateSnapshot {
  match state {
    BundlePending => SnapshotPending
    BundleReg(reg) => SnapshotReg(reg)
    BundleDeferredSpill => SnapshotDeferredSpill
    BundleSpill => SnapshotSpill
    BundleSplit => SnapshotSplit
  }
}

///|
fn snapshot_segment_location(
  location : SegmentLocation,
) -> SegmentLocationSnapshot {
  match location {
    Unassigned => SnapshotUnallocated
    SegmentReg(reg) => SnapshotSegmentReg(reg)
    SegmentSpill => SnapshotSegmentSpill
  }
}

///|
fn snapshot_bundles(context : AllocationContext) -> Array[BundleSnapshot] {
  Array::makei(context.states.length(), bundle => {
    id: bundle,
    segments: context.segments[bundle],
    priority: context.priorities[bundle],
    weight: context.weights[bundle],
    has_fixed_constraint: context.fixed_constraints[bundle],
    state: snapshot_bundle_state(context.states[bundle]),
  })
}

///|
fn snapshot_bundle_allocation(
  context : AllocationContext,
  segments : Array[AllocationSegment],
  segment_owner : Array[Int32],
) -> BundleAllocationSnapshot {
  {
    bundles: snapshot_bundles(context),
    segment_owner,
    segment_locations: segments.map(segment => {
      snapshot_segment_location(segment.location)
    }),
  }
}

///|
fn test_allocation_context(
  bundle_segments : Array[Array[Int32]],
  segments : Array[AllocationSegment],
  block_order : Array[Int32],
) -> AllocationContext {
  let context = AllocationContext::for_session([], AllocationSession())
  for spill_set, segment_ids in bundle_segments {
    let ordered = segment_ids.copy()
    ordered.sort_by((left, right) => {
      let by_end = segments[left].range.end.compare_with_order(
        segments[right].range.end,
        block_order,
      )
      if by_end != 0 {
        by_end
      } else {
        left - right
      }
    })
    context.add_bundle(ordered, segments, spill_set) |> ignore
  }
  context
}

///|
test "range split isolates the use-free gap and preserves spillset lineage" {
  let ranges = LiveRangeSet([0])
  let live_range = bundle_test_range(0, Int, 0, 10, [])
  live_range.add_use(UsePosition(ProgramPoint(0, 0), LiveDef, AnyLocation))
  live_range.add_use(UsePosition(ProgramPoint(0, 10), LiveUse, AnyReg))
  ranges.add_range(live_range)
  let (segments, segments_by_value) = build_allocation_segments(ranges)
  fn segment_at_inst(inst : Int32) -> Int32? {
    segment_at(
      segments,
      segments_by_value,
      live_range.vreg,
      ProgramPoint(0, inst),
      [0],
    )
  }
  debug_inspect(
    [0, 5, 10, 11].map(segment_at_inst),
    content="[Some(0), Some(0), Some(0), None]",
  )
  let owners = [4]
  let spill_sets = [0]
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    Array::make(5, 0),
    [0],
  )
  let splitter : SegmentSplitter = {
    spill: [],
    occupied,
    segments_by_value,
    segment_spill_set: spill_sets,
    ranges,
    loop_depths: [0],
    allocatable: [],
  }
  let parts = splitter.split_segment_around_gap(0, ProgramPoint(0, 5)).unwrap()
  debug_inspect(
    [0, 5, 10, 11].map(segment_at_inst),
    content="[Some(0), Some(1), Some(2), None]",
  )
  debug_inspect(
    GapSplitSnapshot::{
      before: parts.before,
      spill: parts.spill.unwrap(),
      after: parts.after,
      ranges: segments.map(segment => segment.range),
      owners,
      spill_sets,
      use_free: segments.map(segment => segment.uses.start == segment.uses.end),
      weights: segments.map(segment => segment.weight),
    },
    content=(
      #|{
      #|  before: Some(0),
      #|  spill: 1,
      #|  after: Some(2),
      #|  ranges: [
      #|    { start: { block: 0, inst: 0 }, end: { block: 0, inst: 0 } },
      #|    { start: { block: 0, inst: 1 }, end: { block: 0, inst: 9 } },
      #|    { start: { block: 0, inst: 10 }, end: { block: 0, inst: 10 } },
      #|  ],
      #|  owners: [4, 4, 4],
      #|  spill_sets: [0, 0, 0],
      #|  use_free: [false, true, false],
      #|  weights: [3000, 1, 2000],
      #|}
    ),
  )
}

///|
test "spill bundle is normalized before conflict probes" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 5), ProgramPoint(0, 20)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(r0),
    },
    {
      value: { id: 1, class: Int, },
      range: ProgramRange(ProgramPoint(1, 0), ProgramPoint(1, 0)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 10)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let context = test_allocation_context([[0]], segments, [0, 1])
  context.states[0] = BundleReg(r0)
  let owners = [0, -1, -1]
  let spill_sets : Array[SpillSet] = [
    { hint: -1, spill_bundle: None, remaining_splits: 2, },
  ]
  add_to_spill_bundle(0, 1, context, owners, spill_sets, segments)
  add_to_spill_bundle(0, 2, context, owners, spill_sets, segments)
  prepare_spill_bundle(1, context, segments, [0, 1])
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    Array::make(context.states.length(), 0),
    [0, 1],
  )
  occupied.insert(0, 0)
  let probe_conflicts : Array[Int32] = []
  let probe = BundleRegisterProbe(probe_conflicts)
  let statistics = BundleAllocationCounters()
  probe_bundle_register(
    1,
    0,
    context,
    context.segments[1],
    occupied,
    RegisterClobberIndex(1),
    Array::make(context.states.length(), 0),
    1,
    probe,
    statistics,
    conflict_policy=reject_conflicts(),
  )
  debug_inspect(
    (context.segments[1], probe.cutoff_exceeded, probe.conflicts),
    content="([2, 1], true, [0])",
  )
}

///|
test "long spillset can isolate three separate conflicts" {
  let ranges = LiveRangeSet([0])
  let range = bundle_test_range(0, Int, 0, 30, [])
  for instruction in [0, 10, 20, 30] {
    range.add_use(UsePosition(ProgramPoint(0, instruction), LiveUse, AnyReg))
  }
  ranges.add_range(range)
  let (segments, segments_by_value) = build_allocation_segments(ranges)
  let plan : ProductionBundlePlan = {
    range_to_bundle: [0],
    segment_to_bundle: [0],
    bundle_ranges: [[0]],
    bundle_segments: [[0]],
  }
  let (context, owners, spill_sets, segment_spill_sets) = build_allocation_context(
    plan,
    segments,
    AllocationSession(),
  )
  let queue = BundleQueue::for_session(
    AllocationSession(),
    context.states.length(),
  )
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    Array::make(context.states.length(), 0),
    [0],
  )
  let splitter : SegmentSplitter = {
    spill: [],
    occupied,
    segments_by_value,
    segment_spill_set: segment_spill_sets,
    ranges,
    loop_depths: [0],
    allocatable: [],
  }
  let split_limit = spill_sets[0].remaining_splits
  let split_points = [5, 15, 25]
  let statistics = BundleAllocationCounters()
  let mut current_bundle = 0
  for index, instruction in split_points {
    inspect(
      splitter.split_bundle_at_conflict(
        current_bundle,
        ProgramPoint(0, instruction),
        -1,
        context,
        queue,
        spill_sets,
        statistics,
      ),
      content="true",
    )
    if index + 1 < split_points.length() {
      let next_point = ProgramPoint(0, split_points[index + 1])
      let mut next_bundle = -1
      for candidate, state in context.states {
        if state is BundlePending {
          for segment_id in context.segments[candidate] {
            if segments[segment_id].range.contains(next_point, [0]) {
              next_bundle = candidate
            }
          }
        }
      }
      inspect(next_bundle >= 0, content="true")
      current_bundle = next_bundle
    }
  }
  let spill_bundle = spill_sets[0].spill_bundle.unwrap()
  let mut pending = 0
  let mut pending_minimal = true
  let mut deferred = 0
  for bundle, state in context.states {
    if state is BundlePending {
      pending = pending + 1
      pending_minimal = pending_minimal && context.minimals[bundle]
    }
    if state is BundleDeferredSpill {
      deferred = deferred + 1
    }
  }
  debug_inspect(
    (
      split_limit - spill_sets[0].remaining_splits,
      pending,
      pending_minimal,
      deferred,
      context.states[current_bundle] is BundleDeferredSpill,
    ),
    content="(3, 4, true, 1, false)",
  )
  debug_inspect(
    context.segments[spill_bundle].map(segment_id => segments[segment_id].range),
    content=(
      #|[
      #|  { start: { block: 0, inst: 1 }, end: { block: 0, inst: 9 } },
      #|  { start: { block: 0, inst: 11 }, end: { block: 0, inst: 19 } },
      #|  { start: { block: 0, inst: 21 }, end: { block: 0, inst: 29 } },
      #|]
    ),
  )
}

///|
test "production allocation assigns an SSA bundle atomically" {
  let ranges = LiveRangeSet([0, 1, 2])
  ranges.add_range(bundle_test_range(0, Int, 0, 2, []))
  ranges.add_range(bundle_test_range(1, Int, 4, 6, []))
  ranges.add_range(bundle_test_range(2, Int, 8, 10, []))
  let function : BundleTestFunction = {
    classes: [Int, Int, Int],
    spill_kinds: [0, 0, 0],
    spill_checks: 0,
    successors: [[1], [2], []],
    parameters: [[], [{ id: 1, class: Int, }], [{ id: 2, class: Int, }]],
    edge_arguments: [[[{ id: 0, class: Int, }]], [[{ id: 1, class: Int, }]], []],
  }
  let (segments, _, bundles, segment_owner, _, _) = allocate_segments_with_context(
    function,
    MachineEnv([{ id: 0, class: Int, }], []),
    ranges,
    AllocationSession(),
  )
  debug_inspect(
    snapshot_bundle_allocation(bundles, segments, segment_owner),
    content=(
      #|{
      #|  bundles: [
      #|    {
      #|      id: 0,
      #|      segments: [0, 1, 2],
      #|      priority: 9,
      #|      weight: 1,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotReg(p0:int),
      #|    },
      #|  ],
      #|  segment_owner: [0, 0, 0],
      #|  segment_locations: [
      #|    SnapshotSegmentReg(p0:int),
      #|    SnapshotSegmentReg(p0:int),
      #|    SnapshotSegmentReg(p0:int),
      #|  ],
      #|}
    ),
  )
}

///|
test "production allocation evicts then splits a cheaper long bundle" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let ranges = LiveRangeSet([0])
  ranges.blocks_by_order.push(0)
  ranges.add_range(bundle_test_range(0, Int, 0, 2, [(LiveUse, r0)]))
  ranges.add_range(bundle_test_range(1, Int, 4, 6, []))
  ranges.add_range(bundle_test_range(2, Int, 4, 6, []))
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2)),
      uses: { start: 0, end: 1, },
      weight: 2,
      fixed_hint: Preferred(r0),
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 1, class: Int, },
      range: ProgramRange(ProgramPoint(0, 4), ProgramPoint(0, 6)),
      uses: { start: 0, end: 0, },
      weight: 3,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 4), ProgramPoint(0, 6)),
      uses: { start: 0, end: 0, },
      weight: 20,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let plan : ProductionBundlePlan = {
    range_to_bundle: [0, 0, 1],
    segment_to_bundle: [0, 0, 1],
    bundle_ranges: [[0, 1], [2]],
    bundle_segments: [[0, 1], [2]],
  }
  plan.validate(3, 3)
  let function : BundleTestFunction = {
    classes: [Int, Int, Int],
    spill_kinds: [0, 0, 0],
    spill_checks: 0,
    successors: [[]],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let (bundles, segment_owner, _, _, statistics) = allocate_bundles(
    function,
    MachineEnv([r0], []),
    ranges,
    segments,
    [OneSegment(0), OneSegment(1), OneSegment(2)],
    [0],
    plan,
    AllocationSession(),
  )
  debug_inspect(
    snapshot_bundle_allocation(bundles, segments, segment_owner),
    content=(
      #|{
      #|  bundles: [
      #|    {
      #|      id: 0,
      #|      segments: [0, 1],
      #|      priority: 6,
      #|      weight: 3,
      #|      has_fixed_constraint: true,
      #|      state: SnapshotSplit,
      #|    },
      #|    {
      #|      id: 1,
      #|      segments: [2],
      #|      priority: 3,
      #|      weight: 20,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotReg(p0:int),
      #|    },
      #|    {
      #|      id: 2,
      #|      segments: [1],
      #|      priority: 3,
      #|      weight: 3,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotSpill,
      #|    },
      #|    {
      #|      id: 3,
      #|      segments: [0],
      #|      priority: 3,
      #|      weight: 1,
      #|      has_fixed_constraint: true,
      #|      state: SnapshotReg(p0:int),
      #|    },
      #|  ],
      #|  segment_owner: [3, 2, 1],
      #|  segment_locations: [
      #|    SnapshotSegmentReg(p0:int),
      #|    SnapshotSegmentSpill,
      #|    SnapshotSegmentReg(p0:int),
      #|  ],
      #|}
    ),
  )
  inspect(statistics.queue_pops > 0, content="true")
  // With one register the eviction and split decisions can reuse the first
  // occupancy lookup on every attempt, including the second chance.
  inspect(
    statistics.register_probes ==
    statistics.queue_pops + statistics.second_chance_attempts,
    content="true",
  )
  inspect(statistics.occupied_segments_scanned > 0, content="true")
  inspect(statistics.bundle_splits > 0, content="true")
}

///|
test "eviction keeps the first equal cost and accepts a cheaper later register" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let function : BundleTestFunction = {
    classes: [Int, Int, Int],
    spill_kinds: [0, 0, 0],
    spill_checks: 0,
    successors: [[]],
    parameters: [[]],
    edge_arguments: [[]],
  }
  for (cost, expected) in [(4, r0), (3, r1)] {
    let ranges = LiveRangeSet([0])
    ranges.blocks_by_order.push(0)
    ranges.add_range(bundle_test_range(0, Int, 0, 10, []))
    ranges.add_range(bundle_test_range(1, Int, 0, 10, []))
    ranges.add_range(bundle_test_range(2, Int, 4, 5, []))
    let (segments, by_value) = build_allocation_segments(ranges)
    for id, weight in [4, cost, 10] {
      segments[id] = { ..segments[id], weight, }
    }
    let plan = build_production_bundle_plan_from_range_edges(ranges, segments, [])
    allocate_bundles(
      function,
      MachineEnv([r0, r1], []),
      ranges,
      segments,
      by_value,
      [0],
      plan,
      AllocationSession(),
    )
    |> ignore
    guard segments[2].location is SegmentReg(actual) else {
      fail("expected the more expensive range to evict an occupant")
    }
    assert_eq(actual, expected)
  }
}

///|
test "production eviction accounts for and removes every conflicting bundle" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 4)),
      uses: { start: 0, end: 0, },
      weight: 4,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(r0),
    },
    {
      value: { id: 1, class: Int, },
      range: ProgramRange(ProgramPoint(0, 6), ProgramPoint(0, 10)),
      uses: { start: 0, end: 0, },
      weight: 5,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(r0),
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 1), ProgramPoint(0, 3)),
      uses: { start: 0, end: 0, },
      weight: 6,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 7), ProgramPoint(0, 9)),
      uses: { start: 0, end: 0, },
      weight: 6,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let context = test_allocation_context([[0], [1], [2, 3]], segments, [0])
  context.states[0] = BundleReg(r0)
  context.states[1] = BundleReg(r0)
  let owners = [0, 1, 2, 2]
  let owner_run_count = Array::make(context.states.length(), 0)
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    owner_run_count,
    [0],
  )
  occupied.insert(0, 0)
  occupied.insert(0, 1)
  let probe_conflicts : Array[Int32] = []
  let probe = BundleRegisterProbe(probe_conflicts)
  let statistics = BundleAllocationCounters()
  probe_bundle_register(
    2,
    0,
    context,
    context.segments[2],
    occupied,
    RegisterClobberIndex(1),
    Array::make(context.states.length(), 0),
    1,
    probe,
    statistics,
    conflict_policy=split_conflicts(context.weights[2] - 1),
  )
  let probe_snapshot : BundleProbeSnapshot = {
    conflicts: probe.conflicts,
    conflict_cost: probe.conflict_cost,
    first_conflict: probe_first_conflict_snapshot(probe),
    clobbered: probe.clobbered,
    can_evict: !probe.clobbered &&
    !probe.conflicts.is_empty() &&
    probe.conflict_cost < context.weights[2],
  }
  debug_inspect(
    probe_snapshot,
    content=(
      #|{
      #|  conflicts: [0, 1],
      #|  conflict_cost: 5,
      #|  first_conflict: Some({ block: 0, inst: 1 }),
      #|  clobbered: false,
      #|  can_evict: true,
      #|}
    ),
  )
  let queue = BundleQueue::for_session(
    AllocationSession(),
    context.states.length(),
  )
  evict_bundle_conflicts(
    probe.conflicts,
    context,
    MachineEnv([r0], []),
    segments,
    occupied,
    queue,
    statistics,
  )
  let requeued : Array[Int32] = []
  while queue.pop() is Queued(bundle, _) {
    requeued.push(bundle)
  }
  let remaining : Array[Int32] = []
  let mut segment = occupied.seek(0, ProgramPoint(0, -1))
  while segment >= 0 {
    remaining.push(segment)
    segment = occupied.nodes[segment].next
  }
  let eviction_snapshot : BundleEvictionSnapshot = {
    bundles: snapshot_bundles(context),
    segment_locations: segments.map(segment => {
      snapshot_segment_location(segment.location)
    }),
    occupied: [remaining],
    requeued,
  }
  debug_inspect(
    eviction_snapshot,
    content=(
      #|{
      #|  bundles: [
      #|    {
      #|      id: 0,
      #|      segments: [0],
      #|      priority: 5,
      #|      weight: 4,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|    {
      #|      id: 1,
      #|      segments: [1],
      #|      priority: 5,
      #|      weight: 5,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|    {
      #|      id: 2,
      #|      segments: [2, 3],
      #|      priority: 6,
      #|      weight: 6,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|  ],
      #|  segment_locations: [
      #|    SnapshotUnallocated,
      #|    SnapshotUnallocated,
      #|    SnapshotUnallocated,
      #|    SnapshotUnallocated,
      #|  ],
      #|  occupied: [[]],
      #|  requeued: [0, 1],
      #|}
    ),
  )
  let cutoff_occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    Array::make(context.states.length(), 0),
    [0],
  )
  cutoff_occupied.insert(0, 0)
  cutoff_occupied.insert(0, 1)
  let cutoff_conflicts : Array[Int32] = []
  let cutoff_probe = BundleRegisterProbe(cutoff_conflicts)
  probe_bundle_register(
    2,
    0,
    context,
    context.segments[2],
    cutoff_occupied,
    RegisterClobberIndex(1),
    Array::make(context.states.length(), 0),
    1,
    cutoff_probe,
    statistics,
    conflict_policy=limited_conflicts(4),
  )
  debug_inspect(
    (
      cutoff_probe.cutoff_exceeded,
      cutoff_probe.conflicts,
      cutoff_probe.conflict_cost,
      probe_first_conflict_snapshot(cutoff_probe),
    ),
    content="(true, [0, 1], 5, Some({ block: 0, inst: 1 }))",
  )
}

///|
test "a split probe stops at an equal weight owner but honors an earlier clobber" {
  let ranges = LiveRangeSet([0])
  ranges.add_range(bundle_test_range(0, Int, 4, 5, []))
  ranges.add_range(bundle_test_range(1, Int, 7, 8, []))
  ranges.add_range(bundle_test_range(2, Int, 0, 9, []))
  let (segments, _) = build_allocation_segments(ranges)
  let context = test_allocation_context([[0], [1], [2]], segments, [0])
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    [0, 1, 2],
    [0, 0, 0],
    [0],
  )
  occupied.insert(0, 0)
  occupied.insert(0, 1)
  let clobbers = RegisterClobberIndex(1)
  clobbers.by_register[0].push(
    RegisterEvent(ProgramPoint(0, 2), InstructionClobber, [0]),
  )
  let probe = BundleRegisterProbe([])
  let statistics = BundleAllocationCounters()
  probe_bundle_register(
    2,
    0,
    context,
    context.segments[2],
    occupied,
    clobbers,
    [0, 0, 0],
    1,
    probe,
    statistics,
    conflict_policy=split_conflicts(context.weights[2] - 1),
  )
  debug_inspect(
    (
      statistics.occupied_segments_scanned,
      probe.cutoff_exceeded,
      probe.clobbered,
      probe_first_conflict_snapshot(probe),
    ),
    content="(1, false, true, Some({ block: 0, inst: 2 }))",
  )
}

///|
test "production bundle queue keeps live extent separate from spill weight" {
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 0)),
      uses: { start: 0, end: 0, },
      weight: 100,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 1, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 4)),
      uses: { start: 0, end: 0, },
      weight: 10,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 2, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 2)),
      uses: { start: 0, end: 0, },
      weight: 50,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let context = test_allocation_context([[0], [1], [2]], segments, [0])
  let queue = BundleQueue::for_session(
    AllocationSession(),
    context.states.length(),
  )
  for bundle in 0..<context.states.length() {
    queue.push(bundle, context, -1)
  }
  let order : Array[Int32] = []
  while queue.pop() is Queued(bundle, _) {
    order.push(bundle)
  }
  let snapshot : BundleQueueSnapshot = {
    bundles: snapshot_bundles(context),
    order,
  }
  debug_inspect(
    snapshot,
    content=(
      #|{
      #|  bundles: [
      #|    {
      #|      id: 0,
      #|      segments: [0],
      #|      priority: 1,
      #|      weight: 100,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|    {
      #|      id: 1,
      #|      segments: [1],
      #|      priority: 5,
      #|      weight: 10,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|    {
      #|      id: 2,
      #|      segments: [2],
      #|      priority: 3,
      #|      weight: 50,
      #|      has_fixed_constraint: false,
      #|      state: SnapshotPending,
      #|    },
      #|  ],
      #|  order: [1, 2, 0],
      #|}
    ),
  )
}

///|
test "two-fragment bundle keeps density eviction cost" {
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 0)),
      uses: { start: 0, end: 0, },
      weight: 40,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(1, 0), ProgramPoint(1, 0)),
      uses: { start: 0, end: 0, },
      weight: 20,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let context = test_allocation_context([[0, 1]], segments, [0, 1])
  inspect(context.weights[0], content="30")
}

///|
priv struct ClobberIndexTestFunction {
  successors : Array[Array[Int32]]
  classes : Array[RegClass]
  blocks : Array[Array[Int32]]
  operands : Array[Array[Operand]]
  clobbers : Array[Array[PhysicalReg]]
}

///|
impl FunctionView for ClobberIndexTestFunction with fn value_count(self) -> Int32 {
  self.classes.length()
}

///|
impl FunctionView for ClobberIndexTestFunction with fn value_class(self, value) -> RegClass {
  self.classes[value]
}

///|
impl FunctionView for ClobberIndexTestFunction with fn value_spill_size(
  _self,
  _value,
) -> Int32 {
  8
}

///|
impl FunctionView for ClobberIndexTestFunction with fn value_spill_alignment(
  _self,
  _value,
) -> Int32 {
  8
}

///|
impl FunctionView for ClobberIndexTestFunction with fn values_share_spill_slot(
  _self,
  _lhs,
  _rhs,
) -> Bool {
  true
}

///|
impl FunctionView for ClobberIndexTestFunction with fn entry_value_count(_self) -> Int32 {
  0
}

///|
impl FunctionView for ClobberIndexTestFunction with fn entry_value_at(
  _self,
  _parameter,
) -> VirtualReg {
  abort("invalid entry value index")
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_count(self) -> Int32 {
  self.blocks.length()
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_id_at(_self, block) -> Int32 {
  block + 100
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_parameter_count(
  _self,
  _block,
) -> Int32 {
  0
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_parameter_at(
  _self,
  _block,
  _parameter,
) -> VirtualReg {
  abort("invalid block parameter index")
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_instruction_count(
  self,
  block,
) -> Int32 {
  self.blocks[block].length()
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_instruction_at(
  self,
  block,
  instruction,
) -> Int32 {
  self.blocks[block][instruction]
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_successor_count(
  self,
  block,
) -> Int32 {
  self.successors[block].length()
}

///|
impl FunctionView for ClobberIndexTestFunction with fn block_successor_at(
  self,
  block,
  successor,
) -> Int32 {
  self.successors[block][successor]
}

///|
impl FunctionView for ClobberIndexTestFunction with fn edge_argument_count(
  _self,
  _block,
  _successor,
) -> Int32 {
  0
}

///|
impl FunctionView for ClobberIndexTestFunction with fn edge_argument_at(
  _self,
  _block,
  _successor,
  _argument,
) -> VirtualReg {
  abort("invalid edge argument index")
}

///|
impl FunctionView for ClobberIndexTestFunction with fn instruction_operands(
  self,
  instruction,
) -> ArrayView[Operand] {
  self.operands[instruction][:]
}

///|
impl FunctionView for ClobberIndexTestFunction with fn instruction_clobbers(
  self,
  instruction,
) -> ArrayView[PhysicalReg] {
  self.clobbers[instruction][:]
}

///|
test "clobber index follows custom block order and fixed operands" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let r2 : PhysicalReg = { id: 2, class: Int, }
  let value : VirtualReg = { id: 0, class: Int, }
  let function : ClobberIndexTestFunction = {
    successors: [[], [], []],
    classes: [Int],
    blocks: [[0], [1], [2]],
    operands: [[], [Operand::use_reg(value).with_constraint(FixedReg(r1))], []],
    clobbers: [[r0], [], [r0]],
  }
  let environment = MachineEnv([r0, r1, r2], [])
  let session = AllocationSession()
  let ranges = LiveRangeSet([2, 0, 1])
  ranges.blocks_by_order.append([1, 2, 0])
  let index = build_register_clobber_index(
    function,
    environment,
    ranges,
    PhysicalRegisterIndex::for_session(session, environment.allocatable_regs),
    index=session.clobber_index,
  )
  debug_inspect(
    (
      index.by_register[0].map(event => event.point),
      index.by_register[1].map(event => event.point),
      index.by_register[2].map(event => event.point),
    ),
    content=(
      #|(
      #|  [{ block: 2, inst: 0 }, { block: 0, inst: 0 }],
      #|  [{ block: 1, inst: 0 }],
      #|  [],
      #|)
    ),
  )
}

///|
test "late inputs avoid clobbered aliases in homes and scratch registers" {
  let v : VirtualReg = { id: 0, class: Float, }
  for id in [0, 300] {
    let reg : PhysicalReg = { id, class: Float, }
    let scratch : PhysicalReg = { id: id + 1, class: Float, }
    let safe : PhysicalReg = { id: id + 2, class: Float, }
    let function : ClobberIndexTestFunction = {
      successors: [[]],
      classes: [Float],
      blocks: [[0, 1]],
      operands: [[Operand::def(v)], [Operand::use_reg(v).with_timing(Late)]],
      clobbers: [
        [],
        [{ ..reg, class: FpVector, }, { ..scratch, class: FpVector, }],
      ],
    }
    let plan = allocate_function(function, MachineEnv([reg], [scratch, safe]))
    assert_true(plan.value_location(0).unwrap().is_spill())
    assert_eq(plan.operand_location(1, 0), Some(Location::reg(safe)))
  }
}

///|
test "clobber intersection includes starts and excludes ends" {
  let index = RegisterClobberIndex(2)
  let points = index.by_register[0]
  for instruction in [1, 3, 5, 7, 9] {
    points.push(
      RegisterEvent(ProgramPoint(0, instruction), InstructionClobber, [0]),
    )
  }
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 1), ProgramPoint(0, 3)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      value: { id: 0, class: Int, },
      range: ProgramRange(ProgramPoint(0, 8), ProgramPoint(0, 9)),
      uses: { start: 0, end: 0, },
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    2,
    segments,
    [0, 0],
    [0],
    [0],
  )
  debug_inspect(
    optional_program_point_snapshot(
      index.first_intersection(0, [0, 1], occupied),
    ),
    content="Some({ block: 0, inst: 1 })",
  )
  inspect(index.first_intersection(0, [1], occupied).present, content="false")
  // A cursor near the end of register 0's list cannot skip a shorter
  // list, or a fixed operand at the same point as a dying input.
  let other = index.by_register[1]
  let end = ProgramPoint(0, 9)
  other.push(RegisterEvent(end, InstructionClobber, [0]))
  other.push(RegisterEvent(end, FixedOperand(1), [0]))
  for register in [1, 0, 1] {
    let hit = index.first_intersection(register, [1], occupied)
    assert_eq(hit.present, register == 1)
    if hit.present {
      assert_eq(hit.point, end)
    }
  }
  assert_eq(
    index.first_intersection(0, [0], occupied).point,
    ProgramPoint(0, 1),
  )
}

///|
test "packed program points preserve signed instruction and block order" {
  let block_order = [2, 0, 1]
  let first = ordered_program_point_key(ProgramPoint(1, -1), block_order)
  let second = ordered_program_point_key(ProgramPoint(1, 3), block_order)
  let third = ordered_program_point_key(ProgramPoint(2, -1), block_order)
  let fourth = ordered_program_point_key(ProgramPoint(0, -1), block_order)
  inspect(first < second, content="true")
  inspect(second < third, content="true")
  inspect(third < fourth, content="true")
}

///|
test "bundle queue preserves ordering hints and membership through repeated sifting" {
  let count = 97
  let segments : Array[AllocationSegment] = Array::makei(count, id => {
    value: { id, class: Int, },
    range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, id * 13 % 11)),
    uses: { start: 0, end: 0, },
    weight: 1 + id * 17 % 7,
    fixed_hint: NoPreference,
    preference_hint: NoPreference,
    location: Unassigned,
  })
  let context = test_allocation_context(
    Array::makei(count, id => [id]),
    segments,
    [0],
  )
  let session = AllocationSession()
  let queue = BundleQueue::for_session(session, count)
  for prioritize_weight in [false, true] {
    queue.reset(count, prioritize_weight)
    let expected = Array::makei(count, id => id)
    // The bounded fields fit in a unique scalar rank, independently of the
    // heap's representation and sifting algorithm.
    let rank = fn(bundle : Int32) {
      let weight_rank = if prioritize_weight {
        context.weights[bundle] * 32 * count
      } else {
        0
      }
      weight_rank + context.priorities[bundle] * count + count - 1 - bundle
    }
    expected.sort_by((left, right) => rank(right) - rank(left))
    for index in 0..<count {
      let bundle = index * 37 % count
      queue.push(bundle, context, 1000 + bundle)
      queue.push(bundle, context, -1)
    }
    for index in 0..<31 {
      guard queue.pop() is Queued(bundle, hint) else { fail("empty queue") }
      assert_eq(bundle, expected[index])
      assert_eq(hint, 1000 + bundle)
    }
    for index in 0..<31 {
      let bundle = expected[index]
      queue.push(bundle, context, 2000 + bundle)
      queue.push(bundle, context, -1)
    }
    for index, bundle in expected {
      guard queue.pop() is Queued(actual, hint) else { fail("empty queue") }
      assert_eq(actual, bundle)
      assert_eq(hint, (if index < 31 { 2000 } else { 1000 }) + bundle)
    }
    inspect(queue.pop() is Empty, content="true")
    queue.push(0, context, -1)
  }
  let reused = BundleQueue::for_session(session, count)
  inspect(reused.pop() is Empty, content="true")
  reused.push(0, context, 7)
  inspect(reused.pop() is Queued(0, 7), content="true")
}

///|
test "initial buckets and requeued bundles share priority and id ordering" {
  let session = AllocationSession()
  let context = AllocationContext::for_session([], session)
  for priority in [2, 7, 2, 1, 2, 6] {
    context.states.push(BundlePending)
    context.priorities.push(priority)
    context.weights.push(1)
  }
  let heap = BundleQueue::for_session(session, context.states.length())
  let initial = InitialBundleQueue(heap, context)
  inspect(initial.pop(heap) is Queued(1, -1), content="true")
  context.priorities[1] = 2
  heap.push(1, context, 42)
  heap.push(2, context, 99)
  let order = []
  while initial.pop(heap) is Queued(bundle, hint) {
    order.push((bundle, hint))
  }
  debug_inspect(
    order,
    content="[(5, -1), (0, -1), (1, 42), (2, -1), (4, -1), (3, -1)]",
  )
  assert_eq(initial.remaining, 0)
}

///|
test "a conflict at a use cuts a cross-block segment in allocator order" {
  let value : VirtualReg = { id: 0, class: Int, }
  let read = Operand::use_reg(value)
  let function : VerifierCfgView = {
    value_count: 1,
    blocks: [[0], [1], [2]],
    operands: [[read], [read], [read, read]],
    successors: [[2], [], [1]],
    entry_values: [value],
    parameters: [[], [], []],
    edge_arguments: [[[]], [], [[]]],
    successor_queries: Ref(0),
    block_visits: Ref(0),
  }
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges, preordered=true)
  let owners = [0]
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    1,
    segments,
    owners,
    [0],
    ranges.block_order,
  )
  let splitter : SegmentSplitter = {
    spill: [],
    occupied,
    segments_by_value: by_value,
    segment_spill_set: [0],
    ranges,
    loop_depths: [],
    allocatable: [],
  }
  let parts = splitter.split_segment_around_gap(0, ProgramPoint(2, 0)).unwrap()
  assert_true(parts.spill is None)
  let left = segments[parts.before.unwrap()].range
  let right = segments[parts.after.unwrap()].range
  assert_eq(left.end, ProgramPoint(2, -1))
  assert_eq(right.start, ProgramPoint(2, 0))
  assert_eq(right.end, ProgramPoint(1, 0))
  debug_inspect(
    segments.map(s => (s.uses.start, s.uses.end)),
    content="[(0, 2), (2, 5)]",
  )
}

///|
test "evicting a bundle clears its FpVector allocation slot" {
  let float_reg : PhysicalReg = { id: 0, class: Float, }
  let vector_reg : PhysicalReg = { id: 0, class: FpVector, }
  let segments : Array[AllocationSegment] = [
    {
      value: { id: 0, class: FpVector, },
      range: ProgramRange(ProgramPoint(0, 0), ProgramPoint(0, 4)),
      uses: { start: 0, end: 0, },
      weight: 4,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(vector_reg),
    },
  ]
  let context = test_allocation_context([[0]], segments, [0])
  context.states[0] = BundleReg(vector_reg)
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    2,
    segments,
    [0],
    [0],
    [0],
  )
  occupied.insert(1, 0)
  let queue = BundleQueue::for_session(AllocationSession(), 1)
  evict_bundle_conflicts(
    [0],
    context,
    MachineEnv([float_reg, vector_reg], []),
    segments,
    occupied,
    queue,
    BundleAllocationCounters(),
  )
  inspect(queue.pop() is Queued(0, 1), content="true")
  assert_eq(occupied.roots[1], -1)
}

///|
test "a live-through value survives clobbers of every register alias" {
  let value : VirtualReg = { id: 0, class: FpVector, }
  let scratch : PhysicalReg = { id: 1, class: FpVector, }
  for id in [256, 0] {
    let fp : PhysicalReg = { id, class: Float, }
    let vec : PhysicalReg = { id, class: FpVector, }
    for registers in [[fp, vec], [vec, fp]] {
      for clobber in [fp, vec] {
        let function : ClobberIndexTestFunction = {
          successors: [[]],
          classes: [FpVector],
          blocks: [[0, 1, 2]],
          operands: [[Operand::def(value)], [], [Operand::use_reg(value)]],
          clobbers: [[], [clobber], []],
        }
        let plan = allocate_function(function, MachineEnv(registers, [scratch]))
        assert_true(plan.value_location(0).unwrap().is_spill())
      }
    }
  }
}

///|
test "overlapping Float and FpVector values use distinct physical registers" {
  let v : VirtualReg = { id: 0, class: Float, }
  let w : VirtualReg = { id: 1, class: FpVector, }
  let function : ClobberIndexTestFunction = {
    successors: [[]],
    classes: [Float, FpVector],
    blocks: [[0, 1, 2]],
    operands: [
      [Operand::def(v)],
      [Operand::def(w)],
      [Operand::use_reg(v), Operand::use_reg(w)],
    ],
    clobbers: [[], [], []],
  }
  for id in [0, 256] {
    let f : PhysicalReg = { id, class: Float, }
    let x : PhysicalReg = { id, class: FpVector, }
    for registers in [[f, x], [x, f]] {
      let plan = allocate_function(
        function,
        MachineEnv(registers, [{ ..f, id: 1, }, { ..x, id: 2, }]),
      )
      let a = plan.operand_location(2, 0).unwrap().register_unchecked()
      let b = plan.operand_location(2, 1).unwrap().register_unchecked()
      assert_false(same_physical_register(a, b))
    }
  }
}

///|
test "consecutive borrows save a live register once until its next read" {
  let reg : PhysicalReg = { id: 0, class: Int, }
  let a : VirtualReg = { id: 0, class: Int, }
  let read = Operand::use_reg(a).with_constraint(FixedReg(reg))
  let def = id => Operand::def({ id, class: Int, })
  let function : ClobberIndexTestFunction = {
    classes: [Int, Int, Int, Int, Int, Int],
    blocks: [[0, 3, 1, 2, 4], [5, 6]],
    successors: [[1], []],
    clobbers: [[], [], [], [], [], [], []],
    operands: [
      [Operand::def(a).with_constraint(FixedReg(reg))],
      // The early input and late output borrow the same live register.
      [Operand::use_reg({ id: 3, class: Int, }), def(1)],
      [def(2)],
      [def(3)],
      [read, def(4)],
      [def(5)],
      [read],
    ],
  }
  let env = MachineEnv([reg], [])
  // Pin the live value and spill every result to force the same borrow
  // independently of the allocator's eviction heuristics.
  let plan = AllocationPlan(function.classes.length())
  plan.assign_value(a, reg_location(reg))
  for id in 1..<function.classes.length() {
    plan.assign_value(
      { id, class: Int, },
      spill_location(plan.create_spill_slot(8, 8)),
    )
  }
  let ranges = build_function_live_ranges(function)
  let (segments, by_value) = build_allocation_segments(ranges)
  for i, segment in segments {
    let location : SegmentLocation = if segment.value == a {
      SegmentReg(reg)
    } else {
      SegmentSpill
    }
    segments[i] = { ..segment, location, }
  }
  let work = { sink: plan, edits: [], }
  assign_segment_operands(
    work,
    function,
    env,
    segments,
    by_value,
    block_order=ranges.block_order,
  )
  resolve_instruction_edits(work, env)
  verify_function_allocation(function, env, plan)
  debug_inspect(
    plan.edits().filter(e => e.value == a).map(e => e.position),
    content="[Before(3), After(2), Before(4), After(4), Before(5), After(5)]",
  )
}

///|
test "borrowing an aliased slot saves its resident in the resident's register class" {
  let b : VirtualReg = { id: 1, class: FpVector, }
  let v0 : PhysicalReg = { id: 0, class: FpVector, }
  let f0 : PhysicalReg = { id: 0, class: Float, }
  let v1 : PhysicalReg = { id: 1, class: FpVector, }
  for a_reg in [f0, v0] {
    let a : VirtualReg = { id: 0, class: a_reg.class, }
    let read_a = Operand::use_reg(a).with_constraint(FixedReg(a_reg))
    let function : ClobberIndexTestFunction = {
      successors: [[]],
      classes: [a.class, b.class],
      blocks: [[0, 1, 2, 3, 4]],
      clobbers: [[], [], [], [v1], []],
      operands: [
        [Operand::def(a).with_constraint(FixedReg(a_reg))],
        [Operand::def(b).with_constraint(FixedReg(v1))],
        [read_a],
        [Operand::use_reg(b).with_timing(Late)],
        [read_a],
      ],
    }
    for regs in [[v0, f0, v1], [f0, v0, v1]] {
      let plan = allocate_function(function, MachineEnv(regs, []))
      assert_eq(plan.operand_location(3, 0), Some(Location::reg(v0)))
      for edit in plan.edits() {
        if edit.value == a {
          if edit.from.register() is Some(reg) {
            assert_eq(reg.class, a.class)
          }
          if edit.to.register() is Some(reg) {
            assert_eq(reg.class, a.class)
          }
        }
      }
    }
  }
}

///|
test "a register preference selects its typed view of a physical alias" {
  let v : VirtualReg = { id: 0, class: Float, }
  let reg : PhysicalReg = { id: 1, class: Float, }
  let function : ClobberIndexTestFunction = {
    classes: [Float],
    blocks: [[0]],
    successors: [[]],
    clobbers: [[]],
    operands: [[Operand::def(v).with_preference(reg)]],
  }
  let vector_view = { ..reg, class: FpVector, }
  let other = { ..reg, id: 0, }
  for regs in [[other, reg, vector_view], [other, vector_view, reg]] {
    let plan = allocate_function(function, MachineEnv(regs, []))
    assert_eq(plan.value_location(v.id), Some(reg_location(reg)))
  }
}

///|
test "an early read can borrow a register before its alias is clobbered" {
  let a : VirtualReg = { id: 0, class: FpVector, }
  let b : VirtualReg = { id: 1, class: FpVector, }
  let x0 : PhysicalReg = { id: 0, class: FpVector, }
  let f0 : PhysicalReg = { id: 0, class: Float, }
  let read = Operand::use_reg(b)
  let function : ClobberIndexTestFunction = {
    classes: [FpVector, FpVector],
    blocks: [[0, 1, 2, 3]],
    successors: [[]],
    operands: [
      [
        Operand::def(a).with_constraint(AnyLocation),
        Operand::def(b).with_constraint(AnyLocation),
      ],
      [read],
      [read],
      [
        Operand::use_reg(a),
        Operand::def(b).with_constraint(AnyLocation).with_timing(Early),
      ],
    ],
    clobbers: [[], [f0], [], [f0]],
  }
  let env = MachineEnv([x0], [])
  let plan = allocate_function(function, env)
  assert_eq(plan.operand_location(3, 0), Some(reg_location(x0)))
  function.operands[3][0] = Operand::use_reg(a).with_timing(Late)
  let late_plan = Ok(
    allocate_function(function, env, config=RegallocConfig(verify=false)),
  ) catch {
    e => Err(e)
  }
  assert_true(late_plan is Err(ScratchRegisterUnavailable(message=_)))
}

///|
test "bundle splitting prefers latest conflict at equal loop depth" {
  let split_v : VirtualReg = { id: 0, class: Int, }
  let occ0 : VirtualReg = { id: 1, class: Int, }
  let occ1 : VirtualReg = { id: 2, class: Int, }
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let function : ClobberIndexTestFunction = {
    classes: [Int, Int, Int],
    blocks: [[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]],
    successors: [[]],
    clobbers: [[], [], [], [], [], [], [], [], [], [], [], []],
    operands: [
      [Operand::def(split_v)],
      [Operand::def(occ0).with_constraint(FixedReg(r0))],
      [Operand::use_reg(split_v)],
      [Operand::def(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(split_v)],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
      [Operand::use_reg(occ0).with_constraint(FixedReg(r0))],
      [Operand::use_reg(occ1).with_constraint(FixedReg(r1))],
    ],
  }
  let env = MachineEnv([r0, r1], [])
  let plan = allocate_function(function, env)
  // Splitting on r1's later conflict (inst 3) keeps inst 0..2 of split_v together in r1.
  assert_eq(plan.operand_location(0, 0), Some(reg_location(r1)))
  assert_eq(plan.operand_location(2, 0), Some(reg_location(r1)))
  assert_false(
    plan.edits.any(edit => {
      edit.value == split_v &&
      edit.position == Before(2) &&
      edit.from.is_spill()
    }),
  )
}

///|
test "second-chance recovers a free short gap in the preceding segment register" {
  let r0 : PhysicalReg = { id: 0, class: Int, }
  let r1 : PhysicalReg = { id: 1, class: Int, }
  let v0 : VirtualReg = { id: 0, class: Int, }
  let v1 : VirtualReg = { id: 1, class: Int, }
  let function : ClobberIndexTestFunction = {
    classes: [Int, Int],
    blocks: [[0, 1, 2, 3, 4]],
    successors: [[]],
    clobbers: [[], [], [], [], []],
    operands: [
      [Operand::def(v0)],
      [Operand::def(v1)],
      [Operand::use_reg(v1)],
      [Operand::use_reg(v0)],
      [Operand::use_reg(v0)],
    ],
  }
  let env = MachineEnv([r0, r1], [])
  let ranges = LiveRangeSet([0])
  ranges.blocks_by_order.push(0)
  ranges.block_ends[0] = 8
  ranges.compute_block_offsets()
  let segments : Array[AllocationSegment] = [
    {
      uses: { start: 0, end: 0, },
      value: v0,
      range: ProgramRange(ProgramPoint(0, 1), ProgramPoint(0, 1)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(r0),
    },
    {
      uses: { start: 0, end: 0, },
      value: v0,
      range: ProgramRange(ProgramPoint(0, 2), ProgramPoint(0, 5)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      uses: { start: 0, end: 0, },
      value: v0,
      range: ProgramRange(ProgramPoint(0, 6), ProgramPoint(0, 8)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      uses: { start: 0, end: 0, },
      value: v1,
      range: ProgramRange(ProgramPoint(0, 6), ProgramPoint(0, 8)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(r0),
    },
  ]
  let context = test_allocation_context([[0], [1, 2], [3]], segments, [0, 0, 1])
  context.states[0] = BundleReg(r0)
  context.states[1] = BundleDeferredSpill
  context.states[2] = BundleReg(r0)
  let owners = [0, 1, 1, 2]
  let spill_sets : Array[SpillSet] = [
    { hint: 0, spill_bundle: Some(1), remaining_splits: 1, },
    { hint: 0, spill_bundle: None, remaining_splits: 2, },
  ]
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    2,
    segments,
    owners,
    Array::make(context.states.length(), 0),
    [0],
  )
  occupied.insert(0, 0)
  occupied.insert(0, 3)
  let register_indexes = PhysicalRegisterIndex::for_session(
    AllocationSession(),
    env.allocatable_regs,
  )
  let clobbers = build_register_clobber_index(
    function,
    env,
    ranges,
    register_indexes,
    index=RegisterClobberIndex(env.allocatable_regs.length()),
  )
  allocate_split_spill_segments(
    function,
    1,
    context,
    env,
    register_indexes,
    segments,
    [SeveralSegments([0, 1, 2]), OneSegment(3)],
    owners,
    occupied,
    clobbers,
    ranges,
    [0, 0],
    spill_sets,
    BundleAllocationCounters(),
  )
  assert_true(segments[1].location is SegmentReg(reg) && reg == r0)
  assert_true(segments[2].location is SegmentSpill)
}

///|
test "second-chance recovery preserves Float class alias and respects Early clobber handoff" {
  let vec0 : PhysicalReg = { id: 0, class: FpVector, }
  let flt0 : PhysicalReg = { id: 0, class: Float, }
  let flt1 : PhysicalReg = { id: 1, class: Float, }
  let fval : VirtualReg = { id: 0, class: Float, }
  let cval : VirtualReg = { id: 1, class: Float, }
  let function : ClobberIndexTestFunction = {
    classes: [Float, Float],
    blocks: [[0, 1, 2]],
    successors: [[]],
    clobbers: [[], [flt1], []],
    operands: [
      [Operand::def(fval), Operand::def(cval)],
      [Operand::use_reg(cval).with_timing(Early)],
      [Operand::use_reg(fval), Operand::use_reg(cval)],
    ],
  }
  // vec0 is first in allocatable_regs so owner(flt0) is slot 0 (FpVector),
  // whereas flt0 itself is typed slot 1 (Float).
  let env = MachineEnv([vec0, flt0, flt1], [])
  let ranges = LiveRangeSet([0])
  ranges.blocks_by_order.push(0)
  ranges.block_ends[0] = 5
  ranges.compute_block_offsets()
  let segments : Array[AllocationSegment] = [
    {
      uses: { start: 0, end: 0, },
      value: fval,
      range: ProgramRange(ProgramPoint(0, 1), ProgramPoint(0, 1)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(flt0),
    },
    {
      uses: { start: 0, end: 0, },
      value: fval,
      range: ProgramRange(ProgramPoint(0, 2), ProgramPoint(0, 4)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
    {
      uses: { start: 0, end: 0, },
      value: cval,
      range: ProgramRange(ProgramPoint(0, 1), ProgramPoint(0, 2)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: SegmentReg(flt1),
    },
    {
      uses: { start: 0, end: 0, },
      value: cval,
      range: ProgramRange(ProgramPoint(0, 3), ProgramPoint(0, 4)),
      weight: 1,
      fixed_hint: NoPreference,
      preference_hint: NoPreference,
      location: Unassigned,
    },
  ]
  let context = test_allocation_context([[0], [1], [2], [3]], segments, [
    0, 0, 1, 1,
  ])
  context.states[0] = BundleReg(flt0)
  context.states[1] = BundleDeferredSpill
  context.states[2] = BundleReg(flt1)
  context.states[3] = BundleDeferredSpill
  let owners = [0, 1, 2, 3]
  let spill_sets : Array[SpillSet] = [
    { hint: 1, spill_bundle: Some(1), remaining_splits: 1, },
    { hint: 2, spill_bundle: Some(3), remaining_splits: 1, },
  ]
  let occupied = RegisterAllocationIndex::for_session(
    AllocationSession(),
    3,
    segments,
    owners,
    Array::make(context.states.length(), 0),
    [0],
  )
  occupied.insert(1, 0)
  occupied.insert(2, 2)
  let register_indexes = PhysicalRegisterIndex::for_session(
    AllocationSession(),
    env.allocatable_regs,
  )
  let clobbers = build_register_clobber_index(
    function,
    env,
    ranges,
    register_indexes,
    index=RegisterClobberIndex(env.allocatable_regs.length()),
  )
  allocate_split_spill_segments(
    function,
    1,
    context,
    env,
    register_indexes,
    segments,
    [SeveralSegments([0, 1]), SeveralSegments([2, 3])],
    owners,
    occupied,
    clobbers,
    ranges,
    [1, 2],
    spill_sets,
    BundleAllocationCounters(),
  )
  assert_true(segments[1].location is SegmentReg(reg) && reg == flt0)
  // seg 3 starts at Late(inst 1) = 3 right after peer seg 2 ends at Early(inst 1) = 2
  // on clobbering flt1, so clobbered_at_handoff must leave seg 3 spilled.
  allocate_split_spill_segments(
    function,
    3,
    context,
    env,
    register_indexes,
    segments,
    [SeveralSegments([0, 1]), SeveralSegments([2, 3])],
    owners,
    occupied,
    clobbers,
    ranges,
    [1, 2],
    spill_sets,
    BundleAllocationCounters(),
  )
  assert_true(segments[3].location is SegmentSpill)
}
