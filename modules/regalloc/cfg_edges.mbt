///|
priv struct DenseCfgEdges {
  preds : Array[Array[Int32]]
  succs : Array[Array[Int32]]
}

///|
/// Compute natural-loop membership on the entry-reachable CFG. Multiple
/// latches of one header describe one loop. Unreachable blocks have no heat.
fn DenseCfgEdges::loop_depths(
  self : DenseCfgEdges,
  rpo : Array[Int32],
  rank : Array[Int32],
) -> Array[Int32] {
  let depths = Array::make(rank.length(), 0)
  if !rpo.any(block => self.preds[block].any(pred => rank[pred] >= rank[block])) {
    return depths
  }
  let idom = Array::make(rank.length(), -1)
  idom[0] = 0
  let mut changed = true
  while changed {
    changed = false
    for block in rpo {
      if block == 0 {
        continue
      }
      let mut common = -1
      for pred in self.preds[block] {
        if idom[pred] < 0 {
          continue
        }
        if common < 0 {
          common = pred
          continue
        }
        let mut other = pred
        while common != other {
          if rank[common] > rank[other] {
            common = idom[common]
          } else {
            other = idom[other]
          }
        }
      }
      if common != idom[block] {
        idom[block] = common
        changed = true
      }
    }
  }
  let seen = Array::make(rank.length(), -1)
  let stack : Array[Int32] = []
  for header in rpo {
    // A retreating edge is a backedge only when the header dominates its latch.
    for latch in self.preds[header] {
      if rank[latch] < rank[header] {
        continue
      }
      let mut ancestor = latch
      while rank[ancestor] > rank[header] {
        ancestor = idom[ancestor]
      }
      if ancestor == header {
        stack.push(latch)
      }
    }
    if stack.is_empty() {
      continue
    }
    depths[header] += 1
    seen[header] = header
    while stack.pop() is Some(block) {
      if seen[block] == header {
        continue
      }
      seen[block] = header
      depths[block] += 1
      for pred in self.preds[block] {
        if rank[pred] >= 0 && seen[pred] != header {
          stack.push(pred)
        }
      }
    }
  }
  depths
}
