///|
#derive(Debug)
pub struct CFG {
  size : Int32
  num_blocks : Int32
  successors : Array[Array[Int32]]
  predecessors : Array[Array[Int32]]
  valid : Array[Bool]
}

///|
pub fn CFG::build(func : Function) -> CFG {
  let num_blocks = func.blocks.length()
  let mut max_id = -1
  for block in func.blocks {
    if block.id > max_id {
      max_id = block.id
    }
  }
  let size = max_id + 1
  let successors : Array[Array[Int32]] = []
  let predecessors : Array[Array[Int32]] = []
  let valid : Array[Bool] = []
  for _ in 0..<size {
    successors.push([])
    predecessors.push([])
    valid.push(false)
  }
  for block in func.blocks {
    valid[block.id] = true
  }
  for block in func.blocks {
    if block.terminator is Some(term) {
      for target in term.targets() {
        if target >= 0 && target < size && valid[target] {
          successors[block.id].push(target)
          predecessors[target].push(block.id)
        }
      }
    }
  }
  { size, num_blocks, successors, predecessors, valid, }
}

///|
/// Return successor block IDs in terminator order, including duplicate edges.
pub fn Terminator::targets(self : Terminator) -> Array[Int32] {
  match self {
    Jump(target, _) => [target]
    Branch(_, true_target, _, false_target, _) => [true_target, false_target]
    Brz(_, true_target, false_target) | Brnz(_, true_target, false_target) =>
      [true_target, false_target]
    BrTable(_, targets, default_target) => {
      let out : Array[Int32] = [..targets]
      out.push(default_target)
      out
    }
    Return(_) | Trap(_, _) | TrapExit(_) => []
  }
}

///|
pub fn CFG::is_valid(self : CFG, block_id : Int32) -> Bool {
  block_id >= 0 && block_id < self.size && self.valid[block_id]
}

///|
pub fn CFG::get_successors(self : CFG, block_id : Int32) -> Array[Int32] {
  if self.is_valid(block_id) {
    self.successors[block_id]
  } else {
    []
  }
}

///|
pub fn CFG::get_predecessors(self : CFG, block_id : Int32) -> Array[Int32] {
  if self.is_valid(block_id) {
    self.predecessors[block_id]
  } else {
    []
  }
}

///|
pub fn CFG::is_entry_or_unreachable(self : CFG, block_id : Int32) -> Bool {
  if self.is_valid(block_id) {
    self.predecessors[block_id].length() == 0
  } else {
    true
  }
}

///|
pub fn CFG::is_exit_block(self : CFG, block_id : Int32) -> Bool {
  if self.is_valid(block_id) {
    self.successors[block_id].length() == 0
  } else {
    true
  }
}

///|
/// Depth-first postorder over the reachable CFG, entry block first.
///
/// The depth of this walk is the length of a CFG path, which the input
/// function controls, so it keeps its own stack on the heap. A chain of
/// blocks is ordinary in generated code, and a native recursion turns one
/// into a stack overflow inside the optimizer rather than a diagnosable
/// error (ISS-380, ISS-401).
pub fn CFG::postorder(self : CFG) -> Array[Int32] {
  let visited = Array::make(self.size, false)
  let result : Array[Int32] = []
  if self.size == 0 || !self.valid[0] {
    return result
  }
  // `pending[i]` is the index of the next successor to consider when
  // `stack[i]` comes back to the top. Advancing one successor per visit is
  // what makes this emit the same order as a recursive descent: a block is
  // pushed to `result` only once every successor below it has been.
  let stack = [0]
  let pending = [0]
  visited[0] = true
  while stack.length() > 0 {
    let top = stack.length() - 1
    let block_id = stack[top]
    let successors = self.successors[block_id]
    if pending[top] < successors.length() {
      let succ = successors[pending[top]]
      pending[top] += 1
      if self.is_valid(succ) && !visited[succ] {
        visited[succ] = true
        stack.push(succ)
        pending.push(0)
      }
    } else {
      stack.unsafe_pop() |> ignore
      pending.unsafe_pop() |> ignore
      result.push(block_id)
    }
  }
  result
}

///|
pub fn CFG::reverse_postorder(self : CFG) -> Array[Int32] {
  let po = self.postorder()
  po.rev_in_place()
  po
}

///|
pub fn CFG::compute_dominators(self : CFG) -> Array[Int32] {
  let idom = Array::make(self.size, -1)
  if self.size == 0 || !self.valid[0] {
    return idom
  }
  idom[0] = 0
  let rpo = self.reverse_postorder()
  let rpo_num = Array::make(self.size, -1)
  for i, block_id in rpo {
    rpo_num[block_id] = i
  }
  let mut changed = true
  while changed {
    changed = false
    for block_id in rpo {
      if block_id == 0 {
        continue
      }
      let mut new_idom = -1
      for pred in self.predecessors[block_id] {
        if idom[pred] != -1 {
          if new_idom == -1 {
            new_idom = pred
          } else {
            new_idom = intersect_dominators(idom, rpo_num, new_idom, pred)
          }
        }
      }
      if new_idom != -1 && idom[block_id] != new_idom {
        idom[block_id] = new_idom
        changed = true
      }
    }
  }
  idom
}

///|
fn intersect_dominators(
  idom : Array[Int32],
  rpo_num : Array[Int32],
  b1_init : Int32,
  b2_init : Int32,
) -> Int32 {
  let mut b1 = b1_init
  let mut b2 = b2_init
  while b1 != b2 {
    while rpo_num[b1] > rpo_num[b2] {
      b1 = idom[b1]
    }
    while rpo_num[b2] > rpo_num[b1] {
      b2 = idom[b2]
    }
  }
  b1
}

///|
pub fn CFG::dominates(self : CFG, a : Int32, b : Int32) -> Bool {
  self.compute_dominance().dominates(a, b)
}

///|
/// Dominator facts for one CFG snapshot; rebuild after changing successors.
pub struct Dominance {
  idom : Array[Int32]
  priv preorder : Array[Int32]
  priv subtree_end : Array[Int32]
}

///|
pub fn CFG::compute_dominance(self : CFG) -> Dominance {
  let (dominance, _) = self.compute_dominance_and_tree()
  dominance
}

///|
/// Compute dominance intervals and their ordered child lists together.
/// The child lists are a separate snapshot; mutating them does not change
/// dominance queries or the immediate-dominator table.
pub fn CFG::compute_dominance_and_tree(
  self : CFG,
) -> (Dominance, Array[Array[Int32]]) {
  let idom = self.compute_dominators()
  let tree = build_dominator_tree(idom)
  let preorder = Array::make(idom.length(), -1)
  let subtree_end = Array::make(idom.length(), -1)
  let mut next = 0
  if self.is_valid(0) {
    visit_dominator_tree(
      tree,
      0,
      fn(block_id) {
        preorder[block_id] = next
        next = next + 1
        (block_id, true)
      },
      fn(block_id) { subtree_end[block_id] = next },
    )
  }
  ({ idom, preorder, subtree_end, }, tree)
}

///|
pub fn Dominance::dominates(self : Dominance, a : Int32, b : Int32) -> Bool {
  if a == b {
    return true
  }
  if a < 0 ||
    a >= self.preorder.length() ||
    b < 0 ||
    b >= self.preorder.length() {
    return false
  }
  let a_preorder = self.preorder[a]
  let b_preorder = self.preorder[b]
  a_preorder >= 0 &&
  b_preorder >= a_preorder &&
  b_preorder < self.subtree_end[a]
}

///|
/// Build ordered child lists from an immediate-dominator table.
pub fn build_dominator_tree(idom : Array[Int32]) -> Array[Array[Int32]] {
  let children : Array[Array[Int32]] = []
  for _ in 0..<idom.length() {
    children.push([])
  }
  for i, parent in idom {
    if parent >= 0 && parent != i {
      children[parent].push(i)
    }
  }
  children
}

///|
/// One step of an explicit dominator-tree walk: `Enter` visits a node and
/// schedules its children, `Exit` carries the scope state that node
/// introduced so it can be unwound once the subtree below it is finished.
priv enum DomWalkEvent[Scope] {
  Enter(Int32)
  Exit(Scope)
}

///|
/// Walk the dominator tree below `root` in the order a recursive pre-order
/// descent would, without spending native stack on the depth of the tree.
///
/// `enter` visits a node and returns the scope state that node introduced
/// together with whether to descend into its children; `exit` receives that
/// state once the node's whole subtree is done. Scoped passes bind on the way
/// down and restore on the way up, so the two run in exactly the nesting a
/// recursion gave them.
///
/// This exists so that stack safety is settled once rather than per pass.
/// Every dominator-tree pass here used to hand-roll its own descent, which
/// meant "does this survive a deep function?" got answered independently at
/// each site — and answered wrong at all but one of them (ISS-401).
pub fn[Scope] visit_dominator_tree(
  domtree : Array[Array[Int32]],
  root : Int32,
  enter : (Int32) -> (Scope, Bool),
  exit : (Scope) -> Unit,
) -> Unit {
  let events : Array[DomWalkEvent[Scope]] = [Enter(root)]
  while events.pop() is Some(event) {
    match event {
      Exit(scope) => exit(scope)
      Enter(block_id) => {
        let (scope, descend) = enter(block_id)
        // Pushed before the children so it pops after all of them.
        events.push(Exit(scope))
        if descend && block_id >= 0 && block_id < domtree.length() {
          // Reversed: the stack is LIFO, so this pops the children back out
          // in the order the recursive descent took them.
          let children = domtree[block_id]
          for index = children.length() - 1; index >= 0; index = index - 1 {
            events.push(Enter(children[index]))
          }
        }
      }
    }
  }
}

///|
pub fn CFG::find_back_edges(self : CFG) -> Array[(Int32, Int32)] {
  self.back_edges_with_dominance(self.compute_dominance())
}

///|
fn CFG::back_edges_with_dominance(
  self : CFG,
  dominance : Dominance,
) -> Array[(Int32, Int32)] {
  let back_edges : Array[(Int32, Int32)] = []
  for block_id in 0..<self.size {
    if !self.valid[block_id] {
      continue
    }
    for succ in self.successors[block_id] {
      if dominance.dominates(succ, block_id) {
        back_edges.push((block_id, succ))
      }
    }
  }
  back_edges
}

///|
#derive(Debug)
pub struct Loop {
  header : Int32
  blocks : Array[Int32]
  back_edges : Array[(Int32, Int32)]
}

///|
pub fn CFG::find_loops(self : CFG) -> Array[Loop] {
  self.analyze_loops().1
}

///|
/// Discover natural loops and return the dominance used to discover them.
/// Both results describe the same CFG snapshot.
pub fn CFG::analyze_loops(self : CFG) -> (Dominance, Array[Loop]) {
  let dominance = self.compute_dominance()
  (dominance, self.loops_with_dominance(dominance))
}

///|
/// Reuse dominance computed for this CFG snapshot.
pub fn CFG::loops_with_dominance(
  self : CFG,
  dominance : Dominance,
) -> Array[Loop] {
  let loops : Array[Loop] = []
  let back_edges = self.back_edges_with_dominance(dominance)
  // Preserve back-edge discovery order in the public loop array.
  let grouped : Map[Int32, Array[(Int32, Int32)]] = Map([])
  for (_, header) as edge in back_edges {
    match grouped.get(header) {
      Some(edges) => edges.push(edge)
      None => grouped.set(header, [edge])
    }
  }
  grouped.each(fn(header, edges) {
    loops.push({
      header,
      blocks: self.find_loop_body(header, edges),
      back_edges: edges,
    })
  })
  loops
}

///|
fn CFG::find_loop_body(
  self : CFG,
  header : Int32,
  back_edges : Array[(Int32, Int32)],
) -> Array[Int32] {
  // Preserve the header-first reverse-CFG discovery order.
  let body : Map[Int32, Bool] = Map([])
  body.set(header, true)
  let worklist : Array[Int32] = []
  for (source, _) in back_edges {
    if source != header {
      worklist.push(source)
      body.set(source, true)
    }
  }
  while worklist.length() > 0 {
    let block = worklist.pop().unwrap()
    for pred in self.predecessors[block] {
      if !body.get(pred).unwrap_or(false) {
        body.set(pred, true)
        worklist.push(pred)
      }
    }
  }
  let result : Array[Int32] = []
  body.each(fn(block_id, _) { result.push(block_id) })
  result
}

///|
pub fn Loop::contains(self : Loop, block_id : Int32) -> Bool {
  self.blocks.contains(block_id)
}

///|
pub fn CFG::get_loop_preheader(self : CFG, loop_ : Loop) -> Int32? {
  let mut preheader : Int32? = None
  for pred in self.predecessors[loop_.header] {
    if !loop_.contains(pred) {
      match preheader {
        Some(_) => return None
        None => preheader = Some(pred)
      }
    }
  }
  preheader
}

///|
pub fn CFG::to_dot(self : CFG, func_name : String) -> String {
  let mut result = "digraph \{func_name} {\n"
  result = result + "  node [shape=box];\n"
  for block_id in 0..<self.size {
    if !self.valid[block_id] {
      continue
    }
    for succ in self.successors[block_id] {
      result = result + "  block\{block_id} -> block\{succ};\n"
    }
  }
  result + "}\n"
}
