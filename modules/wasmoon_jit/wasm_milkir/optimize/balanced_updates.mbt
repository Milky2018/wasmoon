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
/// A previous successful read of this or a higher field proves that the
/// payload read cannot trap while the transient count is observable.
fn payload_covered(
  f : @milkir.Function,
  block : @milkir.Block,
  address : @milkir.Value,
  offset : Int64,
) -> Bool {
  for id in block.instruction_ids().rev_iter() {
    let inst = f.instruction_by_id(id).unwrap()
    if inst.opcode is Memory(LoadAt(I32, off)) {
      if off >= offset &&
        off <= 0xffffffffL &&
        @generic.same_address_expression(f, inst.args[0], address, 6) {
        return true
      }
    } else if !pure_address_op(inst.opcode) {
      return false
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
    let mut pristine = true
    for id in first.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if id == load.id {
        seen = true
      }
      if !pure_address_op(inst.opcode) &&
        !(inst.opcode is Memory(LoadAt(I32, _))) {
        pristine = false
        if seen {
          seen = false
          break
        }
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
        payload_covered(f, first, inst.args[0], off) ||
        (
          pristine &&
          first.id != entry &&
          !preds.is_empty() &&
          preds.all(pred => payload_covered(f, blocks[pred], inst.args[0], off))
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
