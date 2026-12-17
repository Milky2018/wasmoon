///|
fn reference_loop_invariant(
  value : @milkir.Value,
  loop_ : @milkir.Loop,
  definitions : Map[Int32, Int32],
  producers : Map[Int32, @milkir.Inst],
  context : @wasm_milkir.WasmValidationContext,
  writes : Array[@effects.Location],
) -> Bool {
  let mut current = value
  for _ in 0..<8 {
    if !loop_.contains(definitions.get(current.id).unwrap_or(-1)) {
      return true
    }
    guard producers.get(current.id) is Some(inst) else { return false }
    match @wasm_milkir.decode_opcode(inst.opcode) {
      Some(StructGet(type_, field)) => {
        guard context.struct_field(type_, field) is Some(contract) &&
          inst.args is [receiver] &&
          (
            !contract.mutable_ ||
            !writes.any(write => {
              match write {
                StructField(_, written) => written == field
                Unknown => true
                _ => false
              }
            })
          ) else {
          return false
        }
        current = receiver
      }
      _ => {
        guard inst.opcode is Scalar(Copy) && inst.args is [source] else {
          return false
        }
        current = source
      }
    }
  }
  !loop_.contains(definitions.get(current.id).unwrap_or(-1))
}

///|
fn null_reference_constant(
  function : @milkir.Function,
  value : @milkir.Value,
) -> Bool {
  match function.defining_inst(value) {
    Some(inst) => inst.opcode is Scalar(IntConst(0L))
    None => false
  }
}

///|
/// Hoist zero-operand non-trapping `GetFuncRef` lookups out of natural loops
/// with a dedicated preheader so loop specialization sees invariant targets.
fn hoist_loop_func_refs(function : @milkir.Function) -> Bool {
  let cfg = @milkir.CFG::build(function)
  let blocks : Map[Int32, @milkir.Block] = Map([])
  for block in function.blocks {
    blocks[block.id] = block
  }
  let mut changed = false
  for loop_ in cfg.find_loops() {
    guard cfg.get_loop_preheader(loop_) is Some(preheader_id) &&
      blocks.get(preheader_id) is Some(preheader) &&
      preheader.terminator is Some(Jump(target, _)) &&
      target == loop_.header else {
      continue
    }
    let hoisted : Map[Int32, @milkir.Value] = Map([])
    for id in function.block_instruction_ids(preheader) {
      let inst = function.instruction_by_id(id).unwrap()
      if @wasm_milkir.decode_opcode(inst.opcode) is Some(GetFuncRef(idx)) &&
        inst.results is [res] {
        hoisted[idx] = res
      }
    }
    for block_id in loop_.blocks {
      guard blocks.get(block_id) is Some(block) else { continue }
      for id in function.block_instruction_ids(block) {
        let inst = function.instruction_by_id(id).unwrap()
        guard @wasm_milkir.decode_opcode(inst.opcode) is Some(GetFuncRef(idx)) &&
          inst.results is [res] &&
          res.ty == CallableRef else {
          continue
        }
        let target_val = match hoisted.get(idx) {
          Some(existing) => existing
          None => {
            let fresh = function.new_value(CallableRef)
            let def = function.new_inst(inst.opcode, [], [fresh])
            for item in inst.metadata {
              def.add_metadata(item)
            }
            preheader.append_inst(def)
            hoisted[idx] = fresh
            fresh
          }
        }
        inst.set_opcode(Scalar(Copy))
        inst.args.clear()
        inst.args.push(target_val)
        changed = true
      }
    }
  }
  changed
}

///|
fn specialize_reference_loop_at(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  cfg : @milkir.CFG,
  dominance : @milkir.Dominance,
  sources : Array[@milkir.Block],
  definitions : Map[Int32, Int32],
  producers : Map[Int32, @milkir.Inst],
  loop_ : @milkir.Loop,
  guard_block : @milkir.Block,
) -> Bool {
  guard loop_.contains(guard_block.id) &&
    guard_block.terminator
    is Some(Branch(condition, hit, hit_args, miss, miss_args)) &&
    producers.get(condition.id) is Some(check) &&
    @wasm_milkir.decode_opcode(check.opcode) is Some(ExecutableFuncRefEq(_)) &&
    check.args is [reference, raw_expected] else {
    return false
  }
  let expected = unwrap_value_copies(function, raw_expected)
  guard !loop_.contains(definitions.get(expected.id).unwrap_or(-1)) else {
    return false
  }
  let reached : Map[Int32, Bool] = Map([])
  let work = [loop_.header]
  let mut valid = true
  while !work.is_empty() {
    let id = work.pop().unwrap()
    if reached.contains(id) {
      continue
    }
    if !dominance.dominates(loop_.header, id) {
      valid = false
      break
    }
    reached[id] = true
    if id == guard_block.id {
      work.push(hit)
    } else {
      work.append(cfg.get_successors(id))
    }
  }
  let body = sources.filter(block => reached.contains(block.id))
  guard collect_checked_loop_writes(function, body) is Some((size, writes)) else {
    return false
  }
  if !valid ||
    !reference_loop_invariant(
      reference, loop_, definitions, producers, context, writes,
    ) {
    return false
  }
  let tail_ids : Map[Int32, Bool] = Map([])
  let pending = [hit]
  while !pending.is_empty() {
    let id = pending.pop().unwrap()
    if id == loop_.header || tail_ids.contains(id) {
      continue
    }
    if !reached.contains(id) {
      valid = false
      break
    }
    tail_ids[id] = true
    for next in cfg.get_successors(id) {
      if next != loop_.header && dominance.dominates(next, id) {
        valid = false
      }
      pending.push(next)
    }
  }
  let tail = sources.filter(block => tail_ids.contains(block.id))
  let tail_size = tail.fold(init=0, fn(total, block) {
    total + block.instruction_count()
  })
  if !valid ||
    tail_ids.contains(guard_block.id) ||
    size + tail_size > 256 ||
    body.length() + tail.length() > 64 {
    return false
  }
  fn replace(inst : @milkir.Inst) -> (@milkir.Opcode, Array[@milkir.Value])? {
    specialize_checked_reference_inst(
      function, inst, reference, expected, check,
    )
  }
  let fast = @generic.clone_region(
    function,
    body,
    replace_instruction=replace,
    select_terminator=block => {
      if block.id == guard_block.id {
        Jump(hit, hit_args)
      } else {
        block.terminator.unwrap()
      }
    },
  )
  // A direct backedge has no first-iteration tail to clone.
  let hit_target = if hit == loop_.header {
    fast[hit].id
  } else {
    let first = @generic.clone_region(
      function,
      tail,
      replace_instruction=replace,
      redirect=id => if id == loop_.header { Some(fast[id].id) } else { None },
    )
    first[hit].id
  }
  guard_block.set_terminator(
    Branch(condition, hit_target, hit_args, miss, miss_args),
    metadata=guard_block.terminator_metadata(),
  )
  let reachable : Map[Int32, Bool] = Map([])
  for id in @milkir.CFG::build(function).reverse_postorder() {
    reachable[id] = true
  }
  function.retain_blocks(block => reachable.contains(block.id))
  return true
}

///|
fn collect_checked_loop_writes(
  function : @milkir.Function,
  body : Array[@milkir.Block],
) -> (Int32, Array[@effects.Location])? {
  let size = body.fold(init=0, fn(total, block) {
    total + block.instruction_count()
  })
  if body.length() > 48 || size > 192 {
    return None
  }
  // Collection preserves logical fields and executable records.
  // Reentry, heap replacement, suspension or any remaining callback does not.
  let writes : Array[@effects.Location] = []
  for block in body {
    for id in function.block_instruction_ids(block) {
      let effects = @effects.analyze(
        function.instruction_by_id(id).unwrap().opcode,
      )
      if !effects.preserves_checked_references() {
        return None
      }
      if effects.write is Some(write) {
        writes.push(write)
      }
    }
  }
  Some((size, writes))
}

///|
fn specialize_checked_reference_inst(
  function : @milkir.Function,
  inst : @milkir.Inst,
  reference : @milkir.Value,
  expected : @milkir.Value,
  check : @milkir.Inst,
) -> (@milkir.Opcode, Array[@milkir.Value])? {
  if inst.results is [defined] && defined == reference {
    return Some((Scalar(Copy), [expected]))
  }
  if inst.opcode is Scalar(IntCompare(Eq | Ne)) &&
    inst.args is [a, b] &&
    (
      (a == reference && null_reference_constant(function, b)) ||
      (b == reference && null_reference_constant(function, a))
    ) {
    let truth = if inst.opcode is Scalar(IntCompare(Ne)) { 1L } else { 0L }
    return Some((Scalar(IntConst(truth)), []))
  }
  if inst.id == check.id {
    Some((Scalar(IntConst(1L)), []))
  } else {
    None
  }
}

///|
priv struct MultiGuardEntry {
  check : @milkir.Inst
  reference : @milkir.Value
  expected : @milkir.Value
  hit : Int32
  hit_args : Array[@milkir.Value]
}

///|
fn can_reach_without(
  start : Int32,
  goal : Int32,
  blocked : Int32,
  next_of : (Int32) -> Array[Int32],
) -> Bool {
  if start == blocked {
    return false
  }
  let seen : Set[Int32] = Set([start])
  let stack = [start]
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    if cur == goal {
      return true
    }
    for succ in next_of(cur) {
      if succ != blocked && succ != start && seen.insert_and_check(succ) {
        stack.push(succ)
      }
    }
  }
  false
}

///|
fn each_terminator_operand(
  term : @milkir.Terminator,
  visit : (@milkir.Value) -> Unit,
) -> Unit {
  match term {
    Jump(_, args) | Return(args) => args.each(visit)
    Branch(cond, _, yes_args, _, no_args) => {
      visit(cond)
      yes_args.each(visit)
      no_args.each(visit)
    }
    Brz(cond, _, _) | Brnz(cond, _, _) | BrTable(cond, _, _) => visit(cond)
    Trap(_, _) | TrapExit(_) => ()
  }
}

///|
fn remap_terminator_operands(
  term : @milkir.Terminator,
  remap : (@milkir.Value) -> @milkir.Value,
) -> @milkir.Terminator {
  match term {
    Jump(target, args) => Jump(target, args.map(remap))
    Branch(cond, yes, yes_args, no, no_args) =>
      Branch(remap(cond), yes, yes_args.map(remap), no, no_args.map(remap))
    Brz(cond, z, nz) => Brz(remap(cond), z, nz)
    Brnz(cond, nz, z) => Brnz(remap(cond), nz, z)
    BrTable(cond, targets, fallback) => BrTable(remap(cond), targets, fallback)
    Return(vals) => Return(vals.map(remap))
    Trap(_, _) | TrapExit(_) => term
  }
}

///|
/// Specialize a loop containing two or more sequential `ExecutableFuncRefEq`
/// guards along its hot path. Iteration 0 runs the unmodified loop while
/// tracking whether execution stayed exclusively on the guards' hit edges;
/// once an iteration reaches the latch with `still_all_hit == 1`, subsequent
/// iterations run in the guard-free `fast` clone.
fn specialize_multi_guard_reference_loop(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  cfg : @milkir.CFG,
  dominance : @milkir.Dominance,
  sources : Array[@milkir.Block],
  definitions : Map[Int32, Int32],
  producers : Map[Int32, @milkir.Inst],
  loop_ : @milkir.Loop,
) -> Bool {
  guard loop_.back_edges is [(latch_id, header_id)] && header_id == loop_.header else {
    return false
  }
  let blocks_by_id : Map[Int32, @milkir.Block] = Map([])
  for block in sources {
    blocks_by_id[block.id] = block
  }
  guard blocks_by_id.get(latch_id) is Some(latch) &&
    (match latch.terminator {
      Some(Jump(latch_target, _)) => latch_target == loop_.header
      Some(Branch(_, yes, _, no, _)) =>
        (yes == loop_.header) != (no == loop_.header)
      Some(Brnz(_, yes, no) | Brz(_, no, yes)) =>
        blocks_by_id[loop_.header].params.is_empty() &&
        (yes == loop_.header) != (no == loop_.header)
      _ => false
    }) else {
    return false
  }
  let reached : Map[Int32, Bool] = Map([])
  let active_guards : Map[Int32, MultiGuardEntry] = Map([])
  let work = [loop_.header]
  let mut valid = true
  while !work.is_empty() {
    let id = work.pop().unwrap()
    if reached.contains(id) {
      continue
    }
    if !loop_.contains(id) || !dominance.dominates(loop_.header, id) {
      valid = false
      break
    }
    reached[id] = true
    let block = blocks_by_id[id]
    if active_guards.length() < 8 &&
      block.terminator is Some(Branch(condition, hit, hit_args, miss, _)) &&
      hit != miss &&
      loop_.contains(hit) &&
      producers.get(condition.id) is Some(check) &&
      @wasm_milkir.decode_opcode(check.opcode) is Some(ExecutableFuncRefEq(_)) &&
      check.args is [reference, raw_expected] {
      let expected = unwrap_value_copies(function, raw_expected)
      if !loop_.contains(definitions.get(expected.id).unwrap_or(-1)) {
        active_guards[id] = {
          check,
          reference,
          expected,
          hit,
          hit_args: hit_args.copy(),
        }
        work.push(hit)
        continue
      }
    }
    for next in cfg.get_successors(id) {
      if loop_.contains(next) {
        work.push(next)
      }
    }
  }
  if !valid || active_guards.length() < 2 || !reached.contains(latch_id) {
    return false
  }
  let body = sources.filter(block => reached.contains(block.id))
  guard collect_checked_loop_writes(function, body) is Some((_, writes)) else {
    return false
  }
  let guard_entries : Array[(Int32, MultiGuardEntry)] = []
  for guard_id, entry in active_guards {
    if !reference_loop_invariant(
        entry.reference,
        loop_,
        definitions,
        producers,
        context,
        writes,
      ) {
      return false
    }
    guard_entries.push((guard_id, entry))
  }
  fn hit_dag_successors(id : Int32) -> Array[Int32] {
    match active_guards.get(id) {
      Some(entry) => if entry.hit == loop_.header { [] } else { [entry.hit] }
      None =>
        cfg
        .get_successors(id)
        .filter(next => next != loop_.header && reached.contains(next))
    }
  }
  let visit_state : Map[Int32, Int32] = Map([])
  let postorder : Array[Int32] = []
  fn dfs(u : Int32) -> Bool {
    visit_state[u] = 1
    for v in hit_dag_successors(u) {
      let st = visit_state.get(v).unwrap_or(0)
      if st == 1 {
        return false
      }
      if st == 0 && !dfs(v) {
        return false
      }
    }
    visit_state[u] = 2
    postorder.push(u)
    true
  }
  if !dfs(loop_.header) || postorder.length() != body.length() {
    return false
  }
  let topo = postorder.rev()
  for pair in guard_entries {
    if can_reach_without(loop_.header, latch_id, pair.0, hit_dag_successors) {
      return false
    }
  }
  for block_id in topo {
    if block_id == loop_.header || !loop_.contains(block_id) {
      continue
    }
    for pred_id in cfg.get_predecessors(block_id) {
      guard dominance.dominates(loop_.header, pred_id) &&
        blocks_by_id.get(pred_id) is Some(pred_block) &&
        pred_block.terminator
        is Some(
          Jump(_, _)
          | Branch(_, _, _, _, _)
          | Brz(_, _, _)
          | Brnz(_, _, _),
        ) else {
        return false
      }
    }
  }
  let defined_in_reached : Map[Int32, (@milkir.Value, Int32)] = Map([])
  for block in body {
    for param in block.params {
      defined_in_reached[param.0.id] = (param.0, block.id)
    }
    for id in function.block_instruction_ids(block) {
      for res in function.instruction_by_id(id).unwrap().results {
        defined_in_reached[res.id] = (res, block.id)
      }
    }
  }
  let live_out_ids : Array[Int32] = []
  let live_out_set : Set[Int32] = Set([])
  let outside_user_blocks : Set[Int32] = Set([])
  for ext_block in sources {
    if loop_.contains(ext_block.id) {
      continue
    }
    let record_external = fn(val : @milkir.Value) {
      if defined_in_reached.contains(val.id) {
        outside_user_blocks.insert(ext_block.id)
        if live_out_set.insert_and_check(val.id) {
          live_out_ids.push(val.id)
        }
      }
    }
    for id in function.block_instruction_ids(ext_block) {
      function.instruction_by_id(id).unwrap().args.each(record_external)
    }
    if ext_block.terminator is Some(term) {
      each_terminator_operand(term, record_external)
    }
  }
  if !live_out_ids.is_empty() {
    let exit_targets : Set[Int32] = Set([])
    for block in body {
      let succs = match active_guards.get(block.id) {
        Some(entry) => [entry.hit]
        None => cfg.get_successors(block.id)
      }
      for succ in succs {
        if !loop_.contains(succ) {
          exit_targets.insert(succ)
        }
      }
    }
    if exit_targets.length() != 1 {
      return false
    }
    let exit_id = exit_targets.iter().next().unwrap()
    guard blocks_by_id.get(exit_id) is Some(exit_block) else { return false }
    for use_block_id in outside_user_blocks {
      if !dominance.dominates(exit_id, use_block_id) {
        return false
      }
    }
    let exit_preds : Array[Int32] = []
    let seen_exit_preds : Set[Int32] = Set([])
    for pred_id in cfg.get_predecessors(exit_id) {
      if !seen_exit_preds.insert_and_check(pred_id) {
        continue
      }
      guard blocks_by_id.get(pred_id) is Some(pred_blk) &&
        pred_blk.terminator
        is Some(
          Jump(_, _)
          | Branch(_, _, _, _, _)
          | Brz(_, _, _)
          | Brnz(_, _, _),
        ) else {
        return false
      }
      for vid in live_out_ids {
        if !dominance.dominates(defined_in_reached[vid].1, pred_id) {
          return false
        }
      }
      exit_preds.push(pred_id)
    }
    let lcssa_map : Map[Int32, @milkir.Value] = Map([])
    for vid in live_out_ids {
      let (orig_val, _) = defined_in_reached[vid]
      let phi = function.append_block_param(exit_block, orig_val.ty)
      lcssa_map[vid] = phi
      for pred_id in exit_preds {
        append_loop_field_argument(blocks_by_id[pred_id], exit_id, orig_val)
      }
    }
    for ext_block in sources {
      if loop_.contains(ext_block.id) {
        continue
      }
      for id in function.block_instruction_ids(ext_block) {
        let inst = function.instruction_by_id(id).unwrap()
        for i, arg in inst.args {
          if lcssa_map.get(arg.id) is Some(phi) {
            inst.args[i] = phi
          }
        }
      }
      if ext_block.terminator is Some(term) {
        ext_block.set_terminator(
          remap_terminator_operands(term, v => lcssa_map.get(v.id).unwrap_or(v)),
          metadata=ext_block.terminator_metadata(),
        )
      }
    }
  }
  fn replace(inst : @milkir.Inst) -> (@milkir.Opcode, Array[@milkir.Value])? {
    for pair in guard_entries {
      let entry = pair.1
      if specialize_checked_reference_inst(
          function,
          inst,
          entry.reference,
          entry.expected,
          entry.check,
        )
        is Some(rewritten) {
        return Some(rewritten)
      }
    }
    None
  }
  let fast = @generic.clone_region(
    function,
    body,
    replace_instruction=replace,
    select_terminator=block => {
      match active_guards.get(block.id) {
        Some(entry) => Jump(entry.hit, entry.hit_args)
        None => block.terminator.unwrap()
      }
    },
  )
  let header_block = blocks_by_id[loop_.header]
  let one = function.new_value(I32)
  let zero = function.new_value(I32)
  let one_inst = function.new_inst(Scalar(IntConst(1L)), [], [one])
  let zero_inst = function.new_inst(Scalar(IntConst(0L)), [], [zero])
  let existing_header = function
    .block_instruction_ids(header_block)
    .map(id => function.instruction_by_id(id).unwrap())
  header_block.set_instructions([one_inst, zero_inst] + existing_header)
  let hit_val : Map[Int32, @milkir.Value] = Map([(loop_.header, one)])
  for block_id in topo {
    if block_id == loop_.header || !loop_.contains(block_id) {
      continue
    }
    let incoming_vals : Array[@milkir.Value] = []
    let unique_preds : Array[Int32] = []
    let seen_preds : Set[Int32] = Set([])
    for pred_id in cfg.get_predecessors(block_id) {
      if !seen_preds.insert_and_check(pred_id) {
        continue
      }
      unique_preds.push(pred_id)
      let pred = blocks_by_id[pred_id]
      let is_guard = active_guards.contains(pred_id)
      let pred_hit = hit_val.get(pred_id)
      match pred.terminator.unwrap() {
        Jump(t, _) =>
          if t == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
        Branch(_, yes, _, no, _) => {
          if yes == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
          if no == block_id {
            incoming_vals.push(
              if is_guard {
                zero
              } else {
                pred_hit.unwrap_or(zero)
              },
            )
          }
        }
        Brz(_, z_target, nz_target) => {
          if z_target == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
          if nz_target == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
        }
        Brnz(_, nz_target, z_target) => {
          if nz_target == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
          if z_target == block_id {
            incoming_vals.push(pred_hit.unwrap_or(zero))
          }
        }
        _ => ()
      }
    }
    if !incoming_vals.is_empty() &&
      incoming_vals.all(v => v == incoming_vals[0]) {
      hit_val[block_id] = incoming_vals[0]
      continue
    }
    let param = function.append_block_param(blocks_by_id[block_id], I32)
    hit_val[block_id] = param
    for pred_id in unique_preds {
      let pred = blocks_by_id[pred_id]
      let is_guard = active_guards.contains(pred_id)
      let carried = hit_val.get(pred_id).unwrap_or(zero)
      append_loop_field_argument(
        pred,
        block_id,
        carried,
        no_value=if is_guard { zero } else { carried },
      )
    }
  }
  let latch_hit = hit_val[latch_id]
  let next_latch_term : @milkir.Terminator = match latch.terminator.unwrap() {
    Jump(_, backedge_args) =>
      Branch(
        latch_hit,
        fast[loop_.header].id,
        backedge_args.copy(),
        loop_.header,
        backedge_args,
      )
    Branch(cond, yes, yes_args, no, no_args) => {
      let dispatch = function.new_block0()
      let backedge_args = if yes == loop_.header { yes_args } else { no_args }
      dispatch.set_terminator(
        Branch(
          latch_hit,
          fast[loop_.header].id,
          backedge_args.copy(),
          loop_.header,
          backedge_args,
        ),
      )
      if yes == loop_.header {
        Branch(cond, dispatch.id, [], no, no_args)
      } else {
        Branch(cond, yes, yes_args, dispatch.id, [])
      }
    }
    Brnz(cond, yes, no) => {
      let dispatch = function.new_block0()
      dispatch.set_terminator(
        Branch(latch_hit, fast[loop_.header].id, [], loop_.header, []),
      )
      if yes == loop_.header {
        Brnz(cond, dispatch.id, no)
      } else {
        Brnz(cond, yes, dispatch.id)
      }
    }
    Brz(cond, z_target, nz_target) => {
      let dispatch = function.new_block0()
      dispatch.set_terminator(
        Branch(latch_hit, fast[loop_.header].id, [], loop_.header, []),
      )
      if z_target == loop_.header {
        Brz(cond, dispatch.id, nz_target)
      } else {
        Brz(cond, z_target, dispatch.id)
      }
    }
    _ => return false
  }
  latch.set_terminator(next_latch_term, metadata=latch.terminator_metadata())
  let reachable : Map[Int32, Bool] = Map([])
  for id in @milkir.CFG::build(function).reverse_postorder() {
    reachable[id] = true
  }
  function.retain_blocks(block => reachable.contains(block.id))
  true
}

///|
/// The original iteration checks executable identity before entering a private
/// loop version. Its first hit tail is copied separately, so entry never repeats
/// an allocation or an earlier trap. Only the following iterations omit that
/// check, and only while target identity and backend state survive.
fn specialize_reference_loops(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
) -> Bool {
  if function.blocks.length() > 128 {
    return false
  }
  let hoisted = hoist_loop_func_refs(function)
  let cfg = @milkir.CFG::build(function)
  let dominance = cfg.compute_dominance()
  let sources = function.blocks.copy()
  let definitions : Map[Int32, Int32] = Map([])
  let producers : Map[Int32, @milkir.Inst] = Map([])
  for block in sources {
    for parameter in block.params {
      definitions[parameter.0.id] = block.id
    }
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      for result in inst.results {
        definitions[result.id] = block.id
        producers[result.id] = inst
      }
    }
  }
  for loop_ in cfg.find_loops() {
    if loop_.blocks.length() > 32 {
      continue
    }
    for guard_block in sources {
      if specialize_reference_loop_at(
          function, context, cfg, dominance, sources, definitions, producers, loop_,
          guard_block,
        ) {
        return true
      }
    }
    if specialize_multi_guard_reference_loop(
        function, context, cfg, dominance, sources, definitions, producers, loop_,
      ) {
      return true
    }
  }
  hoisted
}
