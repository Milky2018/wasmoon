///|
#valtype
priv enum AllocationBundleState {
  BundlePending
  BundleReg(PhysicalReg)
  BundleDeferredSpill
  BundleSpill
  BundleSplit
}

///|
priv struct SpillSet {
  mut hint : Int32
  mut spill_bundle : Int32?
  split_limit : Int32
  mut splits : Int32
}

///|
priv struct AllocationContext {
  segments : Array[Array[Int32]]
  priorities : Array[Int32]
  weights : Array[Int32]
  fixed_constraints : Array[Bool]
  boundary_costs : Array[Int32]
  minimals : Array[Bool]
  spill_sets : Array[Int32]
  states : Array[AllocationBundleState]
}

///|
// Keep the priority snapshot and hint together in the reusable scalar heap.
#valtype
priv struct BundleQueueEntry {
  bundle : Int32
  priority : Int32
  weight : Int32
  hint : Int32
}

///|
priv struct BundleQueue {
  items : Array[BundleQueueEntry]
  in_queue : Array[Bool]
  mut prioritize_weight : Bool
}

///|
pub fn AllocationSession::AllocationSession() -> AllocationSession {
  {
    context_priorities: [],
    context_weights: [],
    context_fixed_constraints: [],
    context_boundary_costs: [],
    context_minimals: [],
    context_spill_sets: [],
    segment_owner: [],
    segment_spill_set: [],
    owner_run_count: [],
    occupied_block_order: [],
    occupied_roots: [],
    occupied_left: [],
    occupied_right: [],
    occupied_parent: [],
    occupied_previous: [],
    occupied_next: [],
    occupied_starts: [],
    occupied_ends: [],
    preferred_by_value: [],
    conflict_marks: [],
    probe_conflicts: [],
    eviction_conflicts: [],
    register_order: [],
    register_order_marks: [],
    reuse_register_order: [],
    reuse_peer_offsets: [],
    reuse_peer_counts: [],
    reuse_peer_targets: [],
    physical_register_indexes: [],
    clobber_index: RegisterClobberIndex(0),
    queue_items: [],
    queue_in_queue: [],
  }
}

///|
fn BundleQueue::for_session(
  session : AllocationSession,
  bundle_count : Int32,
) -> BundleQueue {
  reset_dense_array(session.queue_in_queue, bundle_count, false)
  session.queue_items.clear()
  {
    items: session.queue_items,
    in_queue: session.queue_in_queue,
    prioritize_weight: false,
  }
}

///|
fn BundleQueue::ensure_slot(self : BundleQueue, bundle : Int32) -> Unit {
  while bundle >= self.in_queue.length() {
    self.in_queue.push(false)
  }
}

///|
fn BundleQueue::reset(
  self : BundleQueue,
  bundle_count : Int32,
  prioritize_weight : Bool,
) -> Unit {
  self.items.clear()
  self.in_queue.clear()
  for _ in 0..<bundle_count {
    self.in_queue.push(false)
  }
  self.prioritize_weight = prioritize_weight
}

///|
fn BundleQueue::higher(
  self : BundleQueue,
  left : BundleQueueEntry,
  right : BundleQueueEntry,
) -> Bool {
  if self.prioritize_weight && left.weight != right.weight {
    left.weight > right.weight
  } else if left.priority != right.priority {
    left.priority > right.priority
  } else {
    left.bundle < right.bundle
  }
}

///|
fn BundleQueue::push(
  self : BundleQueue,
  bundle : Int32,
  context : AllocationContext,
  hint : Int32,
) -> Unit {
  self.ensure_slot(bundle)
  if self.in_queue[bundle] {
    return
  }
  self.in_queue[bundle] = true
  let entry : BundleQueueEntry = {
    bundle,
    priority: context.priorities[bundle],
    weight: context.weights[bundle],
    hint,
  }
  self.items.push(entry)
  let mut index = self.items.length() - 1
  while index > 0 {
    let parent = (index - 1) / 2
    let parent_entry = self.items[parent]
    if !self.higher(entry, parent_entry) {
      break
    }
    self.items[index] = parent_entry
    index = parent
  }
  self.items[index] = entry
}

///|
fn BundleQueue::pop(self : BundleQueue) -> (Int32, Int32)? {
  if self.items.is_empty() {
    return None
  }
  let first = self.items[0]
  self.in_queue[first.bundle] = false
  let last_index = self.items.length() - 1
  let last = self.items[last_index]
  self.items.truncate(last_index)
  if !self.items.is_empty() {
    let mut index = 0
    while true {
      let left = index * 2 + 1
      if left >= self.items.length() {
        break
      }
      let right = left + 1
      let mut higher = left
      if right < self.items.length() &&
        self.higher(self.items[right], self.items[left]) {
        higher = right
      }
      let child = self.items[higher]
      if !self.higher(child, last) {
        break
      }
      self.items[index] = child
      index = higher
    }
    self.items[index] = last
  }
  Some((first.bundle, first.hint))
}

///|
/// Initial priorities are fixed until the first pop. Bucket the short ranges by
/// priority and link equal priorities by bundle id, the heap's tie-breaker.
/// Long ranges and all later requeues use the ordinary heap.
priv struct InitialBundleQueue {
  heads : Array[Int32]
  next : Array[Int32]
  mut priority : Int32
  mut remaining : Int32
}

///|
fn InitialBundleQueue::InitialBundleQueue(
  heap : BundleQueue,
  context : AllocationContext,
) -> InitialBundleQueue {
  let count = context.states.length()
  let heads = Array::make(count, -1)
  let next = Array::make(count, -1)
  let mut priority = -1
  let mut remaining = 0
  for id = count - 1; id >= 0; id = id - 1 {
    let bundle_priority = context.priorities[id]
    if bundle_priority >= count {
      heap.push(id, context, -1)
    } else {
      next[id] = heads[bundle_priority]
      heads[bundle_priority] = id
      heap.in_queue[id] = true
      priority = priority.max(bundle_priority)
      remaining += 1
    }
  }
  { heads, next, priority, remaining, }
}

///|
fn InitialBundleQueue::pop(
  self : InitialBundleQueue,
  heap : BundleQueue,
) -> (Int32, Int32)? {
  if self.priority < 0 {
    return heap.pop()
  }
  let bundle = self.heads[self.priority]
  if !heap.items.is_empty() {
    let top = heap.items[0]
    if top.priority > self.priority ||
      (top.priority == self.priority && top.bundle < bundle) {
      return heap.pop()
    }
  }
  self.heads[self.priority] = self.next[bundle]
  while self.priority >= 0 && self.heads[self.priority] < 0 {
    self.priority -= 1
  }
  heap.in_queue[bundle] = false
  self.remaining -= 1
  Some((bundle, -1))
}

///|
priv struct BundleRegisterProbe {
  conflicts : Array[Int32]
  mut conflict_cost : Int32
  mut has_first_conflict : Bool
  mut first_conflict : ProgramPoint
  mut clobbered : Bool
  mut cutoff_exceeded : Bool
}

///|
fn BundleRegisterProbe::BundleRegisterProbe(
  conflicts : Array[Int32],
) -> BundleRegisterProbe {
  {
    conflicts,
    conflict_cost: 0,
    has_first_conflict: false,
    first_conflict: ProgramPoint(-1, -1),
    clobbered: false,
    cutoff_exceeded: false,
  }
}

///|
/// Probe conflict policy is numeric control state carried through the hottest
/// allocation loop. Keep it inline instead of allocating the payload-bearing
/// cost-limit case for every register probe.
#valtype
priv struct BundleProbeConflictPolicy {
  kind : Int32
  limit : Int32
}

///|
fn unlimited_conflicts() -> BundleProbeConflictPolicy {
  { kind: 0, limit: 0, }
}

///|
fn limited_conflicts(limit : Int32) -> BundleProbeConflictPolicy {
  { kind: 1, limit, }
}

///|
fn reject_conflicts() -> BundleProbeConflictPolicy {
  { kind: 2, limit: 0, }
}

///|
#valtype
priv struct BundleMetrics {
  priority : Int32
  weight : Int32
  has_fixed_constraint : Bool
}

///|
fn allocation_bundle_metrics(
  segment_ids : Array[Int32],
  segments : Array[AllocationSegment],
  boundary_cost~ : Int32 = 0,
  ranges~ : LiveRangeSet = LiveRangeSet([]),
) -> BundleMetrics {
  let mut priority = 0
  let mut weighted_cost = 0L
  let mut has_fixed_constraint = false
  for segment_id in segment_ids {
    let segment_priority = ranges.program_range_length(
      segments[segment_id].range,
    )
    priority = priority + segment_priority
    weighted_cost = weighted_cost +
      segments[segment_id].weight.to_int64() * segment_priority.to_int64()
    has_fixed_constraint = has_fixed_constraint ||
      segments[segment_id].has_fixed_constraint
  }
  let normalized_priority = priority.max(1)
  let net_cost = (weighted_cost - boundary_cost.to_int64()).max(1L)
  let weight = ((net_cost + normalized_priority.to_int64() - 1L) /
    normalized_priority.to_int64())
    .min(2_147_483_647L)
    .to_int()
  {
    priority: normalized_priority,
    weight: weight.max(1),
    has_fixed_constraint,
  }
}

///|
fn AllocationContext::for_session(
  initial_segments : Array[Array[Int32]],
  session : AllocationSession,
) -> AllocationContext {
  session.context_priorities.clear()
  session.context_weights.clear()
  session.context_fixed_constraints.clear()
  session.context_boundary_costs.clear()
  session.context_minimals.clear()
  session.context_spill_sets.clear()
  {
    segments: initial_segments,
    priorities: session.context_priorities,
    weights: session.context_weights,
    fixed_constraints: session.context_fixed_constraints,
    boundary_costs: session.context_boundary_costs,
    minimals: session.context_minimals,
    spill_sets: session.context_spill_sets,
    states: [],
  }
}

///|
fn AllocationContext::add_bundle(
  self : AllocationContext,
  segment_ids : Array[Int32],
  segments : Array[AllocationSegment],
  spill_set : Int32,
  minimal~ : Bool = false,
  boundary_cost~ : Int32 = 0,
  ranges~ : LiveRangeSet = LiveRangeSet([]),
) -> Int32 {
  let id = self.states.length()
  if id == self.segments.length() {
    self.segments.push(segment_ids)
  }
  let { priority, weight, has_fixed_constraint, } = allocation_bundle_metrics(
    segment_ids,
    segments,
    boundary_cost~,
    ranges~,
  )
  self.priorities.push(priority)
  self.weights.push(weight)
  self.fixed_constraints.push(has_fixed_constraint)
  self.boundary_costs.push(boundary_cost)
  self.minimals.push(minimal)
  self.spill_sets.push(spill_set)
  self.states.push(BundlePending)
  id
}

///|
fn build_allocation_context(
  plan : ProductionBundlePlan,
  segments : Array[AllocationSegment],
  session : AllocationSession,
  ranges~ : LiveRangeSet = LiveRangeSet([]),
) -> (AllocationContext, Array[Int32], Array[SpillSet], Array[Int32]) {
  let context = AllocationContext::for_session(plan.bundle_segments, session)
  let segment_owner = session.segment_owner
  reset_dense_array(segment_owner, segments.length(), -1)
  let spill_sets : Array[SpillSet] = []
  let segment_spill_set = session.segment_spill_set
  reset_dense_array(segment_spill_set, segments.length(), -1)
  for bundle, segment_ids in context.segments {
    let spill_set = spill_sets.length()
    context.add_bundle(segment_ids, segments, spill_set, ranges~) |> ignore
    // Allow more cuts on long lifetimes while bounding repeated conflict probes.
    let split_limit = (32 - context.priorities[bundle].clz()).max(2)
    spill_sets.push({ hint: -1, spill_bundle: None, splits: 0, split_limit, })
    for segment_id in segment_ids {
      segment_owner[segment_id] = bundle
      segment_spill_set[segment_id] = spill_set
    }
  }
  (context, segment_owner, spill_sets, segment_spill_set)
}

///|
fn bundle_class(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
) -> RegClass {
  segments[context.segments[bundle][0]].value.class
}

///|
fn earlier_conflict_point(
  has_current : Bool,
  current : ProgramPoint,
  candidate : ProgramPoint,
  block_order : Array[Int32],
) -> ProgramPoint {
  if has_current && candidate.compare_with_order(current, block_order) >= 0 {
    current
  } else {
    candidate
  }
}

///|
#valtype
priv enum BundleProbeStart {
  Unsearched
  Occupied(Int32)
  Reserved(ProgramPoint)
}

///|
fn probe_bundle_register(
  bundle : Int32,
  register : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
  segment_owner : Array[Int32],
  occupied : RegisterAllocationIndex,
  clobbers : RegisterClobberIndex,
  block_order : Array[Int32],
  conflict_marks : Array[Int32],
  probe_id : Int32,
  conflicts : Array[Int32],
  result : BundleRegisterProbe,
  statistics : BundleAllocationCounters,
  conflict_policy~ : BundleProbeConflictPolicy,
  start~ : BundleProbeStart = Unsearched,
) -> Unit {
  conflicts.clear()
  result.conflict_cost = 0
  result.has_first_conflict = false
  result.clobbered = false
  result.cutoff_exceeded = false
  if start is Unsearched {
    statistics.register_probes += 1
  }
  let bundle_segments = context.segments[bundle]
  guard !bundle_segments.is_empty() else { return }
  let mut assigned = match start {
    Unsearched =>
      occupied.seek_key(register, occupied.starts[bundle_segments[0]])
    Occupied(segment) => segment
    Reserved(point) => {
      result.clobbered = true
      result.has_first_conflict = true
      result.first_conflict = point
      return
    }
  }
  let mut bundle_index = 0
  let mut skipped_occupied = 0
  let mut skipped_bundle = 0
  while bundle_index < bundle_segments.length() && assigned >= 0 {
    statistics.occupied_segments_scanned = statistics.occupied_segments_scanned +
      1
    let conflict_segment = assigned
    // Keep reference-counted segment records out of the scan-only path. Most
    // visits only compare cached coordinates; ranges are needed only when a
    // previously unseen conflict contributes its first overlap point.
    let current_segment = bundle_segments[bundle_index]
    if occupied.segment_end_before_start(conflict_segment, current_segment) {
      skipped_bundle = 0
      assigned = occupied.next_order[conflict_segment]
      skipped_occupied = skipped_occupied + 1
      if skipped_occupied >= 16 {
        assigned = occupied.seek(
          register,
          segments[current_segment].range.start,
        )
        skipped_occupied = 0
      }
      continue
    }
    skipped_occupied = 0
    if occupied.segment_end_before_start(current_segment, conflict_segment) {
      bundle_index = bundle_index + 1
      skipped_bundle = skipped_bundle + 1
      if skipped_bundle >= 4 {
        bundle_index = occupied.first_not_ending_before(
          bundle_segments, bundle_index, conflict_segment,
        )
        skipped_bundle = 0
      }
      continue
    }
    skipped_bundle = 0
    let owner = segment_owner[conflict_segment]
    if owner != bundle && conflict_marks[owner] != probe_id {
      conflict_marks[owner] = probe_id
      conflicts.push(owner)
      statistics.conflicts = statistics.conflicts + 1
      result.conflict_cost = result.conflict_cost.max(context.weights[owner])
      // Both streams are ordered. Later overlaps can raise the cost but
      // cannot move the split point earlier.
      if !result.has_first_conflict {
        result.first_conflict = later_point(
          segments[current_segment].range.start,
          segments[conflict_segment].range.start,
          block_order,
        )
        result.has_first_conflict = true
      }
      let cutoff_exceeded = conflict_policy.kind == 2 ||
        (
          conflict_policy.kind == 1 &&
          result.conflict_cost > conflict_policy.limit
        )
      if cutoff_exceeded {
        result.cutoff_exceeded = true
        return
      }
    }
    if owner != bundle && occupied.owner_is_contiguous(owner) {
      let owner_segments = context.segments[owner]
      assigned = occupied.next_order[owner_segments[owner_segments.length() - 1]]
      continue
    }
    if occupied.segment_end_before_or_equal(conflict_segment, current_segment) {
      assigned = occupied.next_order[conflict_segment]
    } else {
      bundle_index = bundle_index + 1
    }
  }
  // A clobber can only rule out eviction or change the split point. A
  // candidate that exceeded the cost limit needs neither query.
  let clobber = clobbers.first_intersection(register, bundle_segments, occupied)
  if clobber.present {
    result.clobbered = true
    result.cutoff_exceeded = conflict_policy.kind == 2
    result.first_conflict = earlier_conflict_point(
      result.has_first_conflict,
      result.first_conflict,
      clobber.point,
      block_order,
    )
    result.has_first_conflict = true
  }
}

///|
fn push_bundle_register_candidates(
  order : Array[Int32],
  order_marks : Array[Bool],
  register_indexes : PhysicalRegisterIndex,
  registers : Array[PhysicalReg],
  candidate : PhysicalReg?,
) -> Unit {
  guard candidate is Some(reg) &&
    register_indexes.find(registers, reg) is Some(owner) else {
    return
  }
  let index = if registers[owner] == reg {
    owner
  } else {
    guard registers.search(reg) is Some(typed_slot) else { return }
    typed_slot
  }
  push_bundle_register_index(order, order_marks, index)
}

///|
fn push_bundle_register_index(
  order : Array[Int32],
  order_marks : Array[Bool],
  candidate : Int32,
) -> Unit {
  if candidate >= 0 && !order_marks[candidate] {
    order_marks[candidate] = true
    order.push(candidate)
  }
}

///|
const MAX_REUSE_PEERS_PER_VALUE : Int32 = 8

///|
fn[F : FunctionView] for_each_reusable_pair(
  function : F,
  visit : (Int32, Int32) -> Unit,
) -> Unit {
  for block in 0..<function.block_count() {
    for inst_idx in 0..<function.block_instruction_count(block) {
      let inst = function.block_instruction_at(block, inst_idx)
      let mask = function.instruction_reusable_inputs(inst)
      if mask == 0 {
        continue
      }
      let operands = function.instruction_operands(inst)
      let mut def_vreg : VirtualReg? = None
      for op in operands {
        if op.role is Def || op.role is UseDef {
          def_vreg = Some(op.vreg)
          break
        }
      }
      guard def_vreg is Some(def) else { continue }
      for use_idx, op in operands {
        if use_idx >= 31 {
          break
        }
        if (mask & (1 << use_idx)) != 0 &&
          (op.role is Use || op.role is UseDef) &&
          op.vreg != def &&
          op.vreg.class == def.class {
          visit(def.id, op.vreg.id)
        }
      }
    }
  }
}

///|
fn[F : FunctionView] build_reuse_peer_index(
  function : F,
  session : AllocationSession,
) -> Bool {
  let value_count = function.value_count()
  let counts = session.reuse_peer_counts
  reset_dense_array(counts, value_count, 0)
  let mut has_edges = false
  for_each_reusable_pair(function, (def_id, use_id) => {
    if counts[def_id] < MAX_REUSE_PEERS_PER_VALUE &&
      counts[use_id] < MAX_REUSE_PEERS_PER_VALUE {
      counts[def_id] += 1
      counts[use_id] += 1
      has_edges = true
    }
  })
  if !has_edges {
    return false
  }
  let offsets = session.reuse_peer_offsets
  reset_dense_array(offsets, value_count + 1, 0)
  let mut total = 0
  for id in 0..<value_count {
    offsets[id] = total
    total += counts[id]
    counts[id] = 0
  }
  offsets[value_count] = total
  let targets = session.reuse_peer_targets
  reset_dense_array(targets, total, -1)
  for_each_reusable_pair(function, (def_id, use_id) => {
    if offsets[def_id] + counts[def_id] < offsets[def_id + 1] &&
      offsets[use_id] + counts[use_id] < offsets[use_id + 1] {
      targets[offsets[def_id] + counts[def_id]] = use_id
      counts[def_id] += 1
      targets[offsets[use_id] + counts[use_id]] = def_id
      counts[use_id] += 1
    }
  })
  true
}

///|
fn collect_bundle_reuse_registers(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
  preferred_by_value : Array[Int32],
  order_marks : Array[Bool],
  has_reuse_peers : Bool,
  reuse_offsets : Array[Int32],
  reuse_counts : Array[Int32],
  reuse_targets : Array[Int32],
  reuse_order : Array[Int32],
) -> Unit {
  reuse_order.clear()
  if !has_reuse_peers {
    return
  }
  for segment_id in context.segments[bundle] {
    let v = segments[segment_id].value.id
    let start = reuse_offsets[v]
    let end = start + reuse_counts[v]
    for i in start..<end {
      let peer = reuse_targets[i]
      if peer >= 0 {
        let reg = preferred_by_value[peer]
        if reg >= 0 && !order_marks[reg] && !reuse_order.contains(reg) {
          reuse_order.push(reg)
        }
      }
    }
  }
}

///|
fn bundle_preferred_registers(
  bundle : Int32,
  context : AllocationContext,
  hint : Int32,
  segments : Array[AllocationSegment],
  environment : MachineEnv,
  preferred_by_value : Array[Int32],
  register_indexes : PhysicalRegisterIndex,
  order : Array[Int32],
  order_marks : Array[Bool],
) -> Unit {
  for register in order {
    order_marks[register] = false
  }
  order.clear()
  push_bundle_register_index(order, order_marks, hint)
  for segment_id in context.segments[bundle] {
    let segment = segments[segment_id]
    push_bundle_register_candidates(
      order,
      order_marks,
      register_indexes,
      environment.allocatable_regs,
      segment.fixed_hint,
    )
    push_bundle_register_candidates(
      order,
      order_marks,
      register_indexes,
      environment.allocatable_regs,
      segment.preference_hint,
    )
    push_bundle_register_index(
      order,
      order_marks,
      preferred_by_value[segment.value.id],
    )
  }
}

///|
// Preferences precede the remaining physical registers in machine order. Return
// -1 for a default already present in the preferred prefix. Defaults are never
// materialized: a successful early probe avoids visiting the unused suffix.
fn bundle_register_candidate(
  order : Array[Int32],
  marks : Array[Bool],
  index : Int32,
) -> Int32 {
  if index < order.length() {
    order[index]
  } else {
    let register = index - order.length()
    if marks[register] {
      -1
    } else {
      register
    }
  }
}

///|
fn evict_bundle_conflicts(
  conflicts : Array[Int32],
  context : AllocationContext,
  environment : MachineEnv,
  segments : Array[AllocationSegment],
  occupied : RegisterAllocationIndex,
  queue : BundleQueue,
  statistics : BundleAllocationCounters,
) -> Unit {
  for conflict in conflicts {
    let hint = match context.states[conflict] {
      BundleReg(reg) => {
        // Keep the typed slot for requeueing. Occupancy resolves its physical owner.
        let slot = environment.allocatable_regs.search(reg).unwrap()
        for segment_id in context.segments[conflict] {
          occupied.remove(slot, segment_id)
          segments[segment_id].location = Unassigned
        }
        context.states[conflict] = BundlePending
        slot
      }
      _ => -1
    }
    queue.push(conflict, context, hint)
    statistics.evictions = statistics.evictions + 1
  }
}

///|
fn record_bundle_allocation(
  bundle : Int32,
  context : AllocationContext,
  register : Int32,
  environment : MachineEnv,
  segments : Array[AllocationSegment],
  occupied : RegisterAllocationIndex,
  preferred_by_value : Array[Int32],
  spill_sets : Array[SpillSet],
) -> Unit {
  let reg = environment.allocatable_regs[register]
  for segment_id in context.segments[bundle] {
    let segment = segments[segment_id]
    segment.location = SegmentReg(reg)
    preferred_by_value[segment.value.id] = register
    occupied.insert(register, segment_id)
  }
  spill_sets[context.spill_sets[bundle]].hint = register
  context.states[bundle] = BundleReg(reg)
}

///|
fn force_spill_bundle(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
) -> Unit {
  for segment_id in context.segments[bundle] {
    segments[segment_id].location = SegmentSpill
  }
  context.states[bundle] = BundleSpill
}

///|
fn refresh_bundle_metrics(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
  ranges : LiveRangeSet,
) -> Unit {
  let { priority, weight, has_fixed_constraint: fixed, } = allocation_bundle_metrics(
    context.segments[bundle],
    segments,
    ranges~,
  )
  context.priorities[bundle] = priority
  context.weights[bundle] = weight
  context.fixed_constraints[bundle] = fixed
}

///|
fn add_to_spill_bundle(
  spill_set : Int32,
  segment : Int32,
  context : AllocationContext,
  segment_owner : Array[Int32],
  spill_sets : Array[SpillSet],
  segments : Array[AllocationSegment],
  ranges~ : LiveRangeSet = LiveRangeSet([]),
) -> Unit {
  match spill_sets[spill_set].spill_bundle {
    Some(bundle_id) => {
      context.segments[bundle_id].push(segment)
      segment_owner[segment] = bundle_id
    }
    None => {
      let spill_bundle = context.add_bundle(
        [segment],
        segments,
        spill_set,
        ranges~,
      )
      context.states[spill_bundle] = BundleDeferredSpill
      segment_owner[segment] = spill_bundle
      spill_sets[spill_set].spill_bundle = Some(spill_bundle)
    }
  }
}

///|
fn prepare_spill_bundle(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
  block_order : Array[Int32],
  ranges~ : LiveRangeSet = LiveRangeSet(block_order),
) -> Unit {
  context.segments[bundle].sort_by(fn(left, right) {
    let by_end = segments[left].range.end.compare_with_order(
      segments[right].range.end,
      block_order,
    )
    if by_end != 0 {
      by_end
    } else {
      left.compare(right)
    }
  })
  refresh_bundle_metrics(bundle, context, segments, ranges)
}

///|
fn enqueue_child_bundle(
  context : AllocationContext,
  segment_owner : Array[Int32],
  queue : BundleQueue,
  segments : Array[AllocationSegment],
  segment_ids : Array[Int32],
  ranges : LiveRangeSet,
  hint : Int32,
  spill_set : Int32,
  boundary_cost~ : Int32 = 0,
) -> Unit {
  let point_bundle = segment_ids.length() == 1 &&
    segments[segment_ids[0]].range.start == segments[segment_ids[0]].range.end
  segment_ids.sort_by((left, right) => {
    let by_end = segments[left].range.end.compare_with_order(
      segments[right].range.end,
      ranges.block_order,
    )
    if by_end != 0 {
      by_end
    } else {
      left - right
    }
  })
  let child = context.add_bundle(
    segment_ids,
    segments,
    spill_set,
    minimal=point_bundle,
    boundary_cost~,
    ranges~,
  )
  for segment_id in segment_ids {
    segment_owner[segment_id] = child
  }
  queue.push(child, context, hint)
}

///|
priv struct SegmentGapSplit {
  before : Int32?
  spill : Int32?
  after : Int32?
}

///|
fn append_split_segment(
  source : Int32,
  range : ProgramRange,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  segment_owner : Array[Int32],
  segment_spill_set : Array[Int32],
  occupied : RegisterAllocationIndex,
  live_range : LiveRange,
  loop_depths : Array[Int32],
  ranges : LiveRangeSet,
  allocatable : Array[PhysicalReg],
) -> Int32 {
  let segment = segments[source]
  let id = segments.length()
  let metadata = segment_metadata(
    live_range, range, loop_depths, ranges, allocatable,
  )
  segments.push({
    id,
    value: segment.value,
    range,
    weight: metadata.weight,
    has_fixed_constraint: metadata.has_fixed_constraint,
    fixed_hint: metadata.fixed_hint,
    preference_hint: metadata.preference_hint,
    location: Unassigned,
  })
  segments_by_value[segment.value.id].push(id)
  segment_owner.push(segment_owner[source])
  segment_spill_set.push(segment_spill_set[source])
  occupied.add_segment(id)
  id
}

///|
fn split_segment_around_gap(
  segment_id : Int32,
  point : ProgramPoint,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  segment_owner : Array[Int32],
  segment_spill_set : Array[Int32],
  occupied : RegisterAllocationIndex,
  ranges : LiveRangeSet,
  loop_depths : Array[Int32],
  allocatable : Array[PhysicalReg],
) -> SegmentGapSplit? {
  let segment = segments[segment_id]
  if !segment.range.contains(point, ranges.block_order) ||
    point.block < 0 ||
    point.block >= ranges.block_ends.length() {
    return None
  }
  guard ranges.get_by_vreg(segment.value) is Some(live_range) else {
    return None
  }
  let mut gap_start = if segment.range.start.block == point.block {
    segment.range.start.inst
  } else {
    -1
  }
  let mut gap_end = if segment.range.end.block == point.block {
    segment.range.end.inst
  } else {
    ranges.block_ends[point.block]
  }
  let next_use = live_range.first_use_at_or_after(point, ranges.block_order)
  let uses = live_range.uses
  let at_use = next_use < uses.length() && uses[next_use].point == point
  if next_use > 0 {
    let prev = uses[next_use - 1].point
    if prev.block == point.block {
      gap_start = gap_start.max(prev.inst + 1)
    }
  }
  if next_use < uses.length() {
    let next = uses[next_use].point
    if next.block == point.block {
      gap_end = gap_end.min(next.inst - 1)
    }
  }
  // Keep a conflicting use in an allocatable child. Either child can then
  // select a different register without spilling the entire live range.
  if at_use {
    if point == segment.range.start {
      return None
    }
    gap_start = point.inst
  }
  let mut first = true
  fn partition(start : ProgramPoint, end : ProgramPoint) -> Int32 {
    let range = ProgramRange(start, end)
    if first {
      first = false
      segments[segment_id] = segment.with_range(
        range, live_range, loop_depths, ranges, allocatable,
      )
      occupied.refresh_segment(segment_id)
      segment_id
    } else {
      append_split_segment(
        segment_id, range, segments, segments_by_value, segment_owner, segment_spill_set,
        occupied, live_range, loop_depths, ranges, allocatable,
      )
    }
  }
  let start = ProgramPoint(point.block, gap_start)
  let end = ProgramPoint(point.block, gap_end)
  let before = if start == segment.range.start {
    None
  } else {
    let previous = if gap_start == -1 {
      let block = ranges.blocks_by_order[ranges.block_order[point.block] - 1]
      ProgramPoint(block, ranges.block_ends[block])
    } else {
      ProgramPoint(point.block, gap_start - 1)
    }
    Some(partition(segment.range.start, previous))
  }
  let spill = if at_use { None } else { Some(partition(start, end)) }
  let after = if at_use {
    Some(partition(point, segment.range.end))
  } else if end == segment.range.end {
    None
  } else {
    let next = if gap_end == ranges.block_ends[point.block] {
      ProgramPoint(
        ranges.blocks_by_order[ranges.block_order[point.block] + 1],
        -1,
      )
    } else {
      ProgramPoint(point.block, gap_end + 1)
    }
    Some(partition(next, segment.range.end))
  }
  Some({ before, spill, after, })
}

///|
fn segment_carries_no_use(
  segment : AllocationSegment,
  ranges : LiveRangeSet,
) -> Bool {
  guard ranges.get_by_vreg(segment.value) is Some(live_range) else {
    return false
  }
  let first = live_range.first_use_at_or_after(
    segment.range.start,
    ranges.block_order,
  )
  first == live_range.uses.length() ||
  live_range.uses[first].point.compare_with_order(
    segment.range.end,
    ranges.block_order,
  ) >
  0
}

///|
/// A successful split moves a segment to spill, partitions a multi-segment
/// bundle, or removes a non-empty gap from a singleton range.
fn split_bundle_at_conflict(
  bundle : Int32,
  split_point : ProgramPoint,
  hint : Int32,
  context : AllocationContext,
  segment_owner : Array[Int32],
  queue : BundleQueue,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  segment_spill_set : Array[Int32],
  spill_sets : Array[SpillSet],
  occupied : RegisterAllocationIndex,
  ranges : LiveRangeSet,
  loop_depths : Array[Int32],
  allocatable : Array[PhysicalReg],
  statistics : BundleAllocationCounters,
) -> Bool {
  if context.minimals[bundle] {
    return false
  }
  let spill_set = context.spill_sets[bundle]
  if spill_sets[spill_set].splits >= spill_sets[spill_set].split_limit {
    context.states[bundle] = BundleDeferredSpill
    return true
  }
  let bundle_segments = context.segments[bundle]
  let bundle_start = segments[bundle_segments[0]].range.start
  let mut point = split_point
  if point.compare_with_order(bundle_start, ranges.block_order) <= 0 {
    point = ProgramPoint(bundle_start.block, bundle_start.inst + 1)
  }
  let boundary_cost = use_weight(point, LiveDef, AnyReg, loop_depths)
  let before : Array[Int32] = []
  let after : Array[Int32] = []
  let spill : Array[Int32] = []
  for segment_id in bundle_segments {
    let segment = segments[segment_id]
    if segment.range.end.compare_with_order(point, ranges.block_order) < 0 {
      before.push(segment_id)
    } else if segment.range.start.compare_with_order(point, ranges.block_order) >=
      0 {
      after.push(segment_id)
    } else if split_segment_around_gap(
        segment_id, point, segments, segments_by_value, segment_owner, segment_spill_set,
        occupied, ranges, loop_depths, allocatable,
      )
      is Some(parts) {
      if parts.before is Some(left) {
        before.push(left)
      }
      if parts.spill is Some(gap) {
        spill.push(gap)
      }
      if parts.after is Some(right) {
        after.push(right)
      }
    } else {
      after.push(segment_id)
    }
  }
  for side in [before, after] {
    let mut index = 0
    while index < side.length() {
      let segment_id = side[index]
      if segment_carries_no_use(segments[segment_id], ranges) {
        spill.push(segment_id)
        side.remove(index) |> ignore
      } else {
        index = index + 1
      }
    }
  }
  if (before.is_empty() || after.is_empty()) && spill.is_empty() {
    if bundle_segments.length() <= 1 {
      return false
    }
    spill_sets[spill_set].splits = spill_sets[spill_set].splits + 1
    context.states[bundle] = BundleSplit
    statistics.bundle_splits = statistics.bundle_splits + 1
    // The spill partition is empty, so every segment above carried a use.
    for segment_id in bundle_segments {
      enqueue_child_bundle(
        context,
        segment_owner,
        queue,
        segments,
        [segment_id],
        ranges,
        hint,
        spill_set,
        boundary_cost~,
      )
    }
    return true
  }
  spill_sets[spill_set].splits = spill_sets[spill_set].splits + 1
  context.states[bundle] = BundleSplit
  statistics.bundle_splits = statistics.bundle_splits + 1
  for segment_id in spill {
    add_to_spill_bundle(
      spill_set,
      segment_id,
      context,
      segment_owner,
      spill_sets,
      segments,
      ranges~,
    )
  }
  if !before.is_empty() {
    enqueue_child_bundle(
      context,
      segment_owner,
      queue,
      segments,
      before,
      ranges,
      hint,
      spill_set,
      boundary_cost~,
    )
  }
  if !after.is_empty() {
    enqueue_child_bundle(
      context,
      segment_owner,
      queue,
      segments,
      after,
      ranges,
      hint,
      spill_set,
      boundary_cost~,
    )
  }
  true
}

///|
#valtype
priv struct SplitCandidate {
  register : Int32
  cost : Int32
  point : ProgramPoint
}

///|
fn SplitCandidate::preferred_to(
  self : SplitCandidate,
  best : SplitCandidate?,
  block_order : Array[Int32],
) -> Bool {
  match best {
    None => true
    Some(best) =>
      self.cost < best.cost ||
      (
        self.cost == best.cost &&
        self.point.compare_with_order(best.point, block_order) > 0
      )
  }
}

///|
/// Recover individual gaps from a failed multi-segment spill bundle when the
/// preceding segment's register stays free and unclobbered across the gap.
fn[F : FunctionView] allocate_split_spill_segments(
  function : F,
  bundle : Int32,
  context : AllocationContext,
  environment : MachineEnv,
  register_indexes : PhysicalRegisterIndex,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  segment_owner : Array[Int32],
  occupied : RegisterAllocationIndex,
  clobbers : RegisterClobberIndex,
  ranges : LiveRangeSet,
  preferred_by_value : Array[Int32],
  spill_sets : Array[SpillSet],
  statistics : BundleAllocationCounters,
) -> Unit {
  let gap_segments = context.segments[bundle].copy()
  context.states[bundle] = BundleSplit
  statistics.bundle_splits = statistics.bundle_splits + 1
  let spill_set = context.spill_sets[bundle]
  for seg_id in gap_segments {
    let child = context.add_bundle([seg_id], segments, spill_set, ranges~)
    segment_owner[seg_id] = child
    let segment = segments[seg_id]
    let mut kept_register = -1
    for peer_id in segments_by_value[segment.value.id] {
      let peer = segments[peer_id]
      if peer.range.end.block == segment.range.start.block &&
        peer.range.end.inst + 1 == segment.range.start.inst &&
        peer.location is SegmentReg(reg) &&
        register_indexes.find(environment.allocatable_regs, reg) is Some(owner) {
        let typed_slot = if environment.allocatable_regs[owner] == reg {
          Some(owner)
        } else {
          environment.allocatable_regs.search(reg)
        }
        if typed_slot is Some(slot) {
          let clobbered_at_handoff = peer.range.end.inst >= 0 &&
            peer.range.end.inst % 2 == 0 &&
            contains_physical_register(
              function.instruction_clobbers(
                function.block_instruction_at(
                  peer.range.end.block,
                  peer.range.end.inst / 2,
                ),
              ),
              reg,
            )
          let assigned = occupied.seek_key(slot, occupied.starts[seg_id])
          let busy = assigned >= 0 &&
            occupied.starts[assigned] <= occupied.ends[seg_id]
          if !clobbered_at_handoff &&
            !busy &&
            !clobbers.first_intersection(slot, [seg_id], occupied).present {
            kept_register = slot
            break
          }
        }
      }
    }
    if kept_register >= 0 {
      record_bundle_allocation(
        child, context, kept_register, environment, segments, occupied, preferred_by_value,
        spill_sets,
      )
    } else {
      force_spill_bundle(child, context, segments)
    }
  }
}

///|
/// Check that allocation left every bundle resolved and every segment owned.
///
/// Like `ProductionBundlePlan::validate`, a violation here is a defect in this
/// allocator rather than bad input, and it reports through
/// `VerifyError::InvalidPlan` so the caller can see which invariant broke.
fn validate_bundle_allocations(
  context : AllocationContext,
  segments : Array[AllocationSegment],
  segment_owner : Array[Int32],
  ranges : LiveRangeSet,
) -> Unit raise VerifyError {
  for bundle, state in context.states {
    if state is BundlePending || state is BundleDeferredSpill {
      raise InvalidPlan(message="pending allocation bundle after allocation")
    }
    if state is BundleSplit {
      continue
    }
    let bundle_segments = context.segments[bundle]
    for index in 1..<bundle_segments.length() {
      let previous = bundle_segments[index - 1]
      let current = bundle_segments[index]
      let by_end = segments[previous].range.end.compare_with_order(
        segments[current].range.end,
        ranges.block_order,
      )
      if by_end > 0 || (by_end == 0 && previous > current) {
        raise InvalidPlan(
          message="allocation bundle segments are not ordered by live-range end",
        )
      }
    }
    let { priority, weight, has_fixed_constraint, } = allocation_bundle_metrics(
      bundle_segments,
      segments,
      boundary_cost=context.boundary_costs[bundle],
      ranges~,
    )
    if context.priorities[bundle] != priority {
      raise InvalidPlan(
        message="allocation bundle lost queue priority: recorded \{context.priorities[bundle]}, recomputed \{priority}",
      )
    }
    if context.weights[bundle] != weight {
      raise InvalidPlan(
        message="allocation bundle lost use weight: recorded \{context.weights[bundle]}, recomputed \{weight}",
      )
    }
    if has_fixed_constraint != context.fixed_constraints[bundle] {
      raise InvalidPlan(
        message="allocation bundle lost fixed constraints: recorded \{context.fixed_constraints[bundle]}, recomputed \{has_fixed_constraint}",
      )
    }
  }
  let seen_segments = Array::make(segments.length(), false)
  for bundle, state in context.states {
    if state is BundleSplit {
      continue
    }
    for segment_id in context.segments[bundle] {
      if segment_id < 0 ||
        segment_id >= segments.length() ||
        seen_segments[segment_id] ||
        segment_owner[segment_id] != bundle {
        raise InvalidPlan(
          message="invalid allocation bundle ownership for segment \{segment_id}: owner \{bundle}",
        )
      }
      seen_segments[segment_id] = true
    }
  }
  for segment in segments {
    let owner = segment_owner[segment.id]
    if owner < 0 ||
      owner >= context.states.length() ||
      !seen_segments[segment.id] {
      raise InvalidPlan(
        message="invalid allocation bundle ownership for segment \{segment.id}: owner \{owner}",
      )
    }
    match (context.states[owner], segment.location) {
      (BundleReg(expected), SegmentReg(actual)) if expected == actual => ()
      (BundleSpill, SegmentSpill) => ()
      _ =>
        raise InvalidPlan(
          message="incomplete atomic bundle allocation for segment \{segment.id} in bundle \{owner}",
        )
    }
  }
}

///|
fn[F : FunctionView] allocate_bundles(
  function : F,
  environment : MachineEnv,
  ranges : LiveRangeSet,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  loop_depths : Array[Int32],
  bundle_plan : ProductionBundlePlan,
  session : AllocationSession,
  verify~ : Bool = true,
) -> (
  AllocationContext,
  Array[Int32],
  Array[SpillSet],
  Array[Int32],
  BundleAllocationCounters,
) raise VerifyError {
  let statistics = BundleAllocationCounters()
  let (context, segment_owner, spill_sets, segment_spill_set) = build_allocation_context(
    bundle_plan,
    segments,
    session,
    ranges~,
  )
  let owner_run_count = session.owner_run_count
  reset_dense_array(owner_run_count, context.states.length(), 0)
  let register_indexes = PhysicalRegisterIndex::for_session(
    session,
    environment.allocatable_regs,
  )
  let occupied = RegisterAllocationIndex::for_session(
    session,
    environment.allocatable_regs.length(),
    segments,
    segment_owner,
    owner_run_count,
    ranges.block_order,
    aliases=register_indexes.aliases,
  )
  let clobbers = build_register_clobber_index(
    function,
    environment,
    ranges.block_order,
    register_indexes,
    index=session.clobber_index,
  )
  let preferred_by_value = session.preferred_by_value
  reset_dense_array(preferred_by_value, function.value_count(), -1)
  let conflict_marks = session.conflict_marks
  reset_dense_array(conflict_marks, context.states.length(), 0)
  let probe_conflicts = session.probe_conflicts
  probe_conflicts.clear()
  let probe = BundleRegisterProbe(probe_conflicts)
  let eviction_conflicts = session.eviction_conflicts
  eviction_conflicts.clear()
  let register_order = session.register_order
  register_order.clear()
  let register_order_marks = session.register_order_marks
  reset_dense_array(
    register_order_marks,
    environment.allocatable_regs.length(),
    false,
  )
  let has_reuse_peers = build_reuse_peer_index(function, session)
  let reuse_order = session.reuse_register_order
  reuse_order.clear()
  let mut probe_id = 0
  let queue = BundleQueue::for_session(session, context.states.length())
  let initial = InitialBundleQueue(queue, context)
  let probe_starts = FixedArray::make(
    environment.allocatable_regs.length(),
    BundleProbeStart::Unsearched,
  )
  statistics.max_queue_length = context.states.length()
  while initial.pop(queue) is Some((bundle, queue_hint)) {
    statistics.queue_pops = statistics.queue_pops + 1
    if !(context.states[bundle] is BundlePending) {
      continue
    }
    bundle_preferred_registers(
      bundle,
      context,
      if spill_sets[context.spill_sets[bundle]].hint >= 0 {
        spill_sets[context.spill_sets[bundle]].hint
      } else {
        queue_hint
      },
      segments,
      environment,
      preferred_by_value,
      register_indexes,
      register_order,
      register_order_marks,
    )
    collect_bundle_reuse_registers(
      bundle,
      context,
      segments,
      preferred_by_value,
      register_order_marks,
      has_reuse_peers,
      session.reuse_peer_offsets,
      session.reuse_peer_counts,
      session.reuse_peer_targets,
      reuse_order,
    )
    let mut free_register : Int32? = None
    let mut eviction : Int32? = None
    eviction_conflicts.clear()
    let mut split : SplitCandidate? = None
    let class = bundle_class(bundle, context, segments)
    let register_count = register_order.length() +
      environment.allocatable_regs.length()
    // A single range can usually take a free register. In that case there
    // is no need to compute split points or eviction costs for earlier choices.
    let single = context.segments[bundle].length() == 1
    if single {
      let only = context.segments[bundle][0]
      fn check_single_free(register : Int32) -> Bool {
        if register < 0 || environment.allocatable_regs[register].class != class {
          return false
        }
        statistics.register_probes += 1
        let assigned = occupied.seek_key(register, occupied.starts[only])
        // Scoring revisits these slots before any allocation changes.
        if assigned >= 0 {
          statistics.occupied_segments_scanned += 1
          if occupied.starts[assigned] <= occupied.ends[only] {
            probe_starts[register] = Occupied(assigned)
            return false
          }
        }
        let clobber = clobbers.first_intersection(
          register,
          context.segments[bundle],
          occupied,
        )
        if !clobber.present {
          return true
        }
        // No allocated segment overlaps. Only this reservation can split us.
        probe_starts[register] = Reserved(clobber.point)
        false
      }
      for register in register_order {
        if check_single_free(register) {
          free_register = Some(register)
          break
        }
      }
      if free_register is None {
        for register in reuse_order {
          if check_single_free(register) {
            free_register = Some(register)
            break
          }
        }
      }
      if free_register is None {
        for candidate in register_order.length()..<register_count {
          let register = bundle_register_candidate(
            register_order, register_order_marks, candidate,
          )
          if register < 0 || reuse_order.contains(register) {
            continue
          }
          if check_single_free(register) {
            free_register = Some(register)
            break
          }
        }
      }
    } else if !reuse_order.is_empty() {
      let probe_first_free_in = fn(order : Array[Int32]) -> Int32? {
        for register in order {
          if environment.allocatable_regs[register].class != class {
            continue
          }
          while conflict_marks.length() < context.states.length() {
            conflict_marks.push(0)
          }
          probe_id = probe_id + 1
          probe_bundle_register(
            bundle,
            register,
            context,
            segments,
            segment_owner,
            occupied,
            clobbers,
            ranges.block_order,
            conflict_marks,
            probe_id,
            probe_conflicts,
            probe,
            statistics,
            conflict_policy=reject_conflicts(),
          )
          if !probe.clobbered && probe.conflicts.is_empty() {
            return Some(register)
          }
        }
        None
      }
      free_register = probe_first_free_in(register_order)
      if free_register is None {
        free_register = probe_first_free_in(reuse_order)
      }
    }
    let minimal = context.minimals[bundle]
    let spill_set = spill_sets[context.spill_sets[bundle]]
    let can_split = !minimal && spill_set.splits < spill_set.split_limit
    let eviction_limit = if !minimal || context.fixed_constraints[bundle] {
      context.weights[bundle] - 1
    } else {
      -1
    }
    let mut conflict_policy = if can_split {
      unlimited_conflicts()
    } else {
      limited_conflicts(eviction_limit)
    }
    for candidate in 0..<register_count {
      if free_register is Some(_) || (single && eviction_limit < 0) {
        break
      }
      let register = bundle_register_candidate(
        register_order, register_order_marks, candidate,
      )
      if register < 0 {
        continue
      }
      let reg = environment.allocatable_regs[register]
      if reg.class != class {
        continue
      }
      while conflict_marks.length() < context.states.length() {
        conflict_marks.push(0)
      }
      probe_id = probe_id + 1
      probe_bundle_register(
        bundle,
        register,
        context,
        segments,
        segment_owner,
        occupied,
        clobbers,
        ranges.block_order,
        conflict_marks,
        probe_id,
        probe_conflicts,
        probe,
        statistics,
        conflict_policy~,
        start=if single { probe_starts[register] } else { Unsearched },
      )
      if probe.cutoff_exceeded {
        continue
      }
      if !probe.clobbered && probe.conflicts.is_empty() {
        free_register = Some(register)
        break
      }
      if !probe.clobbered && probe.conflict_cost <= eviction_limit {
        // A legal eviction always wins over splitting. Only a strictly
        // cheaper eviction or a free register can improve this choice.
        eviction = Some(register)
        conflict_policy = limited_conflicts(probe.conflict_cost - 1)
        eviction_conflicts.clear()
        eviction_conflicts.append(probe.conflicts)
      } else if eviction is None && can_split && probe.has_first_conflict {
        let conflict_point = probe.first_conflict
        let move_cost = use_weight(conflict_point, LiveDef, AnyReg, loop_depths)
        let candidate : SplitCandidate = {
          register,
          cost: move_cost,
          point: conflict_point,
        }
        if candidate.preferred_to(split, ranges.block_order) {
          split = Some(candidate)
        }
      }
    }
    if free_register is Some(register) {
      record_bundle_allocation(
        bundle, context, register, environment, segments, occupied, preferred_by_value,
        spill_sets,
      )
      continue
    }
    if eviction is Some(register) {
      evict_bundle_conflicts(
        eviction_conflicts, context, environment, segments, occupied, queue, statistics,
      )
      statistics.max_queue_length = statistics.max_queue_length.max(
        queue.items.length() + initial.remaining,
      )
      record_bundle_allocation(
        bundle, context, register, environment, segments, occupied, preferred_by_value,
        spill_sets,
      )
      continue
    }
    let did_split = split is Some(candidate) &&
      split_bundle_at_conflict(
        bundle,
        candidate.point,
        candidate.register,
        context,
        segment_owner,
        queue,
        segments,
        segments_by_value,
        segment_spill_set,
        spill_sets,
        occupied,
        ranges,
        loop_depths,
        environment.allocatable_regs,
        statistics,
      )
    if !did_split {
      context.states[bundle] = BundleDeferredSpill
    }
    statistics.max_queue_length = statistics.max_queue_length.max(
      queue.items.length() + initial.remaining,
    )
  }
  queue.reset(context.states.length(), true)
  let second_chance = queue
  for bundle in 0..<context.states.length() {
    if context.states[bundle] is BundleDeferredSpill {
      if spill_sets[context.spill_sets[bundle]].spill_bundle == Some(bundle) {
        prepare_spill_bundle(
          bundle,
          context,
          segments,
          ranges.block_order,
          ranges~,
        )
      }
      second_chance.push(
        bundle,
        context,
        spill_sets[context.spill_sets[bundle]].hint,
      )
    }
  }
  while second_chance.pop() is Some((bundle, _)) {
    guard context.states[bundle] is BundleDeferredSpill else { continue }
    statistics.second_chance_attempts = statistics.second_chance_attempts + 1
    bundle_preferred_registers(
      bundle,
      context,
      spill_sets[context.spill_sets[bundle]].hint,
      segments,
      environment,
      preferred_by_value,
      register_indexes,
      register_order,
      register_order_marks,
    )
    collect_bundle_reuse_registers(
      bundle,
      context,
      segments,
      preferred_by_value,
      register_order_marks,
      has_reuse_peers,
      session.reuse_peer_offsets,
      session.reuse_peer_counts,
      session.reuse_peer_targets,
      reuse_order,
    )
    for register in reuse_order {
      push_bundle_register_index(register_order, register_order_marks, register)
    }
    let mut free_register = -1
    for
      candidate in 0..<(register_order.length() +
      environment.allocatable_regs.length()) {
      let register = bundle_register_candidate(
        register_order, register_order_marks, candidate,
      )
      if register < 0 {
        continue
      }
      let reg = environment.allocatable_regs[register]
      if reg.class != bundle_class(bundle, context, segments) {
        continue
      }
      while conflict_marks.length() < context.states.length() {
        conflict_marks.push(0)
      }
      probe_id = probe_id + 1
      probe_bundle_register(
        bundle,
        register,
        context,
        segments,
        segment_owner,
        occupied,
        clobbers,
        ranges.block_order,
        conflict_marks,
        probe_id,
        probe_conflicts,
        probe,
        statistics,
        conflict_policy=reject_conflicts(),
      )
      if !probe.clobbered && probe.conflicts.is_empty() {
        free_register = register
        break
      }
    }
    if free_register >= 0 {
      record_bundle_allocation(
        bundle, context, free_register, environment, segments, occupied, preferred_by_value,
        spill_sets,
      )
    } else if spill_sets[context.spill_sets[bundle]].spill_bundle ==
      Some(bundle) &&
      context.segments[bundle].length() > 1 {
      allocate_split_spill_segments(
        function, bundle, context, environment, register_indexes, segments, segments_by_value,
        segment_owner, occupied, clobbers, ranges, preferred_by_value, spill_sets,
        statistics,
      )
    } else {
      force_spill_bundle(bundle, context, segments)
    }
  }
  if verify {
    validate_bundle_allocations(context, segments, segment_owner, ranges)
  }
  (context, segment_owner, spill_sets, segment_spill_set, statistics)
}
