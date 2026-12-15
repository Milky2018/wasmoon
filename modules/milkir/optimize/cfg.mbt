// ============ Constant Block Parameter Elimination ============

///|
/// Abstract value for block parameters during constant-phi analysis
#derive(Eq)
priv enum PhiAbstractValue {
  None
  One(Int32)
  Many
}

///|
fn PhiAbstractValue::join(
  self : PhiAbstractValue,
  other : PhiAbstractValue,
) -> PhiAbstractValue {
  match (self, other) {
    (None, v) => v
    (v, None) => v
    (Many, _) => Many
    (_, Many) => Many
    (One(v1), One(v2)) => if v1 == v2 { One(v1) } else { Many }
  }
}

///|

///|
fn build_value_array(
  func : @milkir.Function,
  value_count : Int32,
) -> Array[@milkir.Value?] {
  let values : Array[@milkir.Value?] = Array::make(value_count, None)
  for (v, _) in func.params {
    if v.id >= 0 && v.id < value_count {
      values[v.id] = Some(v)
    }
  }
  for block in func.blocks {
    for (v, _) in block.params {
      if v.id >= 0 && v.id < value_count {
        values[v.id] = Some(v)
      }
    }
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      for result in inst.results {
        if result.id >= 0 && result.id < value_count {
          values[result.id] = Some(result)
        }
      }
    }
  }
  values
}

///|
fn build_block_index_array(func : @milkir.Function) -> Array[Int32] {
  let block_count = func.next_block_id
  let block_idx : Array[Int32] = Array::make(block_count, -1)
  for i, block in func.blocks {
    if block.id >= 0 && block.id < block_count {
      block_idx[block.id] = i
    }
  }
  block_idx
}

///|
fn compress_replace_array(replace_ids : Array[Int32]) -> Unit {
  let count = replace_ids.length()
  for key in 0..<count {
    if replace_ids[key] < 0 {
      continue
    }
    let mut current = key
    let path : Array[Int32] = []
    let mut steps = 0
    while steps < 1024 {
      path.push(current)
      if current < 0 || current >= count {
        break
      }
      let next = replace_ids[current]
      if next < 0 || next == current {
        break
      }
      current = next
      steps = steps + 1
    }
    for visited in path {
      if visited >= 0 && visited < count {
        replace_ids[visited] = current
      }
    }
  }
}

///|
fn append_block_argument_pairs(
  pairs : Array[(Int32, Int32)],
  target : Int32,
  arguments : Array[@milkir.Value],
  func : @milkir.Function,
  block_idx : Array[Int32],
) -> Unit {
  if target < 0 || target >= block_idx.length() || block_idx[target] < 0 {
    return
  }
  let target_block = func.blocks[block_idx[target]]
  let count = target_block.params.length().min(arguments.length())
  for i in 0..<count {
    pairs.push((target_block.params[i].0.id, arguments[i].id))
  }
}

///|
fn collect_block_argument_pairs(
  func : @milkir.Function,
  block_idx : Array[Int32],
) -> Array[(Int32, Int32)] {
  let pairs : Array[(Int32, Int32)] = []
  for block in func.blocks {
    match block.terminator {
      Some(Jump(target, arguments)) =>
        append_block_argument_pairs(pairs, target, arguments, func, block_idx)
      Some(Branch(_, true_target, true_args, false_target, false_args)) => {
        append_block_argument_pairs(
          pairs, true_target, true_args, func, block_idx,
        )
        append_block_argument_pairs(
          pairs, false_target, false_args, func, block_idx,
        )
      }
      _ => ()
    }
  }
  pairs
}

///|
fn retained_block_arguments(
  target : Int32,
  arguments : Array[@milkir.Value],
  block_idx : Array[Int32],
  params_to_keep : Array[Array[Int32]],
) -> Array[@milkir.Value]? {
  if target < 0 || target >= block_idx.length() {
    return None
  }
  let target_index = block_idx[target]
  if target_index < 0 || target_index >= params_to_keep.length() {
    return None
  }
  let keep = params_to_keep[target_index]
  if keep.length() == arguments.length() {
    return None
  }
  let retained : Array[@milkir.Value] = []
  for index in keep {
    if index < arguments.length() {
      retained.push(arguments[index])
    }
  }
  Some(retained)
}

///|
/// Commit parameter removal and rewrite the corresponding incoming arguments
/// through the same checked mutation APIs in both phi-elimination passes.
fn retain_block_parameters(
  func : @milkir.Function,
  block_idx : Array[Int32],
  params_to_keep : Array[Array[Int32]],
  result : OptResult,
) -> Unit {
  for block in func.blocks {
    let block_i = if block.id >= 0 && block.id < block_idx.length() {
      block_idx[block.id]
    } else {
      -1
    }
    if block_i < 0 || block_i >= params_to_keep.length() {
      continue
    }
    let keep = params_to_keep[block_i]
    if keep.length() != block.params.length() {
      func.retain_block_params(block, keep)
      result.mark_changed()
    }
  }
  for block in func.blocks {
    match block.terminator {
      Some(Jump(target, arguments)) =>
        if retained_block_arguments(
            target, arguments, block_idx, params_to_keep,
          )
          is Some(retained) {
          block.set_terminator(
            Jump(target, retained),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      Some(Branch(cond, true_target, true_args, false_target, false_args)) => {
        let retained_true = retained_block_arguments(
          true_target, true_args, block_idx, params_to_keep,
        )
        let retained_false = retained_block_arguments(
          false_target, false_args, block_idx, params_to_keep,
        )
        if retained_true is Some(_) || retained_false is Some(_) {
          block.set_terminator(
            Branch(
              cond,
              true_target,
              retained_true.unwrap_or(true_args),
              false_target,
              retained_false.unwrap_or(false_args),
            ),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      _ => ()
    }
  }
}

///|
/// Constant Block Parameter Elimination
/// Removes block parameters that always take the same value across all incoming edges.
/// This mirrors Cranelift's constant-phi removal, but operates on IR block params.
fn eliminate_constant_block_params(func : @milkir.Function) -> OptResult {
  eliminate_constant_block_params_with_analysis(func, None)
}

///|
fn eliminate_constant_block_params_with_analysis(
  func : @milkir.Function,
  known : FunctionAnalysis?,
) -> OptResult {
  let result = OptResult()
  if func.blocks.length() <= 1 {
    return result
  }
  let body = func.blocks[1:]
  if !body.any(block => !block.params.is_empty()) {
    return result
  }
  let block_idx = match known {
    Some(analysis) => analysis.block_idx
    None => build_block_index_array(func)
  }
  let value_count = func.next_value_id
  let state : Array[PhiAbstractValue?] = Array::make(value_count, None)
  for block in body {
    for (v, _) in block.params {
      if v.id >= 0 && v.id < value_count {
        state[v.id] = Some(None)
      }
    }
  }
  // Precompute jump-argument -> target-formal propagation pairs once.
  // This mirrors Cranelift's block-summary approach and avoids repeated
  // block/edge lookup work in each solver iteration.
  let propagation_pairs : Array[(Int32, Int32)] = []
  for (formal_id, actual_id) in collect_block_argument_pairs(func, block_idx) {
    if formal_id >= 0 && formal_id < value_count && state[formal_id] is Some(_) {
      propagation_pairs.push((formal_id, actual_id))
    }
  }
  if propagation_pairs.length() == 0 {
    return result
  }
  // Event-driven solver:
  // - process each propagation pair once
  // - when a formal changes, only reprocess pairs that depend on it
  // This avoids repeatedly scanning all edges until fixed-point.
  let dependent_pairs : Array[Array[Int32]?] = Array::make(value_count, None)
  for pair_idx, pair in propagation_pairs {
    let (_, actual_id) = pair
    if actual_id >= 0 && actual_id < value_count && state[actual_id] is Some(_) {
      let deps = dependent_pairs[actual_id].unwrap_or([])
      deps.push(pair_idx)
      dependent_pairs[actual_id] = Some(deps)
    }
  }
  let queue : Array[Int32] = []
  let in_queue : Array[Bool] = Array::make(propagation_pairs.length(), false)
  for pair_idx, _ in propagation_pairs {
    queue.push(pair_idx)
    in_queue[pair_idx] = true
  }
  let mut queue_head = 0
  let mut steps = 0
  let max_steps = propagation_pairs.length() * 16 + 1024
  while queue_head < queue.length() && steps < max_steps {
    let pair_idx = queue[queue_head]
    queue_head = queue_head + 1
    in_queue[pair_idx] = false
    steps = steps + 1
    let (formal_id, actual_id) = propagation_pairs[pair_idx]
    if formal_id < 0 || formal_id >= value_count {
      continue
    }
    let old_absval = state[formal_id].unwrap_or(None)
    if old_absval is Many {
      continue
    }
    let actual_absval = if actual_id >= 0 && actual_id < value_count {
      match state[actual_id] {
        Some(absval) => absval
        None => One(actual_id)
      }
    } else {
      One(actual_id)
    }
    let new_absval = old_absval.join(actual_absval)
    if new_absval != old_absval {
      state[formal_id] = Some(new_absval)
      if dependent_pairs[formal_id] is Some(deps) {
        for dep_idx in deps {
          if dep_idx >= 0 && dep_idx < in_queue.length() && !in_queue[dep_idx] {
            queue.push(dep_idx)
            in_queue[dep_idx] = true
          }
        }
      }
    }
  }
  // A varying SSA phi is still one identity on an edge. Propagating its
  // abstract Many state must not prevent removing an alias with identical incoming identities.
  let identical_sources = Array::make(value_count, -1)
  for (formal, actual) in propagation_pairs {
    let previous = identical_sources[formal]
    identical_sources[formal] = if previous == -1 || previous == actual {
      actual
    } else {
      -2
    }
  }
  let reachable = Array::make(func.next_block_id, false)
  let loop_exits = Array::make(func.next_block_id, false)
  if propagation_pairs.any(pair => {
      state[pair.0] is Some(Many) && identical_sources[pair.0] >= 0
    }) {
    let analysis = known.unwrap_or_else(() => FunctionAnalysis::build(func))
    let cfg = analysis.cfg
    for block in cfg.reverse_postorder() {
      reachable[block] = true
    }
    // Guarded LICM and loop cloning use explicit exit arguments for varying
    // live-outs. Preserve LCSSA when simplifying aliases within a loop body.
    // A block can belong to nested loops. Stamp membership for each exit scan.
    let loop_membership = FixedArray::make(func.next_block_id, -1)
    for loop_index, loop_ in analysis.natural_loops() {
      for block in loop_.blocks {
        loop_membership[block] = loop_index
      }
      for block in loop_.blocks {
        for target in cfg.get_successors(block) {
          if loop_membership[target] != loop_index {
            loop_exits[target] = true
          }
        }
      }
    }
  }
  let params_to_keep : Array[Array[Int32]] = []
  let replace_ids : Array[Int32] = Array::make(value_count, -1)
  let mut will_change = false
  for block in func.blocks {
    let keep : Array[Int32] = []
    for i, param in block.params {
      let (v, _) = param
      if v.id >= 0 && v.id < value_count {
        match state[v.id] {
          Some(One(replacement_id)) => {
            replace_ids[v.id] = replacement_id
            will_change = true
          }
          Some(Many) if reachable[block.id] &&
            !loop_exits[block.id] &&
            identical_sources[v.id] >= 0 &&
            identical_sources[v.id] != v.id => {
            replace_ids[v.id] = identical_sources[v.id]
            will_change = true
          }
          _ => keep.push(i)
        }
      } else {
        keep.push(i)
      }
    }
    params_to_keep.push(keep)
  }
  if !will_change {
    return result
  }
  compress_replace_array(replace_ids)
  retain_block_parameters(func, block_idx, params_to_keep, result)
  let replace_values : Array[@milkir.Value?] = Array::make(value_count, None)
  let values = build_value_array(func, value_count)
  for from_id, to_id in replace_ids {
    if to_id >= 0 && to_id < value_count && values[to_id] is Some(replacement) {
      replace_values[from_id] = Some(replacement)
    }
  }
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      let mut changed_inst = false
      for i, op in inst.operands {
        if op.id >= 0 && op.id < value_count {
          if replace_values[op.id] is Some(replacement) &&
            replacement.id != op.id {
            inst.operands[i] = replacement
            changed_inst = true
          }
        }
      }
      if changed_inst {
        result.mark_changed()
      }
    }
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, fn(value) {
        if value.id >= 0 && value.id < value_count {
          replace_values[value.id].unwrap_or(value)
        } else {
          value
        }
      })
      is Some(updated) {
      block.set_terminator(updated, metadata=block.terminator_metadata())
      result.mark_changed()
    }
  }
  result
}

// ============ Dead Block Parameter Elimination ============

///|
/// Dead Block Parameter Elimination
/// Removes block parameters that are never used
/// This is crucial for eliminating unused locals that get SSA-converted to block params
fn eliminate_dead_block_params(
  func : @milkir.Function,
  analysis~ : FunctionAnalysis? = None,
) -> OptResult {
  let result = OptResult()

  if !func.blocks.any(block => !block.params.is_empty()) {
    return result
  }
  // Build use counts for values in each block
  // A block parameter is "used" if it's referenced in instructions or passed to another used param
  let block_idx = match analysis {
    Some(known) => known.block_idx
    None => build_block_index_array(func)
  }
  let used_params = compute_used_block_params(func, block_idx)
  if !func.blocks.any(block => {
      block.params.any(param => !used_params[param.0.id])
    }) {
    return result
  }
  let params_to_keep = func.blocks.map(block => {
    let keep : Array[Int32] = []
    for i, (v, _) in block.params {
      if used_params[v.id] {
        keep.push(i)
      }
    }
    keep
  })
  retain_block_parameters(func, block_idx, params_to_keep, result)
  result
}

///|
/// Compute which block parameters are actually used
/// Uses iterative dataflow analysis
fn compute_used_block_params(
  func : @milkir.Function,
  block_idx : Array[Int32],
) -> Array[Bool] {
  let value_count = func.next_value_id
  if value_count <= 0 {
    return []
  }
  let used = Array::make(value_count, false)
  // Initialize: all function parameters are used (they come from caller)
  for (v, _) in func.params {
    if v.id >= 0 && v.id < value_count {
      used[v.id] = true
    }
  }

  // First pass: mark values used directly in instructions
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      for op in inst.operands {
        if op.id >= 0 && op.id < value_count {
          used[op.id] = true
        }
      }
    }
    // Also count uses in terminators (excluding jump args; handled by dataflow)
    if block.terminator is Some(term) {
      match term {
        Jump(_, _) => ()
        Brz(cond, _, _) | Brnz(cond, _, _) =>
          if cond.id >= 0 && cond.id < value_count {
            used[cond.id] = true
          }
        Branch(cond, _, _, _, _) =>
          if cond.id >= 0 && cond.id < value_count {
            used[cond.id] = true
          }
        // Edge arguments are propagated only when the corresponding target
        // parameter is live, just like Jump arguments.
        BrTable(index, _, _) =>
          if index.id >= 0 && index.id < value_count {
            used[index.id] = true
          }
        Return(args) =>
          for v in args {
            if v.id >= 0 && v.id < value_count {
              used[v.id] = true
            }
          }
        Trap(_, _) | TrapExit(_) => ()
      }
    }
  }

  // Worklist propagation: if a block parameter is used, propagate that mark to
  // incoming jump arguments for the corresponding edge position.
  // Only block parameters have incoming propagation edges.
  let worklist : Array[Int32] = []
  let mut all_used = true
  for block in func.blocks {
    for (param, _) in block.params {
      if used[param.id] {
        worklist.push(param.id)
      } else {
        all_used = false
      }
    }
  }
  if all_used {
    return used
  }
  let propagation_edges : Array[Array[Int32]?] = Array::make(value_count, None)
  for (formal_id, actual_id) in collect_block_argument_pairs(func, block_idx) {
    if formal_id >= 0 && formal_id < value_count {
      match propagation_edges[formal_id] {
        Some(edges) => edges.push(actual_id)
        None => propagation_edges[formal_id] = Some([actual_id])
      }
    }
  }

  while worklist.length() > 0 {
    let value_id = worklist.pop().unwrap()
    if value_id < 0 || value_id >= value_count {
      continue
    }
    if propagation_edges[value_id] is Some(edges) {
      for arg_id in edges {
        if arg_id >= 0 && arg_id < value_count && !used[arg_id] {
          used[arg_id] = true
          if propagation_edges[arg_id] is Some(_) {
            worklist.push(arg_id)
          }
        }
      }
    }
  }
  used
}

// ============ Branch Simplification ============

///|
/// Branch Simplification
/// Simplifies conditional branches when the condition is a known constant
fn simplify_branches(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  for block in func.blocks {
    let jump : @milkir.Terminator = match block.terminator {
      Some(Brz(cond, yes, no) | Brnz(cond, yes, no) as branch) => {
        guard constant_branch_value(func, cond) is Some(taken) else { continue }
        Jump(if taken == (branch is Brnz(_, _, _)) { yes } else { no }, [])
      }
      Some(Branch(cond, yes, yes_args, no, no_args)) => {
        guard constant_branch_value(func, cond) is Some(taken) else { continue }
        if taken {
          Jump(yes, yes_args)
        } else {
          Jump(no, no_args)
        }
      }
      Some(BrTable(index, targets, default_)) => {
        guard index.ty == I32 &&
          func.defining_inst(index) is Some(inst) &&
          inst.opcode is Scalar(IntConst(bits)) else {
          continue
        }
        Jump(targets.get(bits.to_int()).unwrap_or(default_), [])
      }
      _ => continue
    }
    block.set_terminator(jump, metadata=block.terminator_metadata())
    result.mark_changed()
  }
  result
}

// ============ Unreachable Code Elimination ============

///|
/// Unreachable Code Elimination
/// Removes blocks that cannot be reached from the entry block
fn eliminate_unreachable_code(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  if func.blocks.length() == 0 ||
    (func.blocks.length() == 1 && func.blocks[0].id == 0) {
    return result
  }
  let block_idx = build_block_index_array(func)
  let reachable = Array::make(func.next_block_id, false)
  let worklist : Array[Int32] = []
  if block_idx.length() > 0 && block_idx[0] >= 0 {
    reachable[0] = true
    worklist.push(0)
  }
  while worklist.length() > 0 {
    let block_id = worklist.pop().unwrap()
    let block = func.blocks[block_idx[block_id]]
    if block.terminator is Some(term) {
      for succ in term.targets() {
        if succ >= 0 &&
          succ < block_idx.length() &&
          block_idx[succ] >= 0 &&
          !reachable[succ] {
          reachable[succ] = true
          worklist.push(succ)
        }
      }
    }
  }
  let old_block_count = func.blocks.length()
  func.retain_blocks(fn(block) {
    block.id >= 0 && block.id < reachable.length() && reachable[block.id]
  })
  if func.blocks.length() != old_block_count {
    result.mark_changed()
  }
  result
}

// ============ Basic Block Merging ============

///|
/// Basic Block Merging
/// Merges a block with its unique predecessor if the predecessor has only one successor
fn merge_blocks(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  if func.blocks.length() <= 1 {
    return result
  }
  let block_idx = build_block_index_array(func)
  let pred_count = Array::make(func.next_block_id, 0)
  for block in func.blocks {
    if block.terminator is Some(term) {
      for target in term.targets() {
        if target >= 0 && target < pred_count.length() {
          pred_count[target] = pred_count[target] + 1
        }
      }
    }
  }

  // Absorb complete straight-line chains while indices still refer to the
  // original array, then compact the array once.
  let removed = Array::make(func.next_block_id, false)
  for block in func.blocks {
    if block.id < 0 || block.id >= removed.length() || removed[block.id] {
      continue
    }
    let mut done = false
    while !done {
      match block.terminator {
        Some(Jump(target, args)) => {
          if args.length() != 0 ||
            target <= 0 ||
            target >= block_idx.length() ||
            block_idx[target] < 0 ||
            removed[target] ||
            pred_count[target] != 1 {
            done = true
            continue
          }
          let successor = func.blocks[block_idx[target]]
          if successor.id == block.id {
            done = true
            continue
          }
          for inst_id in successor.instruction_ids() {
            block.append_inst(func.instruction_by_id(inst_id).unwrap())
          }
          successor.clear_instructions_for_move()
          block.set_terminator(
            successor.terminator.unwrap(),
            metadata=successor.terminator_metadata(),
          )
          removed[target] = true
          result.mark_changed()
        }
        _ => done = true
      }
    }
  }
  if result.changed {
    func.retain_blocks(fn(block) {
      block.id < 0 || block.id >= removed.length() || !removed[block.id]
    })
  }
  result
}

// ============ Jump Threading ============

///|
fn block_arg_arrays_equal(
  lhs : Array[@milkir.Value],
  rhs : Array[@milkir.Value],
) -> Bool {
  if lhs.length() != rhs.length() {
    return false
  }
  for i in 0..<lhs.length() {
    if lhs[i].id != rhs[i].id {
      return false
    }
  }
  true
}

///|
fn rewrite_jump_args_through_block(
  block_params : Array[(@milkir.Value, @milkir.Type)],
  incoming_args : Array[@milkir.Value],
  outgoing_args : Array[@milkir.Value],
) -> Array[@milkir.Value]? {
  if block_params.length() != incoming_args.length() {
    return None
  }
  if block_params.is_empty() || outgoing_args.is_empty() {
    return Some(outgoing_args)
  }
  let rewritten : Array[@milkir.Value] = Array::makei(outgoing_args.length(), i => {
    let arg = outgoing_args[i]
    let mut mapped = arg
    for param_idx, pair in block_params {
      if pair.0.id == arg.id {
        mapped = incoming_args[param_idx]
        break
      }
    }
    mapped
  })
  Some(rewritten)
}

///|
fn resolve_jump_target_with_args(
  target : Int32,
  args : Array[@milkir.Value],
  func : @milkir.Function,
  block_idx : Array[Int32],
  empty_jump_targets : Array[Int32],
  forward_only_params : Array[Bool],
  visited_stamp : Array[Int32],
  visit_epoch : Ref[Int32],
  empty_path : Array[Int32],
) -> (Int32, Array[@milkir.Value]) {
  if target < 0 || target >= block_idx.length() || block_idx[target] < 0 {
    return (target, args)
  }
  if args.length() == 0 && empty_jump_targets[target] >= 0 {
    return (empty_jump_targets[target], [])
  }
  let first_block = func.blocks[block_idx[target]]
  if first_block.instruction_ids().length() != 0 {
    if args.length() == 0 {
      empty_jump_targets[target] = target
    }
    return (target, args)
  }
  let stamp = visit_epoch.val + 1
  visit_epoch.val = stamp
  empty_path.clear()
  let mut current_target = target
  let mut current_args = args
  let mut cacheable = args.length() == 0
  let mut cyclic = false
  let mut conditional_steps = 0
  let mut done = false
  while !done {
    if cacheable &&
      current_target >= 0 &&
      current_target < empty_jump_targets.length() &&
      empty_jump_targets[current_target] >= 0 {
      current_target = empty_jump_targets[current_target]
      done = true
      continue
    }
    if current_target < 0 ||
      current_target >= block_idx.length() ||
      block_idx[current_target] < 0 {
      break
    }
    if visited_stamp[current_target] == stamp {
      cyclic = true
      break
    }
    visited_stamp[current_target] = stamp
    let block = func.blocks[block_idx[current_target]]
    if block.instruction_ids().length() != 0 {
      break
    }
    if block.params.length() != 0 && !forward_only_params[current_target] {
      break
    }
    if conditional_steps < 8 &&
      thread_constant_branch(func, block, current_args)
      is Some((next_target, next_args)) {
      conditional_steps += 1
      cacheable = false
      empty_path.clear()
      current_target = next_target
      current_args = next_args
      continue
    }
    match block.terminator {
      Some(Jump(next_target, next_args)) =>
        match
          rewrite_jump_args_through_block(block.params, current_args, next_args) {
          Some(rewritten_args) => {
            if cacheable &&
              block.params.length() == 0 &&
              current_args.length() == 0 &&
              next_args.length() == 0 {
              empty_path.push(current_target)
            } else {
              cacheable = false
              empty_path.clear()
            }
            current_target = next_target
            current_args = rewritten_args
          }
          None => done = true
        }
      _ => done = true
    }
  }
  if cacheable && !cyclic && current_args.length() == 0 {
    for path_target in empty_path {
      if path_target >= 0 && path_target < empty_jump_targets.length() {
        empty_jump_targets[path_target] = current_target
      }
    }
  }
  (current_target, current_args)
}

///|
/// Jump Threading
/// Bypasses blocks that only contain an unconditional jump
fn thread_jumps(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  if func.blocks.length() <= 1 {
    return result
  }
  let mut has_empty_block = false
  let mut has_empty_param_block = false
  for block in func.blocks {
    if block.instruction_count() == 0 {
      has_empty_block = true
      if !block.params.is_empty() {
        has_empty_param_block = true
      }
    }
  }
  if !has_empty_block {
    return result
  }
  let block_idx = build_block_index_array(func)
  // Only empty dispatch blocks can forward parameters to a successor.
  let use_counts = if has_empty_param_block {
    compute_use_counts(func)
  } else {
    []
  }
  let forward_only_params = Array::make(func.next_block_id, false)
  if has_empty_param_block {
    for block in func.blocks {
      if block.instruction_count() != 0 ||
        block.params.is_empty() ||
        block.id < 0 ||
        block.id >= forward_only_params.length() {
        continue
      }
      let outgoing_args = match block.terminator {
        Some(Jump(_, args)) => Some(args)
        Some(Branch(condition, _, yes, _, no)) => Some([condition] + yes + no)
        Some(Brz(condition, _, _) | Brnz(condition, _, _)) => Some([condition])
        _ => None
      }
      if outgoing_args is Some(outgoing_args) {
        forward_only_params[block.id] = block.params.all(fn(param) {
          let mut outgoing_uses = 0
          for arg in outgoing_args {
            if arg.id == param.0.id {
              outgoing_uses = outgoing_uses + 1
            }
          }
          use_counts.get(param.0.id).unwrap_or(0) == outgoing_uses
        })
      }
    }
  }
  let empty_jump_targets = Array::make(func.next_block_id, -1)
  let visited_stamp = Array::make(func.next_block_id, 0)
  let visit_epoch = Ref(0)
  let empty_path : Array[Int32] = []
  // Update terminators to skip intermediate jump blocks
  for block in func.blocks {
    match block.terminator {
      Some(Jump(target, args)) => {
        let (final_target, final_args) = resolve_jump_target_with_args(
          target, args, func, block_idx, empty_jump_targets, forward_only_params,
          visited_stamp, visit_epoch, empty_path,
        )
        if final_target != target || !block_arg_arrays_equal(final_args, args) {
          block.set_terminator(
            Jump(final_target, final_args),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      Some(Brz(cond, then_target, else_target)) => {
        let (resolved_then, then_args) = resolve_jump_target_with_args(
          then_target,
          [],
          func,
          block_idx,
          empty_jump_targets,
          forward_only_params,
          visited_stamp,
          visit_epoch,
          empty_path,
        )
        let (resolved_else, else_args) = resolve_jump_target_with_args(
          else_target,
          [],
          func,
          block_idx,
          empty_jump_targets,
          forward_only_params,
          visited_stamp,
          visit_epoch,
          empty_path,
        )
        let new_then = if then_args.length() == 0 {
          resolved_then
        } else {
          then_target
        }
        let new_else = if else_args.length() == 0 {
          resolved_else
        } else {
          else_target
        }
        if new_then != then_target || new_else != else_target {
          block.set_terminator(
            Brz(cond, new_then, new_else),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      Some(Brnz(cond, then_target, else_target)) => {
        let (resolved_then, then_args) = resolve_jump_target_with_args(
          then_target,
          [],
          func,
          block_idx,
          empty_jump_targets,
          forward_only_params,
          visited_stamp,
          visit_epoch,
          empty_path,
        )
        let (resolved_else, else_args) = resolve_jump_target_with_args(
          else_target,
          [],
          func,
          block_idx,
          empty_jump_targets,
          forward_only_params,
          visited_stamp,
          visit_epoch,
          empty_path,
        )
        let new_then = if then_args.length() == 0 {
          resolved_then
        } else {
          then_target
        }
        let new_else = if else_args.length() == 0 {
          resolved_else
        } else {
          else_target
        }
        if new_then != then_target || new_else != else_target {
          block.set_terminator(
            Brnz(cond, new_then, new_else),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      Some(Branch(cond, true_target, true_args, false_target, false_args)) => {
        let (resolved_true, resolved_true_args) = resolve_jump_target_with_args(
          true_target, true_args, func, block_idx, empty_jump_targets, forward_only_params,
          visited_stamp, visit_epoch, empty_path,
        )
        let (resolved_false, resolved_false_args) = resolve_jump_target_with_args(
          false_target, false_args, func, block_idx, empty_jump_targets, forward_only_params,
          visited_stamp, visit_epoch, empty_path,
        )
        if resolved_true != true_target ||
          !block_arg_arrays_equal(resolved_true_args, true_args) ||
          resolved_false != false_target ||
          !block_arg_arrays_equal(resolved_false_args, false_args) {
          block.set_terminator(
            Branch(
              cond, resolved_true, resolved_true_args, resolved_false, resolved_false_args,
            ),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      Some(BrTable(index, targets, default_target)) => {
        let new_targets : Array[Int32] = []
        let mut any_changed = false
        for t in targets {
          let (resolved_t, resolved_args) = resolve_jump_target_with_args(
            t,
            [],
            func,
            block_idx,
            empty_jump_targets,
            forward_only_params,
            visited_stamp,
            visit_epoch,
            empty_path,
          )
          let new_t = if resolved_args.length() == 0 { resolved_t } else { t }
          new_targets.push(new_t)
          if new_t != t {
            any_changed = true
          }
        }
        let (resolved_default, default_args) = resolve_jump_target_with_args(
          default_target,
          [],
          func,
          block_idx,
          empty_jump_targets,
          forward_only_params,
          visited_stamp,
          visit_epoch,
          empty_path,
        )
        let new_default = if default_args.length() == 0 {
          resolved_default
        } else {
          default_target
        }
        if new_default != default_target {
          any_changed = true
        }
        if any_changed {
          block.set_terminator(
            BrTable(index, new_targets, new_default),
            metadata=block.terminator_metadata(),
          )
          result.mark_changed()
        }
      }
      _ => ()
    }
  }
  if result.changed {
    eliminate_unreachable_code(func) |> ignore
  }
  result
}

///|
fn conditional_edges(
  block : @milkir.Block,
  compact : Bool,
) -> (@milkir.Value, Int32, Array[@milkir.Value], Int32, Array[@milkir.Value])? {
  match block.terminator {
    Some(Branch(c, a, aa, b, ba)) => Some((c, a, aa, b, ba))
    Some(Brnz(c, a, b)) if compact => Some((c, a, [], b, []))
    Some(Brz(c, a, b)) if compact => Some((c, b, [], a, []))
    _ => None
  }
}
