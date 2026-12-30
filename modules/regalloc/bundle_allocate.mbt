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
#valtype
priv struct SpillSet {
  hint : Int32
  remaining_splits : Int32
  spill_bundle : Int32?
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
    segments: [],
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
    occupied_parent: [],
    occupied_nodes: [],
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
#valtype
priv enum BundlePop {
  Empty
  Queued(Int32, Int32)
}

///|
fn BundleQueue::pop(self : BundleQueue) -> BundlePop {
  if self.items.is_empty() {
    return Empty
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
  Queued(first.bundle, first.hint)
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
) -> BundlePop {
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
  Queued(bundle, -1)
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
fn split_conflicts(eviction_limit : Int32) -> BundleProbeConflictPolicy {
  { kind: 0, limit: eviction_limit, }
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
  if segment_ids.length() == 1 && boundary_cost == 0 {
    let segment = segments[segment_ids[0]]
    return {
      priority: ranges.program_range_length(segment.range),
      weight: segment.weight.max(1),
      has_fixed_constraint: segment.fixed_hint is Preferred(_),
    }
  }
  let mut priority = 0
  let mut weighted_cost = 0L
  let mut has_fixed_constraint = false
  for i in 0..<segment_ids.length() {
    let segment = segments[segment_ids[i]]
    let segment_priority = ranges.program_range_length(segment.range)
    priority = priority + segment_priority
    weighted_cost = weighted_cost +
      segment.weight.to_int64() * segment_priority.to_int64()
    has_fixed_constraint = has_fixed_constraint ||
      segment.fixed_hint is Preferred(_)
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
  let count = initial_segments.length()
  session.context_priorities..clear().reserve_capacity(count)
  session.context_weights..clear().reserve_capacity(count)
  session.context_fixed_constraints..clear().reserve_capacity(count)
  session.context_boundary_costs..clear().reserve_capacity(count)
  session.context_minimals..clear().reserve_capacity(count)
  session.context_spill_sets..clear().reserve_capacity(count)
  {
    segments: initial_segments,
    priorities: session.context_priorities,
    weights: session.context_weights,
    fixed_constraints: session.context_fixed_constraints,
    boundary_costs: session.context_boundary_costs,
    minimals: session.context_minimals,
    spill_sets: session.context_spill_sets,
    states: Array(capacity=count),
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
  let spill_sets : Array[SpillSet] = Array(capacity=context.segments.length())
  let segment_spill_set = session.segment_spill_set
  reset_dense_array(segment_spill_set, segments.length(), -1)
  for bundle, segment_ids in context.segments {
    let spill_set = spill_sets.length()
    context.add_bundle(segment_ids, segments, spill_set, ranges~) |> ignore
    // Allow more cuts on long lifetimes while bounding repeated conflict probes.
    let remaining_splits = (32 - context.priorities[bundle].clz()).max(2)
    spill_sets.push({ hint: -1, remaining_splits, spill_bundle: None, })
    for i in 0..<segment_ids.length() {
      let segment_id = segment_ids[i]
      segment_owner[segment_id] = bundle
      segment_spill_set[segment_id] = spill_set
    }
  }
  (context, segment_owner, spill_sets, segment_spill_set)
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
  bundle_segments : Array[Int32],
  occupied : RegisterAllocationIndex,
  clobbers : RegisterClobberIndex,
  conflict_marks : Array[Int32],
  probe_id : Int32,
  result : BundleRegisterProbe,
  statistics : BundleAllocationCounters,
  conflict_policy~ : BundleProbeConflictPolicy,
  start~ : BundleProbeStart = Unsearched,
) -> Unit {
  result.conflicts.clear()
  result.conflict_cost = 0
  result.has_first_conflict = false
  result.clobbered = false
  result.cutoff_exceeded = false
  if start is Unsearched {
    statistics.register_probes += 1
  }
  guard !bundle_segments.is_empty() else { return }
  let mut assigned = match start {
    Unsearched =>
      occupied.seek_key(register, occupied.nodes[bundle_segments[0]].start)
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
    // Compare the coordinates cached in each occupancy node. Read the
    // full segment range only when resuming the search after a long skip
    // or recording the first overlap with another bundle.
    let current_segment = bundle_segments[bundle_index]
    if occupied.segment_end_before_start(conflict_segment, current_segment) {
      skipped_bundle = 0
      assigned = occupied.nodes[conflict_segment].next
      skipped_occupied = skipped_occupied + 1
      if skipped_occupied >= 16 {
        assigned = occupied.seek(
          register,
          occupied.segments[current_segment].range.start,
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
    let owner = occupied.segment_owner[conflict_segment]
    if owner != bundle && conflict_marks[owner] != probe_id {
      conflict_marks[owner] = probe_id
      result.conflicts.push(owner)
      statistics.conflicts = statistics.conflicts + 1
      result.conflict_cost = result.conflict_cost.max(context.weights[owner])
      // Both streams are ordered. Later overlaps can raise the cost but
      // cannot move the split point earlier.
      if !result.has_first_conflict {
        let later = if occupied.nodes[current_segment].start >=
          occupied.nodes[conflict_segment].start {
          current_segment
        } else {
          conflict_segment
        }
        result.first_conflict = occupied.segments[later].range.start
        result.has_first_conflict = true
      }
      if conflict_policy.kind == 2 ||
        result.conflict_cost > conflict_policy.limit {
        if conflict_policy.kind == 0 {
          // Eviction is ruled out. Keep the split candidate and check for
          // an earlier clobber below.
          break
        }
        result.cutoff_exceeded = true
        return
      }
    }
    if owner != bundle && occupied.owner_is_contiguous(owner) {
      let owner_segments = context.segments[owner]
      assigned = occupied.nodes[owner_segments[owner_segments.length() - 1]].next
      continue
    }
    if occupied.segment_end_before_or_equal(conflict_segment, current_segment) {
      assigned = occupied.nodes[conflict_segment].next
    } else {
      bundle_index = bundle_index + 1
    }
  }
  // A clobber can rule out eviction or move the split point earlier.
  let clobber = clobbers.first_intersection(register, bundle_segments, occupied)
  if clobber.present {
    result.clobbered = true
    result.cutoff_exceeded = conflict_policy.kind == 2
    result.first_conflict = earlier_conflict_point(
      result.has_first_conflict,
      result.first_conflict,
      clobber.point,
      occupied.block_order,
    )
    result.has_first_conflict = true
  }
}

///|
fn push_bundle_register_candidate(
  order : Array[Int32],
  order_marks : Array[Bool],
  register_indexes : PhysicalRegisterIndex,
  registers : Array[PhysicalReg],
  reg : PhysicalReg,
) -> Unit {
  guard register_indexes.find(registers, reg) is Some(owner) else { return }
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
  bundle_segments : Array[Int32],
  hint : Int32,
  segments : Array[AllocationSegment],
  environment : MachineEnv,
  preferred_by_value : Array[Int32],
  register_indexes : PhysicalRegisterIndex,
  order : Array[Int32],
  order_marks : Array[Bool],
) -> Unit {
  for i in 0..<order.length() {
    order_marks[order[i]] = false
  }
  order.clear()
  push_bundle_register_index(order, order_marks, hint)
  for i in 0..<bundle_segments.length() {
    let segment = segments[bundle_segments[i]]
    if segment.fixed_hint is Preferred(reg) {
      push_bundle_register_candidate(
        order,
        order_marks,
        register_indexes,
        environment.allocatable_regs,
        reg,
      )
    }
    if segment.preference_hint is Preferred(reg) {
      push_bundle_register_candidate(
        order,
        order_marks,
        register_indexes,
        environment.allocatable_regs,
        reg,
      )
    }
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
          segments[segment_id] = {
            ..segments[segment_id],
            location: Unassigned,
          }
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
  single_parent~ : Int32 = -1,
) -> Unit {
  let reg = environment.allocatable_regs[register]
  for segment_id in context.segments[bundle] {
    let segment = segments[segment_id]
    segments[segment_id] = { ..segment, location: SegmentReg(reg), }
    preferred_by_value[segment.value.id] = register
    occupied.insert(register, segment_id, parent=single_parent)
  }
  let spill_set = context.spill_sets[bundle]
  spill_sets[spill_set] = { ..spill_sets[spill_set], hint: register, }
  context.states[bundle] = BundleReg(reg)
}

///|
fn force_spill_bundle(
  bundle : Int32,
  context : AllocationContext,
  segments : Array[AllocationSegment],
) -> Unit {
  for segment_id in context.segments[bundle] {
    segments[segment_id] = { ..segments[segment_id], location: SegmentSpill, }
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
      spill_sets[spill_set] = {
        ..spill_sets[spill_set],
        spill_bundle: Some(spill_bundle),
      }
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
  if segment_ids.length() > 1 {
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
  }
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
priv struct SegmentSplitter {
  spill : Array[Int32]
  occupied : RegisterAllocationIndex
  segments_by_value : FixedArray[ValueSegments]
  segment_spill_set : Array[Int32]
  ranges : LiveRangeSet
  loop_depths : Array[Int32]
  allocatable : Array[PhysicalReg]
}

///|
fn SegmentSplitter::append_segment(
  self : SegmentSplitter,
  source : Int32,
  live_range : LiveRange,
  uses : SegmentUses,
  range : ProgramRange,
) -> Int32 {
  let { segments, segment_owner, .. } = self.occupied
  let id = segments.length()
  segments.push(
    AllocationSegment(
      live_range,
      uses,
      range,
      self.loop_depths,
      self.ranges,
      self.allocatable,
    ),
  )
  add_value_segment(self.segments_by_value, live_range.vreg.id, id)
  segment_owner.push(segment_owner[source])
  self.segment_spill_set.push(self.segment_spill_set[source])
  self.occupied.add_segment(id)
  id
}

///|
fn SegmentSplitter::split_segment_around_gap(
  self : SegmentSplitter,
  segment_id : Int32,
  point : ProgramPoint,
) -> SegmentGapSplit? {
  let { ranges, loop_depths, allocatable, occupied, .. } = self
  let segments = occupied.segments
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
  let next_use = live_range.first_use_at_or_after(
    segment.uses,
    point,
    ranges.block_order,
  )
  let at_use = next_use < segment.uses.end &&
    live_range.use_at(next_use).point == point
  if next_use > segment.uses.start {
    let prev = live_range.use_at(next_use - 1).point
    if prev.block == point.block {
      gap_start = gap_start.max(prev.inst + 1)
    }
  }
  if next_use < segment.uses.end {
    let next = live_range.use_at(next_use).point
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
  let start = ProgramPoint(point.block, gap_start)
  let end = ProgramPoint(point.block, gap_end)
  // The first partition keeps the original segment ID. A split at a use
  // always has a prefix because the use at the segment start was rejected.
  let has_prefix = start != segment.range.start
  let first_end = if !has_prefix {
    end
  } else if gap_start == -1 {
    let block = ranges.blocks_by_order[ranges.block_order[point.block] - 1]
    ProgramPoint(block, ranges.block_ends[block])
  } else {
    ProgramPoint(point.block, gap_start - 1)
  }
  segments[segment_id] = AllocationSegment(
    live_range,
    { start: segment.uses.start, end: next_use, },
    ProgramRange(segment.range.start, first_end),
    loop_depths,
    ranges,
    allocatable,
    location=segment.location,
  )
  occupied.refresh_segment(segment_id)
  let before = if has_prefix { Some(segment_id) } else { None }
  let spill = if at_use {
    None
  } else if !has_prefix {
    Some(segment_id)
  } else {
    Some(
      self.append_segment(
        segment_id,
        live_range,
        { start: next_use, end: next_use, },
        ProgramRange(start, end),
      ),
    )
  }
  let after = if !at_use && end == segment.range.end {
    None
  } else {
    let next = if at_use {
      point
    } else if gap_end == ranges.block_ends[point.block] {
      ProgramPoint(
        ranges.blocks_by_order[ranges.block_order[point.block] + 1],
        -1,
      )
    } else {
      ProgramPoint(point.block, gap_end + 1)
    }
    Some(
      self.append_segment(
        segment_id,
        live_range,
        { start: next_use, end: segment.uses.end, },
        ProgramRange(next, segment.range.end),
      ),
    )
  }
  Some({ before, spill, after, })
}

///|
fn SegmentSplitter::collect_spills(
  self : SegmentSplitter,
  side : Array[Int32],
) -> Unit {
  side.retain(segment_id => {
    let uses = self.occupied.segments[segment_id].uses
    if uses.start == uses.end {
      self.spill.push(segment_id)
      false
    } else {
      true
    }
  })
}

///|
/// A successful split moves a segment to spill, partitions a multi-segment
/// bundle, or removes a non-empty gap from a singleton range.
fn SegmentSplitter::split_bundle_at_conflict(
  self : SegmentSplitter,
  bundle : Int32,
  split_point : ProgramPoint,
  hint : Int32,
  context : AllocationContext,
  queue : BundleQueue,
  spill_sets : Array[SpillSet],
  statistics : BundleAllocationCounters,
) -> Bool {
  let { segments, segment_owner, .. } = self.occupied
  let { ranges, loop_depths, .. } = self
  if context.minimals[bundle] {
    return false
  }
  let spill_set = context.spill_sets[bundle]
  let state = spill_sets[spill_set]
  if state.remaining_splits <= 0 {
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
  let spill = self.spill
  spill.clear()
  for segment_id in bundle_segments {
    let segment = segments[segment_id]
    if segment.range.end.compare_with_order(point, ranges.block_order) < 0 {
      before.push(segment_id)
    } else if segment.range.start.compare_with_order(point, ranges.block_order) >=
      0 {
      after.push(segment_id)
    } else if self.split_segment_around_gap(segment_id, point) is Some(parts) {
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
  self.collect_spills(before)
  self.collect_spills(after)
  let split_individually = (before.is_empty() || after.is_empty()) &&
    spill.is_empty()
  if split_individually && bundle_segments.length() <= 1 {
    return false
  }
  spill_sets[spill_set] = {
    ..state,
    remaining_splits: state.remaining_splits - 1,
  }
  context.states[bundle] = BundleSplit
  statistics.bundle_splits = statistics.bundle_splits + 1
  if split_individually {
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
priv enum SplitCandidate {
  NoSplit
  Split(register~ : Int32, cost~ : Int32, point~ : ProgramPoint)
}

///|
fn SplitCandidate::improved_by(
  self : SplitCandidate,
  candidate_cost : Int32,
  candidate_point : ProgramPoint,
  block_order : Array[Int32],
) -> Bool {
  match self {
    NoSplit => true
    Split(cost~, point~, ..) =>
      candidate_cost < cost ||
      (
        candidate_cost == cost &&
        candidate_point.compare_with_order(point, block_order) > 0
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
  segments_by_value : FixedArray[ValueSegments],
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
    guard segments_by_value[segment.value.id] is SeveralSegments(peers) else {
      force_spill_bundle(child, context, segments)
      continue
    }
    let mut kept_register = -1
    for peer_id in peers {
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
          let node = occupied.nodes[seg_id]
          let assigned = occupied.seek_key(slot, node.start)
          let busy = assigned >= 0 && occupied.nodes[assigned].start <= node.end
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
  for segment_id, segment in segments {
    let owner = segment_owner[segment_id]
    if owner < 0 ||
      owner >= context.states.length() ||
      !seen_segments[segment_id] {
      raise InvalidPlan(
        message="invalid allocation bundle ownership for segment \{segment_id}: owner \{owner}",
      )
    }
    match (context.states[owner], segment.location) {
      (BundleReg(expected), SegmentReg(actual)) if expected == actual => ()
      (BundleSpill, SegmentSpill) => ()
      _ =>
        raise InvalidPlan(
          message="incomplete atomic bundle allocation for segment \{segment_id} in bundle \{owner}",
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
  segments_by_value : FixedArray[ValueSegments],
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
  let splitter : SegmentSplitter = {
    spill: [],
    occupied,
    segments_by_value,
    segment_spill_set,
    ranges,
    loop_depths,
    allocatable: environment.allocatable_regs,
  }
  let clobbers = build_register_clobber_index(
    function,
    environment,
    ranges,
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
  let registers = environment.allocatable_regs[:]
  let probe_starts = FixedArray::make(
    registers.length(),
    BundleProbeStart::Unsearched,
  )
  statistics.max_queue_length = context.states.length()

  allocate~: while initial.pop(queue) is Queued(bundle, queue_hint) {
    statistics.queue_pops = statistics.queue_pops + 1
    if !(context.states[bundle] is BundlePending) {
      continue allocate~
    }
    let spill_set = spill_sets[context.spill_sets[bundle]]
    let bundle_segments = context.segments[bundle]
    bundle_preferred_registers(
      bundle_segments,
      if spill_set.hint >= 0 {
        spill_set.hint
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
    let class = segments[bundle_segments[0]].value.class
    let register_count = register_order.length() + registers.length()
    // A single range can usually take a free register. In that case there
    // is no need to compute split points or eviction costs for earlier choices.
    let single = bundle_segments.length() == 1
    if single || !reuse_order.is_empty() {
      let { start, end, .. } = occupied.nodes[bundle_segments[0]]
      // Try hints, then reusable inputs, then the remaining machine order.
      // Keep the original order intact for eviction scoring below.
      let preferred = register_order.length() + reuse_order.length()
      let limit = if single {
        preferred + registers.length()
      } else {
        preferred
      }
      for i in 0..<limit {
        let register = if i < register_order.length() {
          register_order[i]
        } else if i < preferred {
          reuse_order[i - register_order.length()]
        } else {
          let slot = i - preferred
          if register_order_marks[slot] || reuse_order.contains(slot) {
            continue
          }
          slot
        }
        if registers[register].class != class {
          continue
        }
        let parent = if single {
          statistics.register_probes += 1
          let search = occupied.search(register, start)
          let assigned = search.first
          // Scoring revisits these slots before any allocation changes.
          if assigned >= 0 {
            statistics.occupied_segments_scanned += 1
            if occupied.nodes[assigned].start <= end {
              probe_starts[register] = Occupied(assigned)
              continue
            }
          }
          let clobber = clobbers.first_intersection(
            register, bundle_segments, occupied,
          )
          if clobber.present {
            probe_starts[register] = Reserved(clobber.point)
            continue
          }
          search.parent
        } else {
          probe_id = probe_id + 1
          probe_bundle_register(
            bundle,
            register,
            context,
            bundle_segments,
            occupied,
            clobbers,
            conflict_marks,
            probe_id,
            probe,
            statistics,
            conflict_policy=reject_conflicts(),
          )
          if probe.clobbered || !probe.conflicts.is_empty() {
            continue
          }
          -1
        }
        record_bundle_allocation(
          bundle,
          context,
          register,
          environment,
          segments,
          occupied,
          preferred_by_value,
          spill_sets,
          single_parent=parent,
        )
        continue allocate~
      }
    }
    let mut eviction : Int32? = None
    eviction_conflicts.clear()
    let mut split : SplitCandidate = NoSplit
    let minimal = context.minimals[bundle]
    let can_split = !minimal && spill_set.remaining_splits > 0
    let eviction_limit = if !minimal || context.fixed_constraints[bundle] {
      context.weights[bundle] - 1
    } else {
      -1
    }
    let mut conflict_policy = if can_split {
      split_conflicts(eviction_limit)
    } else {
      limited_conflicts(eviction_limit)
    }
    for candidate in 0..<register_count {
      if single && eviction_limit < 0 {
        break
      }
      let register = bundle_register_candidate(
        register_order, register_order_marks, candidate,
      )
      if register < 0 {
        continue
      }
      let reg = registers[register]
      if reg.class != class {
        continue
      }
      probe_id = probe_id + 1
      probe_bundle_register(
        bundle,
        register,
        context,
        bundle_segments,
        occupied,
        clobbers,
        conflict_marks,
        probe_id,
        probe,
        statistics,
        conflict_policy~,
        start=if single { probe_starts[register] } else { Unsearched },
      )
      if probe.cutoff_exceeded {
        continue
      }
      if !probe.clobbered && probe.conflicts.is_empty() {
        record_bundle_allocation(
          bundle, context, register, environment, segments, occupied, preferred_by_value,
          spill_sets,
        )
        continue allocate~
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
        if split.improved_by(move_cost, conflict_point, ranges.block_order) {
          split = Split(register~, cost=move_cost, point=conflict_point)
        }
      }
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
      continue allocate~
    }
    let did_split = split is Split(register~, point~, ..) &&
      splitter.split_bundle_at_conflict(
        bundle, point, register, context, queue, spill_sets, statistics,
      )
    if did_split {
      while conflict_marks.length() < context.states.length() {
        conflict_marks.push(0)
      }
    } else {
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
  while second_chance.pop() is Queued(bundle, _) {
    guard context.states[bundle] is BundleDeferredSpill else { continue }
    statistics.second_chance_attempts = statistics.second_chance_attempts + 1
    let bundle_segments = context.segments[bundle]
    bundle_preferred_registers(
      bundle_segments,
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
    let class = segments[bundle_segments[0]].value.class
    for candidate in 0..<(register_order.length() + registers.length()) {
      let register = bundle_register_candidate(
        register_order, register_order_marks, candidate,
      )
      if register < 0 {
        continue
      }
      let reg = registers[register]
      if reg.class != class {
        continue
      }
      probe_id = probe_id + 1
      probe_bundle_register(
        bundle,
        register,
        context,
        bundle_segments,
        occupied,
        clobbers,
        conflict_marks,
        probe_id,
        probe,
        statistics,
        conflict_policy=reject_conflicts(),
      )
      if !probe.clobbered && probe.conflicts.is_empty() {
        record_bundle_allocation(
          bundle, context, register, environment, segments, occupied, preferred_by_value,
          spill_sets,
        )
        break
      }
    } nobreak {
      if spill_sets[context.spill_sets[bundle]].spill_bundle == Some(bundle) &&
        bundle_segments.length() > 1 {
        allocate_split_spill_segments(
          function, bundle, context, environment, register_indexes, segments, segments_by_value,
          segment_owner, occupied, clobbers, ranges, preferred_by_value, spill_sets,
          statistics,
        )
        while conflict_marks.length() < context.states.length() {
          conflict_marks.push(0)
        }
      } else {
        force_spill_bundle(bundle, context, segments)
      }
    }
  }
  if verify {
    validate_bundle_allocations(context, segments, segment_owner, ranges)
  }
  (context, segment_owner, spill_sets, segment_spill_set, statistics)
}
