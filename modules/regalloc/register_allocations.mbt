///|
#valtype
priv struct OccupiedNode {
  start : Int64
  end : Int64
  left : Int32
  right : Int32
  previous : Int32
  next : Int32
}

///|
fn OccupiedNode::OccupiedNode(start : Int64, end : Int64) -> OccupiedNode {
  { start, end, left: -1, right: -1, previous: -1, next: -1, }
}

///|
/// Intrusive ordered ranges assigned to physical registers.
///
/// Every allocation segment owns one node slot, regardless of how often it is
/// evicted and reinserted. The treap keeps expected logarithmic updates without
/// shifting an occupied suffix or allocating a tree node. Assigned ranges on
/// one register are disjoint, so ordering by inclusive end is also ordering by
/// start; a bundle probe can merge this stream with its ordered segments. Run
/// counts track whether all segments owned by one allocated bundle are adjacent
/// and can therefore be skipped after their first conflict.
priv struct RegisterAllocationIndex {
  segments : Array[AllocationSegment]
  segment_owner : Array[Int32]
  owner_run_count : Array[Int32]
  block_order : Array[Int32]
  roots : Array[Int32]
  recent : FixedArray[Int32]
  root_by_slot : Array[Int32]
  // Searches follow child and order links. Keep the update-only parent
  // indices separate so each search node fits in 32 bytes.
  parent : Array[Int32]
  nodes : Array[OccupiedNode]
}

///|
fn[T] reset_dense_array(array : Array[T], length : Int32, value : T) -> Unit {
  array.clear()
  array.resize(length, value)
}

///|
fn program_point_block_order(
  point : ProgramPoint,
  block_order : Array[Int32],
) -> Int32 {
  if point.block >= 0 && point.block < block_order.length() {
    block_order[point.block]
  } else {
    point.block
  }
}

///|
fn ordered_program_point_key(
  point : ProgramPoint,
  block_order : Array[Int32],
) -> Int64 {
  // Bias the signed instruction into the low 32 bits. The ordered block id in
  // the high 32 bits then preserves ProgramPoint's lexicographic order exactly.
  program_point_block_order(point, block_order).to_int64() * 4294967296L +
  point.inst.to_int64() +
  2147483648L
}

///|
fn RegisterAllocationIndex::for_session(
  session : AllocationSession,
  register_count : Int32,
  segments : Array[AllocationSegment],
  segment_owner : Array[Int32],
  owner_run_count : Array[Int32],
  block_order : Array[Int32],
  aliases~ : Array[(Int32, Int32)] = [],
) -> RegisterAllocationIndex {
  session.occupied_block_order.clear()
  session.occupied_block_order.append(block_order)
  reset_dense_array(session.occupied_roots, register_count, -1)
  reset_dense_array(session.occupied_parent, segments.length(), -1)
  reset_dense_array(
    session.occupied_nodes,
    segments.length(),
    OccupiedNode(0L, 0L),
  )
  // Typed registers that alias must probe and update the same occupancy tree.
  let root_by_slot = if aliases.is_empty() {
    []
  } else {
    let owners = Array::makei(register_count, i => i)
    for (slot, owner) in aliases {
      owners[slot] = owner
    }
    owners
  }
  let index : RegisterAllocationIndex = {
    segments,
    segment_owner,
    owner_run_count,
    block_order: session.occupied_block_order,
    roots: session.occupied_roots,
    recent: FixedArray::make(register_count, -1),
    root_by_slot,
    parent: session.occupied_parent,
    nodes: session.occupied_nodes,
  }
  for id in 0..<segments.length() {
    index.refresh_segment(id)
  }
  index
}

///|
fn RegisterAllocationIndex::root_slot(
  self : RegisterAllocationIndex,
  typed_slot : Int32,
) -> Int32 {
  if self.root_by_slot.is_empty() {
    typed_slot
  } else {
    self.root_by_slot[typed_slot]
  }
}

///|
fn RegisterAllocationIndex::refresh_segment(
  self : RegisterAllocationIndex,
  segment : Int32,
) -> Unit {
  let range = self.segments[segment].range
  self.nodes[segment] = {
    ..self.nodes[segment],
    start: ordered_program_point_key(range.start, self.block_order),
    end: ordered_program_point_key(range.end, self.block_order),
  }
}

///|
fn RegisterAllocationIndex::add_segment(
  self : RegisterAllocationIndex,
  segment : Int32,
) -> Unit {
  while self.nodes.length() <= segment {
    self.parent.push(-1)
    self.nodes.push(OccupiedNode(0L, 0L))
  }
  self.refresh_segment(segment)
}

///|
fn allocation_node_priority(segment : Int32) -> UInt32 {
  // Avalanche neighboring identities instead of preserving their bit patterns.
  // Tree shape must stay independent of the ordered endpoints' usual ID order.
  let mut value = (segment + 1).reinterpret_as_uint()
  value = (value ^ (value >> 16)) * 0x85EBCA6B
  value = (value ^ (value >> 13)) * 0xC2B2AE35
  value ^ (value >> 16)
}

///|
fn allocation_node_is_higher(left : Int32, right : Int32) -> Bool {
  let left_priority = allocation_node_priority(left)
  let right_priority = allocation_node_priority(right)
  left_priority > right_priority ||
  (left_priority == right_priority && left < right)
}

///|
fn RegisterAllocationIndex::replace_parent_child(
  self : RegisterAllocationIndex,
  register : Int32,
  parent : Int32,
  old_child : Int32,
  new_child : Int32,
) -> Unit {
  if parent < 0 {
    self.roots[register] = new_child
  } else if self.nodes[parent].left == old_child {
    self.nodes[parent] = { ..self.nodes[parent], left: new_child, }
  } else {
    self.nodes[parent] = { ..self.nodes[parent], right: new_child, }
  }
  if new_child >= 0 {
    self.parent[new_child] = parent
  }
}

///|
fn RegisterAllocationIndex::rotate_left(
  self : RegisterAllocationIndex,
  register : Int32,
  node : Int32,
) -> Unit {
  let child = self.nodes[node].right
  let previous_parent = self.parent[node]
  let middle = self.nodes[child].left
  self.replace_parent_child(register, previous_parent, node, child)
  self.nodes[child] = { ..self.nodes[child], left: node, }
  self.parent[node] = child
  self.nodes[node] = { ..self.nodes[node], right: middle, }
  if middle >= 0 {
    self.parent[middle] = node
  }
}

///|
fn RegisterAllocationIndex::rotate_right(
  self : RegisterAllocationIndex,
  register : Int32,
  node : Int32,
) -> Unit {
  let child = self.nodes[node].left
  let previous_parent = self.parent[node]
  let middle = self.nodes[child].right
  self.replace_parent_child(register, previous_parent, node, child)
  self.nodes[child] = { ..self.nodes[child], right: node, }
  self.parent[node] = child
  self.nodes[node] = { ..self.nodes[node], left: middle, }
  if middle >= 0 {
    self.parent[middle] = node
  }
}

///|
fn RegisterAllocationIndex::insert(
  self : RegisterAllocationIndex,
  typed_slot : Int32,
  segment : Int32,
  parent~ : Int32 = -1,
) -> Unit {
  let register = self.root_slot(typed_slot)
  let owner = self.segment_owner[segment]
  while self.owner_run_count.length() <= owner {
    self.owner_run_count.push(0)
  }
  let { start, end, .. } = self.nodes[segment]
  self.nodes[segment] = OccupiedNode(start, end)
  self.parent[segment] = -1
  if self.roots[register] < 0 {
    self.roots[register] = segment
    self.recent[register] = segment
    self.owner_run_count[owner] = self.owner_run_count[owner] + 1
    return
  }
  // A successful single-segment probe already located the empty child.
  // Multi-segment insertions and evictions change the tree between probes.
  let parent = if parent >= 0 {
    parent
  } else {
    self.search(typed_slot, start).parent
  }
  self.parent[segment] = parent
  self.recent[register] = segment
  let node = self.nodes[parent]
  let (predecessor, successor) = if end < node.start {
    self.nodes[parent] = { ..node, left: segment, }
    (node.previous, parent)
  } else {
    self.nodes[parent] = { ..node, right: segment, }
    (parent, node.next)
  }
  self.nodes[segment] = {
    ..self.nodes[segment],
    previous: predecessor,
    next: successor,
  }
  if predecessor >= 0 {
    self.nodes[predecessor] = { ..self.nodes[predecessor], next: segment, }
  }
  if successor >= 0 {
    self.nodes[successor] = { ..self.nodes[successor], previous: segment, }
  }
  let predecessor_same_owner = predecessor >= 0 &&
    self.segment_owner[predecessor] == owner
  let successor_same_owner = successor >= 0 &&
    self.segment_owner[successor] == owner
  if !predecessor_same_owner && !successor_same_owner {
    self.owner_run_count[owner] = self.owner_run_count[owner] + 1
  }
  if predecessor >= 0 &&
    successor >= 0 &&
    self.segment_owner[predecessor] == self.segment_owner[successor] &&
    self.segment_owner[predecessor] != owner {
    let split_owner = self.segment_owner[predecessor]
    self.owner_run_count[split_owner] = self.owner_run_count[split_owner] + 1
  }
  while self.parent[segment] >= 0 &&
        allocation_node_is_higher(segment, self.parent[segment]) {
    let parent = self.parent[segment]
    if self.nodes[parent].left == segment {
      self.rotate_right(register, parent)
    } else {
      self.rotate_left(register, parent)
    }
  }
}

///|
fn RegisterAllocationIndex::remove(
  self : RegisterAllocationIndex,
  typed_slot : Int32,
  segment : Int32,
) -> Unit {
  let register = self.root_slot(typed_slot)
  let { previous, next, .. } = self.nodes[segment]
  if self.recent[register] == segment {
    self.recent[register] = previous
  }
  let owner = self.segment_owner[segment]
  let previous_same_owner = previous >= 0 &&
    self.segment_owner[previous] == owner
  let next_same_owner = next >= 0 && self.segment_owner[next] == owner
  if !previous_same_owner && !next_same_owner {
    self.owner_run_count[owner] = self.owner_run_count[owner] - 1
  }
  if previous >= 0 &&
    next >= 0 &&
    self.segment_owner[previous] == self.segment_owner[next] &&
    self.segment_owner[previous] != owner {
    let joined_owner = self.segment_owner[previous]
    self.owner_run_count[joined_owner] = self.owner_run_count[joined_owner] - 1
  }
  if previous >= 0 {
    self.nodes[previous] = { ..self.nodes[previous], next, }
  }
  if next >= 0 {
    self.nodes[next] = { ..self.nodes[next], previous, }
  }
  self.nodes[segment] = { ..self.nodes[segment], previous: -1, next: -1, }
  while true {
    let { left, right, .. } = self.nodes[segment]
    if left < 0 && right < 0 {
      break
    }
    if right < 0 || (left >= 0 && allocation_node_is_higher(left, right)) {
      self.rotate_right(register, segment)
    } else {
      self.rotate_left(register, segment)
    }
  }
  self.replace_parent_child(register, self.parent[segment], segment, -1)
  self.parent[segment] = -1
}

///|
// Return the first inclusive range end reaching the point, or -1 at the end.
fn RegisterAllocationIndex::seek(
  self : RegisterAllocationIndex,
  register : Int32,
  point : ProgramPoint,
) -> Int32 {
  self.seek_key(register, ordered_program_point_key(point, self.block_order))
}

///|
fn RegisterAllocationIndex::seek_key(
  self : RegisterAllocationIndex,
  typed_slot : Int32,
  point_key : Int64,
) -> Int32 {
  self.search(typed_slot, point_key).first
}

///|
#valtype
priv struct OccupiedSearch {
  first : Int32
  parent : Int32
}

///|
fn RegisterAllocationIndex::search(
  self : RegisterAllocationIndex,
  typed_slot : Int32,
  point_key : Int64,
) -> OccupiedSearch {
  let register = self.root_slot(typed_slot)
  // Equal-priority bundles often visit nearby program points. Check the
  // last hit and its successor before walking down from the treap root.
  let recent = self.recent[register]
  if recent >= 0 {
    let node = self.nodes[recent]
    if point_key >= node.start {
      if point_key <= node.end {
        return { first: recent, parent: -1, }
      }
      let next = node.next
      if next < 0 {
        return { first: -1, parent: recent, }
      }
      let successor = self.nodes[next]
      if point_key < successor.start {
        // For adjacent nodes, the insertion gap is either the predecessor's
        // empty right link or the successor's empty left link.
        return {
          first: next,
          parent: if node.right < 0 {
            recent
          } else {
            next
          },
        }
      }
      if point_key <= successor.end {
        self.recent[register] = next
        return { first: next, parent: -1, }
      }
    }
  }
  let mut current = self.roots[register]
  let mut candidate = -1
  let mut parent = -1
  while current >= 0 {
    parent = current
    let node = self.nodes[current]
    if node.end >= point_key {
      // Disjoint ranges make a containing node the first possible overlap.
      if node.start <= point_key {
        self.recent[register] = current
        return { first: current, parent: -1, }
      }
      candidate = current
      current = node.left
    } else {
      current = node.right
    }
  }
  { first: candidate, parent, }
}

///|
fn RegisterAllocationIndex::segment_end_before_start(
  self : RegisterAllocationIndex,
  end_segment : Int32,
  start_segment : Int32,
) -> Bool {
  self.nodes[end_segment].end < self.nodes[start_segment].start
}

///|
/// Find the first ordered bundle segment whose end reaches the occupied
/// segment's start. Callers use this only after a short linear prefix, so
/// small bundles retain the cheaper sequential path.
fn RegisterAllocationIndex::first_not_ending_before(
  self : RegisterAllocationIndex,
  segments : Array[Int32],
  from : Int32,
  occupied : Int32,
) -> Int32 {
  let mut low = from
  let mut high = segments.length()
  while low < high {
    let middle = low + (high - low) / 2
    if self.segment_end_before_start(segments[middle], occupied) {
      low = middle + 1
    } else {
      high = middle
    }
  }
  low
}

///|
fn RegisterAllocationIndex::segment_end_before_or_equal(
  self : RegisterAllocationIndex,
  left : Int32,
  right : Int32,
) -> Bool {
  self.nodes[left].end <= self.nodes[right].end
}

///|
fn RegisterAllocationIndex::owner_is_contiguous(
  self : RegisterAllocationIndex,
  owner : Int32,
) -> Bool {
  self.owner_run_count[owner] == 1
}
