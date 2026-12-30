///|
#valtype
priv struct BundlePlanSpan {
  start : ProgramPoint
  start_before : ProgramPoint
  end : ProgramPoint
}

///|
priv struct BundleSpanRuns {
  levels : Array[Array[BundlePlanSpan]?]
}

///|
priv struct ProductionBundlePlan {
  range_to_bundle : Array[Int32]
  segment_to_bundle : Array[Int32]
  bundle_ranges : Array[Array[Int32]]
  bundle_segments : Array[Array[Int32]]
}

///|
/// Check that the plan just built maps every range and segment exactly once.
///
/// A violation means this allocator is broken, not that the input was bad, so
/// it reports through `VerifyError::InvalidPlan` — the same channel
/// `verify_plan.mbt` uses for the same class of claim. Killing the process
/// instead would give whoever is bringing up a target a signal they cannot
/// catch and cannot see the shape of.
fn ProductionBundlePlan::validate(
  self : ProductionBundlePlan,
  range_count : Int32,
  segment_count : Int32,
) -> Unit raise VerifyError {
  if self.range_to_bundle.length() != range_count ||
    self.segment_to_bundle.length() != segment_count ||
    self.bundle_ranges.length() != self.bundle_segments.length() {
    raise InvalidPlan(message="invalid production bundle plan dimensions")
  }
  let seen_ranges = Array::make(range_count, false)
  for bundle, range_ids in self.bundle_ranges {
    for range_id in range_ids {
      if range_id < 0 ||
        range_id >= range_count ||
        seen_ranges[range_id] ||
        self.range_to_bundle[range_id] != bundle {
        raise InvalidPlan(
          message="invalid production bundle range mapping for range \{range_id} in bundle \{bundle}",
        )
      }
      seen_ranges[range_id] = true
    }
  }
  for range_id in 0..<range_count {
    if !seen_ranges[range_id] ||
      self.range_to_bundle[range_id] < 0 ||
      self.range_to_bundle[range_id] >= self.bundle_ranges.length() {
      raise InvalidPlan(
        message="incomplete production bundle range mapping for range \{range_id}",
      )
    }
  }
  let seen_segments = Array::make(segment_count, false)
  for bundle, segment_ids in self.bundle_segments {
    for segment_id in segment_ids {
      if segment_id < 0 ||
        segment_id >= segment_count ||
        seen_segments[segment_id] ||
        self.segment_to_bundle[segment_id] != bundle {
        raise InvalidPlan(
          message="invalid production bundle segment mapping for segment \{segment_id} in bundle \{bundle}",
        )
      }
      seen_segments[segment_id] = true
    }
  }
  for segment_id in 0..<segment_count {
    if !seen_segments[segment_id] ||
      self.segment_to_bundle[segment_id] < 0 ||
      self.segment_to_bundle[segment_id] >= self.bundle_segments.length() {
      raise InvalidPlan(
        message="incomplete production bundle segment mapping for segment \{segment_id}",
      )
    }
  }
}

///|
fn bundle_range_fixed_contract(range : LiveRange) -> (PhysicalReg?, Bool, Bool) {
  let mut fixed_reg : PhysicalReg? = None
  let mut fixed_conflict = false
  let mut has_fixed_def = false
  for i in 0..<range.use_count {
    let use_position = range.use_at(i)
    if use_position.constraint is FixedReg(reg) {
      match fixed_reg {
        None => fixed_reg = Some(reg)
        Some(existing) => if existing != reg { fixed_conflict = true }
      }
      if use_position.kind is LiveDef || use_position.kind is LiveUseDef {
        has_fixed_def = true
      }
    }
  }
  (fixed_reg, fixed_conflict, has_fixed_def)
}

///|
fn bundle_span(
  range : ProgramRange,
  block_order : Array[Int32],
) -> BundlePlanSpan {
  let start_block = block_order
    .get(range.start.block)
    .unwrap_or(range.start.block)
  let end_block = block_order.get(range.end.block).unwrap_or(range.end.block)
  let start_before_inst = if range.start.inst >= 0 && range.start.inst % 2 == 1 {
    range.start.inst - 1
  } else {
    range.start.inst
  }
  {
    start: ProgramPoint(start_block, range.start.inst),
    start_before: ProgramPoint(start_block, start_before_inst),
    end: ProgramPoint(end_block, range.end.inst),
  }
}

///|
fn compare_bundle_span_point(lhs : ProgramPoint, rhs : ProgramPoint) -> Int32 {
  if lhs.block != rhs.block {
    lhs.block - rhs.block
  } else {
    lhs.inst - rhs.inst
  }
}

///|
fn bundle_span_runs_for_root(
  by_id : FixedArray[LiveRange?],
  span_cache : Array[BundleSpanRuns?],
  root : Int32,
  block_order : Array[Int32],
) -> BundleSpanRuns {
  match span_cache[root] {
    Some(runs) => runs
    None => {
      let live = by_id[root].unwrap()
      let spans = Array::makei(live.fragment_count, i => {
        bundle_span(live.fragment_at(i), block_order)
      })
      let runs : BundleSpanRuns = { levels: [Some(spans)], }
      span_cache[root] = Some(runs)
      runs
    }
  }
}

///|
/// Ends are ordered within a run. Walk short gaps directly and search
/// longer gaps in a window proportional to the distance skipped.
#inline
fn advance_bundle_spans(
  spans : Array[BundlePlanSpan],
  index : Int32,
  start : ProgramPoint,
) -> Int32 {
  let mut probe = index + 1
  let stop = (spans.length() - probe).min(8) + probe
  while probe < stop {
    if compare_bundle_span_point(spans[probe].end, start) >= 0 {
      return probe
    }
    probe += 1
  }
  if probe == spans.length() {
    return probe
  }
  search_bundle_spans(spans, probe, start)
}

///|
fn search_bundle_spans(
  spans : Array[BundlePlanSpan],
  first : Int32,
  start : ProgramPoint,
) -> Int32 {
  let last = spans.length() - 1
  if compare_bundle_span_point(spans[last].end, start) < 0 {
    return spans.length()
  }
  let mut lo = first
  let mut hi = first
  while compare_bundle_span_point(spans[hi].end, start) < 0 {
    lo = hi + 1
    hi += (lo - first).min(last - hi)
  }
  // Equal endpoints still conflict.
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if compare_bundle_span_point(spans[mid].end, start) < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn bundle_spans_conflict(
  lhs : Array[BundlePlanSpan],
  lhs_has_fixed_def : Bool,
  rhs : Array[BundlePlanSpan],
  rhs_has_fixed_def : Bool,
) -> Bool {
  let mut lhs_index = 0
  let mut rhs_index = 0
  while lhs_index < lhs.length() && rhs_index < rhs.length() {
    let left = lhs[lhs_index]
    let right = rhs[rhs_index]
    let left_start = if lhs_has_fixed_def {
      left.start_before
    } else {
      left.start
    }
    let right_start = if rhs_has_fixed_def {
      right.start_before
    } else {
      right.start
    }
    if compare_bundle_span_point(left_start, right.end) > 0 {
      rhs_index = advance_bundle_spans(rhs, rhs_index, left_start)
    } else if compare_bundle_span_point(right_start, left.end) > 0 {
      lhs_index = advance_bundle_spans(lhs, lhs_index, right_start)
    } else {
      return true
    }
  }
  false
}

///|
fn BundleSpanRuns::conflicts(
  self : BundleSpanRuns,
  self_has_fixed_def : Bool,
  other : BundleSpanRuns,
  other_has_fixed_def : Bool,
) -> Bool {
  for left in self.levels {
    if left is Some(left) {
      for right in other.levels {
        if right is Some(right) &&
          bundle_spans_conflict(
            left, self_has_fixed_def, right, other_has_fixed_def,
          ) {
          return true
        }
      }
    }
  }
  false
}

///|
fn merge_bundle_spans(
  lhs : Array[BundlePlanSpan],
  rhs : Array[BundlePlanSpan],
) -> Array[BundlePlanSpan] {
  let merged : Array[BundlePlanSpan] = Array(
    capacity=lhs.length() + rhs.length(),
  )
  let mut lhs_index = 0
  let mut rhs_index = 0
  while lhs_index < lhs.length() && rhs_index < rhs.length() {
    if compare_bundle_span_point(lhs[lhs_index].start, rhs[rhs_index].start) <=
      0 {
      merged.push(lhs[lhs_index])
      lhs_index += 1
    } else {
      merged.push(rhs[rhs_index])
      rhs_index += 1
    }
  }
  while lhs_index < lhs.length() {
    merged.push(lhs[lhs_index])
    lhs_index += 1
  }
  while rhs_index < rhs.length() {
    merged.push(rhs[rhs_index])
    rhs_index += 1
  }
  merged
}

///|
fn BundleSpanRuns::merge_run(
  self : BundleSpanRuns,
  start_level : Int32,
  run : Array[BundlePlanSpan],
) -> Unit {
  let mut level = start_level
  let mut carry = run
  while true {
    while self.levels.length() <= level {
      self.levels.push(None)
    }
    match self.levels[level] {
      None => {
        self.levels[level] = Some(carry)
        return
      }
      Some(existing) => {
        self.levels[level] = None
        carry = merge_bundle_spans(existing, carry)
        level = level + 1
      }
    }
  }
}

///|
fn BundleSpanRuns::merge_from(
  self : BundleSpanRuns,
  other : BundleSpanRuns,
) -> Unit {
  for level, run in other.levels {
    if run is Some(run) {
      self.merge_run(level, run)
    }
  }
}

///|
fn try_merge_bundle_edge(
  union_find : UnionFind,
  by_id : FixedArray[LiveRange?],
  edge : (Int32, Int32),
  fixed_reg_cache : Array[PhysicalReg?],
  fixed_conflict_cache : Array[Bool],
  fixed_def_cache : Array[Bool],
  fixed_initialized : Array[Bool],
  span_cache : Array[BundleSpanRuns?],
  block_order : Array[Int32],
) -> Unit {
  let (target, source) = edge
  if target < 0 ||
    source < 0 ||
    target >= by_id.length() ||
    source >= by_id.length() {
    return
  }
  let target_root = union_find.find(target)
  let source_root = union_find.find(source)
  if target_root == source_root ||
    by_id[target_root].unwrap().vreg.class !=
    by_id[source_root].unwrap().vreg.class {
    return
  }
  for root in [target_root, source_root] {
    if !fixed_initialized[root] {
      let (fixed_reg, fixed_conflict, has_fixed_def) = bundle_range_fixed_contract(
        by_id[root].unwrap(),
      )
      fixed_reg_cache[root] = fixed_reg
      fixed_conflict_cache[root] = fixed_conflict
      fixed_def_cache[root] = has_fixed_def
      fixed_initialized[root] = true
    }
  }
  if fixed_conflict_cache[target_root] || fixed_conflict_cache[source_root] {
    return
  }
  match (fixed_reg_cache[target_root], fixed_reg_cache[source_root]) {
    (Some(lhs), Some(rhs)) => if lhs != rhs { return }
    _ => ()
  }
  let target_spans = bundle_span_runs_for_root(
    by_id, span_cache, target_root, block_order,
  )
  let source_spans = bundle_span_runs_for_root(
    by_id, span_cache, source_root, block_order,
  )
  if target_spans.conflicts(
      fixed_def_cache[target_root],
      source_spans,
      fixed_def_cache[source_root],
    ) {
    return
  }
  if !union_find.union_into(source_root, target_root) {
    return
  }
  fixed_def_cache[target_root] = fixed_def_cache[target_root] ||
    fixed_def_cache[source_root]
  fixed_reg_cache[target_root] = match
    (fixed_reg_cache[target_root], fixed_reg_cache[source_root]) {
    (Some(reg), _) => Some(reg)
    (_, Some(reg)) => Some(reg)
    _ => None
  }
  fixed_conflict_cache[target_root] = false
  target_spans.merge_from(source_spans)
  span_cache[source_root] = None
}

///|
fn build_production_bundle_plan_from_range_edges(
  ranges : LiveRangeSet,
  segments : Array[AllocationSegment],
  edges : Array[(Int32, Int32)],
  verify~ : Bool = true,
) -> ProductionBundlePlan raise VerifyError {
  let count = ranges.length()
  let union_find = UnionFind(count)
  if !edges.is_empty() {
    let by_id : FixedArray[LiveRange?] = FixedArray::make(count, None)
    for range in ranges.ranges {
      by_id[range.id] = Some(range)
    }
    let fixed_reg_cache = Array::make(count, None)
    let fixed_conflict_cache = Array::make(count, false)
    let fixed_def_cache = Array::make(count, false)
    let fixed_initialized = Array::make(count, false)
    let span_cache = Array::make(count, None)
    for edge in edges {
      try_merge_bundle_edge(
        union_find,
        by_id,
        edge,
        fixed_reg_cache,
        fixed_conflict_cache,
        fixed_def_cache,
        fixed_initialized,
        span_cache,
        ranges.block_order,
      )
    }
  }
  let range_to_bundle = Array::make(count, -1)
  let root_to_bundle = Array::make(count, -1)
  let bundle_segments : Array[Array[Int32]] = []
  // Allocation only consumes bundle_segments. Build the inverse mappings
  // used by validate only when verification is enabled.
  let bundle_ranges : Array[Array[Int32]] = []
  for range_id in 0..<count {
    let root = union_find.find(range_id)
    let bundle = if root_to_bundle[root] >= 0 {
      root_to_bundle[root]
    } else {
      let bundle = bundle_segments.length()
      root_to_bundle[root] = bundle
      bundle_segments.push(Array(capacity=1))
      if verify {
        bundle_ranges.push([])
      }
      bundle
    }
    range_to_bundle[range_id] = bundle
    if verify {
      bundle_ranges[bundle].push(range_id)
    }
  }
  let segment_to_bundle = if verify {
    Array::make(segments.length(), -1)
  } else {
    []
  }
  for segment_id, segment in segments {
    let range = ranges.get_by_vreg(segment.value).unwrap()
    let bundle = range_to_bundle[range.id]
    if verify {
      segment_to_bundle[segment_id] = bundle
    }
    bundle_segments[bundle].push(segment_id)
  }
  for segment_ids in bundle_segments {
    if segment_ids.length() < 2 {
      continue
    }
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
  let plan : ProductionBundlePlan = {
    range_to_bundle,
    segment_to_bundle,
    bundle_ranges,
    bundle_segments,
  }
  if verify {
    plan.validate(count, segments.length())
  }
  plan
}

///|
fn[F : FunctionView] collect_production_bundle_edges(
  function : F,
  ranges : LiveRangeSet,
) -> Array[(Int32, Int32)] {
  let edges : Array[(Int32, Int32)] = []
  fn add_edge(target : VirtualReg, source : VirtualReg) -> Unit {
    if target != source &&
      ranges.get_by_vreg(target) is Some(target_range) &&
      ranges.get_by_vreg(source) is Some(source_range) {
      edges.push((target_range.id, source_range.id))
    }
  }
  for block in 0..<function.block_count() {
    for index in 0..<function.block_instruction_count(block) {
      let operands = function.instruction_operands(
        function.block_instruction_at(block, index),
      )
      for def in operands {
        if def.tie_id >= 0 && (def.role is Def || def.role is UseDef) {
          for use_ in operands {
            if use_.tie_id == def.tie_id &&
              (use_.role is Use || use_.role is UseDef) {
              add_edge(def.vreg, use_.vreg)
            }
          }
        }
      }
    }
    for successor_index in 0..<function.block_successor_count(block) {
      let target = function.block_successor_at(block, successor_index)
      let count = function
        .edge_argument_count(block, successor_index)
        .min(function.block_parameter_count(target))
      for index in 0..<count {
        let argument = function.edge_argument_at(block, successor_index, index)
        let parameter = function.block_parameter_at(target, index)
        add_edge(parameter, argument)
      }
    }
  }
  edges
}

///|
fn[F : FunctionView] build_production_bundle_plan(
  function : F,
  ranges : LiveRangeSet,
  segments : Array[AllocationSegment],
  verify~ : Bool = true,
) -> ProductionBundlePlan raise VerifyError {
  build_production_bundle_plan_from_range_edges(
    ranges,
    segments,
    collect_production_bundle_edges(function, ranges),
    verify~,
  )
}
