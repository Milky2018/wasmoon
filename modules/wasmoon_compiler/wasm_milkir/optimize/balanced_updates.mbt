///|
fn signed_threshold(
  f : @milkir.Function,
  block : @milkir.Block,
  threshold : Int64,
) -> (@milkir.Value, Int32, Int32)? {
  guard branch_edges(block) is Some((cond, yes, [], no, [])) &&
    f.defining_inst(cond)
    is Some({ opcode: Scalar(IntCompare(Sge)), args: [value, k], .. }) &&
    value.ty == I32 &&
    is_constant(f, k, threshold) else {
    return None
  }
  Some((value, yes, no))
}

///|
/// Match a single update of the loaded header, with no intervening effects.
fn header_update(
  f : @milkir.Function,
  block : @milkir.Block,
  load : @milkir.Inst,
  increment : Bool,
) -> Int32? {
  guard block.terminator is Some(Jump(next, [])) else { return None }
  let mut found = false
  for id in block.instruction_ids() {
    let inst = f.instruction_by_id(id).unwrap()
    if pure_address_op(inst.opcode) {
      continue
    }
    guard !found &&
      inst.opcode is Memory(StoreAt(I32, 0L)) &&
      inst.args is [addr, value] &&
      addr == load.args[0] &&
      f.defining_inst(value)
      is Some(
        { id: update, opcode: Scalar(IntBinary(op)), args: [old, step], .. },
      ) &&
      block.instruction_ids().contains(update) &&
      old == load.results[0] &&
      is_constant(f, step, 32L) &&
      (if increment { op is Add } else { op is Sub }) else {
      return None
    }
    found = true
  }
  if found {
    Some(next)
  } else {
    None
  }
}

///|
/// A dominating successful access of this or a higher field on the same Wasm
/// pointer proves that the payload read cannot trap while the transient count
/// is observable, because linear memory never shrinks across calls or polls.
fn block_covers_payload(
  f : @milkir.Function,
  block : @milkir.Block,
  p : @milkir.Value,
  offset : Int64,
  before_inst~ : Int32? = None,
) -> Bool {
  for id in block.instruction_ids() {
    if before_inst == Some(id) {
      break
    }
    let inst = f.instruction_by_id(id).unwrap()
    if heap_i32_address(f, inst) is Some((_, idx, off)) &&
      off >= offset &&
      off <= 0xffffffffL &&
      f.defining_inst(idx)
      is Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [ptr], .. }) &&
      ptr == p {
      return true
    }
  }
  false
}

///|
/// The signed header is unchanged for counts below 32. For larger counts
/// adding 32 then subtracting 32 cancels, except when the addition crosses
/// INT_MAX. In that case the original increment stays and the decrement
/// sees a negative count. Neither path can take the last-reference call.
fn fold_balanced_updates(f : @milkir.Function) -> Bool {
  guard f.blocks.length() >= 5 &&
    f.blocks.length() <= 256 &&
    f.blocks.any(b => signed_threshold(f, b, 64L) is Some(_)) else {
    return false
  }
  let blocks = Map::from_iter(f.blocks.iter().map(b => (b.id, b)))
  let cfg = @milkir.CFG::build(f)
  let dominance = cfg.compute_dominance()
  let uses = @generic.compute_use_counts(f)
  let entry = f.blocks[0].id
  let mut changed = false
  for first in f.blocks {
    guard signed_threshold(f, first, 32L) is Some((rc, inc, middle)) &&
      inc != entry &&
      middle != entry &&
      inc != middle &&
      middle != first.id &&
      f.defining_inst(rc) is Some(load) &&
      load.opcode is Memory(LoadAt(I32, 0L)) &&
      heap_i32_address(f, load) is Some((_, index, _)) &&
      f.defining_inst(index)
      is Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [header], .. }) &&
      f.defining_inst(header)
      is Some({ opcode: Scalar(IntBinary(Sub)), args: [p, eight], .. }) &&
      p.ty == I32 &&
      is_constant(f, eight, 8L) &&
      header_update(f, blocks[inc], load, true) == Some(middle) &&
      cfg.get_predecessors(inc) == [first.id] &&
      cfg.get_predecessors(middle).length() == 2 else {
      continue
    }
    let body = blocks[middle]
    guard signed_threshold(f, body, 64L) is Some((after, dec, check)) &&
      dec != entry &&
      check != entry &&
      cfg.get_predecessors(dec) == [middle] &&
      cfg.get_predecessors(check) == [middle] &&
      f.defining_inst(after) is Some(reload) &&
      reload.opcode == load.opcode &&
      @generic.same_address_expression(f, load.args[0], reload.args[0], 6) &&
      uses[after.id] == 3 &&
      body.instruction_ids().contains(reload.id) &&
      header_update(f, blocks[dec], reload, false) is Some(done) &&
      signed_threshold(f, blocks[check], 32L) is Some((again, _, skip)) &&
      again == after &&
      skip == done &&
      branch_edges(blocks[check]) is Some((low, _, _, _, _)) &&
      uses[low.id] == 1 &&
      blocks[check]
      .instruction_ids()
      .all(id => pure_address_op(f.instruction_by_id(id).unwrap().opcode)) &&
      branch_edges(body) is Some((condition, _, _, _, _)) &&
      uses[condition.id] == 1 else {
      continue
    }
    let mut seen = false
    for id in first.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if id == load.id {
        seen = true
        continue
      }
      if seen &&
        !pure_address_op(inst.opcode) &&
        !(inst.opcode is Memory(LoadAt(I32, _))) {
        seen = false
        break
      }
    }
    guard seen else { continue }
    let preds = cfg.get_predecessors(first.id)
    guard body
      .instruction_ids()
      .all(id => {
        let inst = f.instruction_by_id(id).unwrap()
        if id == reload.id || pure_address_op(inst.opcode) {
          return true
        }
        // A payload offset in this range cannot overlap p-8 even if p-8 wraps.
        guard inst.opcode is Memory(LoadAt(I32, off)) &&
          off >= 0L &&
          off <= 0xfffffff4L &&
          heap_i32_address(f, inst) is Some((_, idx, _)) &&
          f.defining_inst(idx)
          is Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [ptr], .. }) &&
          ptr == p else {
          return false
        }
        block_covers_payload(f, first, p, off, before_inst=Some(load.id)) ||
        f.blocks.any(b => {
          b.id != first.id &&
          dominance.dominates(b.id, first.id) &&
          block_covers_payload(f, b, p, off)
        }) ||
        (
          first.id != entry &&
          !preds.is_empty() &&
          preds.all(pred => block_covers_payload(f, blocks[pred], p, off))
        )
      }) else {
      continue
    }
    let limit = f.new_value(I32)
    let overflows = f.new_value(I32)
    first.append_inst(f.new_inst(Scalar(IntConst(0x7fffffe0L)), [], [limit]))
    first.append_inst(
      f.new_inst(Scalar(IntCompare(Sge)), [rc, limit], [overflows]),
    )
    first.set_terminator(
      Brnz(overflows, inc, middle),
      metadata=first.terminator_metadata(),
    )
    body.set_terminator(Jump(done, []), metadata=body.terminator_metadata())
    // The three consumers are now dead. Remove the redundant trapping read.
    reload.set_opcode(Scalar(Copy))
    reload.args[0] = rc
    changed = true
  }
  changed
}

///|
fn count_value_uses_in_block(
  f : @milkir.Function,
  block : @milkir.Block,
  value : @milkir.Value,
) -> Int32 {
  let mut count = 0
  for id in block.instruction_ids() {
    for arg in f.instruction_by_id(id).unwrap().args {
      if arg == value {
        count += 1
      }
    }
  }
  match block.terminator {
    Some(Jump(_, args) | Return(args)) =>
      for arg in args {
        if arg == value {
          count += 1
        }
      }
    Some(Branch(cond, _, left, _, right)) => {
      if cond == value {
        count += 1
      }
      for arg in left {
        if arg == value {
          count += 1
        }
      }
      for arg in right {
        if arg == value {
          count += 1
        }
      }
    }
    Some(Brz(cond, _, _) | Brnz(cond, _, _) | BrTable(cond, _, _)) =>
      if cond == value {
        count += 1
      }
    Some(Trap(_, _) | TrapExit(_)) | None => ()
  }
  count
}

///|
/// Fold two consecutive reference-count increments of the same pointer into one
/// header update. Counts in [0x7fffffe0, 0x7fffffff] wrap negative on the first
/// +32 and stop before the second, so saturate their step at +32 instead of +64.
fn fold_consecutive_increfs(f : @milkir.Function) -> Bool {
  guard f.blocks.length() >= 4 && f.blocks.length() <= 256 else { return false }
  let blocks = Map::from_iter(f.blocks.iter().map(b => (b.id, b)))
  let entry = f.blocks[0].id
  let mut cfg = @milkir.CFG::build(f)
  let mut uses = @generic.compute_use_counts(f)
  let mut changed = false
  for first in f.blocks {
    guard signed_threshold(f, first, 32L) is Some((rc1, inc1, second_id)) &&
      inc1 != entry &&
      second_id != entry &&
      inc1 != second_id &&
      second_id != first.id &&
      f.defining_inst(rc1) is Some(load1) &&
      load1.opcode is Memory(LoadAt(I32, 0L)) &&
      heap_i32_address(f, load1) is Some((_, index1, _)) &&
      f.defining_inst(index1)
      is Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [header1], .. }) &&
      f.defining_inst(header1)
      is Some({ opcode: Scalar(IntBinary(Sub)), args: [p1, eight1], .. }) &&
      p1.ty == I32 &&
      is_constant(f, eight1, 8L) &&
      cfg.get_predecessors(inc1) == [first.id] &&
      header_update(f, blocks[inc1], load1, true) == Some(second_id) else {
      continue
    }
    let second = blocks[second_id]
    guard second.params.is_empty() &&
      signed_threshold(f, second, 32L) is Some((rc2, inc2, done2)) &&
      inc2 != entry &&
      inc2 != done2 &&
      done2 != second_id &&
      done2 != first.id &&
      done2 != inc1 &&
      blocks[done2].params.is_empty() &&
      cfg.get_predecessors(inc2) == [second_id] &&
      f.defining_inst(rc2) is Some(load2) &&
      second.instruction_ids().contains(load2.id) &&
      load2.opcode is Memory(LoadAt(I32, 0L)) &&
      heap_i32_address(f, load2) is Some((_, index2, _)) &&
      f.defining_inst(index2)
      is Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [header2], .. }) &&
      f.defining_inst(header2)
      is Some({ opcode: Scalar(IntBinary(Sub)), args: [p2, eight2], .. }) &&
      p2 == p1 &&
      is_constant(f, eight2, 8L) &&
      header_update(f, blocks[inc2], load2, true) == Some(done2) else {
      continue
    }
    let mut seen = false
    for id in first.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if id == load1.id {
        seen = true
        continue
      }
      if seen && !pure_address_op(inst.opcode) {
        seen = false
        break
      }
    }
    guard seen &&
      second
      .instruction_ids()
      .all(id => {
        id == load2.id ||
        pure_address_op(f.instruction_by_id(id).unwrap().opcode)
      }) &&
      branch_edges(first) is Some((cond1, yes1, [], no1, [])) &&
      yes1 == inc1 &&
      no1 == second_id else {
      continue
    }
    let inc2_block = blocks[inc2]
    let second_preds = cfg.get_predecessors(second_id)
    let exclusive_second = second_preds.length() == 2 &&
      second_preds.contains(first.id) &&
      second_preds.contains(inc1)
    let second_inst_ids = second.instruction_ids()
    let rc2_dependents : Set[Int32] = Set([rc2.id])
    for id in second_inst_ids {
      if id == load2.id {
        continue
      }
      let inst = f.instruction_by_id(id).unwrap()
      if inst.args.any(a => rc2_dependents.contains(a.id)) {
        for res in inst.results {
          rc2_dependents.insert(res.id)
        }
      }
    }
    let second_inst_set : Set[Int32] = Set::from_iter(second_inst_ids.iter())
    let needed_hoist_ids : Set[Int32] = Set([])
    let mut external_leak = false
    for idx = second_inst_ids.length() - 1; idx >= 0; idx = idx - 1 {
      let id = second_inst_ids[idx]
      let inst = f.instruction_by_id(id).unwrap()
      let has_external_use = inst.results.any(res => {
        uses.get(res.id).unwrap_or(0) >
        count_value_uses_in_block(f, second, res) +
        count_value_uses_in_block(f, inc2_block, res)
      })
      if has_external_use || needed_hoist_ids.contains(id) {
        if !exclusive_second ||
          id == load2.id ||
          inst.results.any(res => rc2_dependents.contains(res.id)) {
          external_leak = true
          break
        }
        needed_hoist_ids.insert(id)
        for arg in inst.args {
          if f.defining_inst(arg) is Some(def_inst) &&
            second_inst_set.contains(def_inst.id) {
            needed_hoist_ids.insert(def_inst.id)
          }
        }
      }
    }
    let hoistable : Array[@milkir.Inst] = []
    if !external_leak {
      for id in second_inst_ids {
        if needed_hoist_ids.contains(id) {
          hoistable.push(f.instruction_by_id(id).unwrap())
        }
      }
    }
    if !external_leak {
      for id in inc2_block.instruction_ids() {
        for res in f.instruction_by_id(id).unwrap().results {
          let internal = count_value_uses_in_block(f, inc2_block, res)
          if uses.get(res.id).unwrap_or(0) > internal {
            external_leak = true
            break
          }
        }
      }
    }
    if external_leak {
      continue
    }
    if !hoistable.is_empty() {
      let moved_ids : Set[Int32] = Set(hoistable.map(i => i.id))
      let first_insts = first
        .instruction_ids()
        .map(id => f.instruction_by_id(id).unwrap()) +
        hoistable
      let second_insts = second
        .instruction_ids()
        .filter(id => !moved_ids.contains(id))
        .map(id => f.instruction_by_id(id).unwrap())
      second.clear_instructions_for_move()
      first.set_instructions(first_insts)
      second.set_instructions(second_insts)
    }
    let inc_block = blocks[inc1]
    let mut store_inst : @milkir.Inst? = None
    for id in inc_block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if inst.opcode is Memory(StoreAt(I32, 0L)) {
        store_inst = Some(inst)
        break
      }
    }
    guard store_inst is Some(store) else { continue }
    let limit = f.new_value(I32)
    let saturates = f.new_value(I32)
    let step32 = f.new_value(I32)
    let step64 = f.new_value(I32)
    let step = f.new_value(I32)
    let sum = f.new_value(I32)
    let rewritten : Array[@milkir.Inst] = []
    for id in inc_block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if id == store.id {
        rewritten.push(f.new_inst(Scalar(IntConst(0x7fffffe0L)), [], [limit]))
        rewritten.push(
          f.new_inst(Scalar(IntCompare(Sge)), [rc1, limit], [saturates]),
        )
        rewritten.push(f.new_inst(Scalar(IntConst(32L)), [], [step32]))
        rewritten.push(f.new_inst(Scalar(IntConst(64L)), [], [step64]))
        rewritten.push(
          f.new_inst(Scalar(Select), [saturates, step32, step64], [step]),
        )
        rewritten.push(f.new_inst(Scalar(IntBinary(Add)), [rc1, step], [sum]))
        store.args[1] = sum
      }
      rewritten.push(inst)
    }
    inc_block.set_instructions(rewritten)
    inc_block.set_terminator(
      Jump(done2, []),
      metadata=inc_block.terminator_metadata(),
    )
    first.set_terminator(
      Brnz(cond1, inc1, done2),
      metadata=first.terminator_metadata(),
    )
    changed = true
    cfg = @milkir.CFG::build(f)
    uses = @generic.compute_use_counts(f)
  }
  changed
}
