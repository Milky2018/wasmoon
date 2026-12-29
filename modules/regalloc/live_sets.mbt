///|
priv struct LivenessWorklist {
  queue : Array[Int32]
  in_worklist : Array[Bool]
}

///|
fn LivenessWorklist::LivenessWorklist(size : Int32) -> LivenessWorklist {
  { queue: Array(capacity=size), in_worklist: Array::make(size, false), }
}

///|
fn LivenessWorklist::push(self : LivenessWorklist, block_id : Int32) -> Unit {
  if block_id >= 0 &&
    block_id < self.in_worklist.length() &&
    !self.in_worklist[block_id] {
    self.queue.push(block_id)
    self.in_worklist[block_id] = true
  }
}

///|
fn LivenessWorklist::pop(self : LivenessWorklist) -> Int32? {
  match self.queue.pop() {
    Some(id) => {
      self.in_worklist[id] = false
      Some(id)
    }
    None => None
  }
}

///|
fn propagate_live_sets(
  rpo : Array[Int32],
  cfg : DenseCfgEdges,
  block_defs : Array[SparseVRegSet],
  live_in : Array[SparseVRegSet],
) -> Array[SparseVRegSet] {
  let width = match live_in.get(0) {
    Some(Dense(words)) => Some(words.length())
    _ => None
  }
  let live_out = new_liveness_sets(rpo.length(), width)
  // The worklist pops in postorder, so forward edges see their successor's
  // final live-in set on the first pass through an acyclic region.
  let worklist = LivenessWorklist(rpo.length())
  for block in rpo {
    if !cfg.succs[block].is_empty() {
      worklist.push(block)
    }
  }
  while worklist.pop() is Some(block_idx) {
    let successors = cfg.succs[block_idx]
    if successors is [succ] {
      // With a single exit the successor's live-in set is exactly live-out.
      // Read it directly on every visit, including backedge updates.
      live_out[block_idx] = live_in[succ]
    } else {
      let mut changed = false
      for succ in successors {
        if live_out[block_idx].union_with(live_in[succ]) {
          changed = true
        }
      }
      if !changed {
        continue
      }
    }
    if live_in[block_idx].union_without(
        live_out[block_idx],
        block_defs[block_idx],
      ) {
      // Predecessors depend only on this block's live-in set. New live-out
      // values killed by its definitions do not need another propagation.
      for pred in cfg.preds[block_idx] {
        worklist.push(pred)
      }
    }
  }
  live_out
}
