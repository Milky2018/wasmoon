///|
/// A single integer constant or width conversion can be evaluated on either
/// edge. Keep all other work, including trapping instructions, conditional.
fn select_arm(
  func : @milkir.Function,
  arm : @milkir.Block,
) -> (Int32, @milkir.Value)? {
  guard arm.params.is_empty() && arm.terminator is Some(Jump(join, [value])) else {
    return None
  }
  match arm.instruction_count() {
    0 => Some((join, value))
    1 if func.block_instruction_at(arm, 0) is Some(inst) &&
      inst.results is [v] &&
      v == value &&
      inst.opcode
      is Scalar(
        IntConst(_)
        | Convert(IntReduce | SignedExtend | UnsignedExtend),
      ) => Some((join, value))
    _ => None
  }
}

///|
fn convert_integer_diamonds(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  guard func.blocks.length() >= 4 else { return result }
  let index = build_block_index_array(func)
  let predecessors = Array::make(func.next_block_id, 0)
  for block in func.blocks {
    if block.terminator is Some(term) {
      for target in term.targets() {
        predecessors[target] += 1
      }
    }
  }
  let removed = Array::make(func.next_block_id, false)
  for head in func.blocks {
    guard !removed[head.id] &&
      conditional_edges(head, true) is Some((cond, yes, [], no, [])) &&
      yes != no &&
      yes != head.id &&
      no != head.id &&
      yes != 0 &&
      no != 0 &&
      predecessors[yes] == 1 &&
      predecessors[no] == 1 else {
      continue
    }
    let t = func.blocks[index[yes]]
    let f = func.blocks[index[no]]
    guard select_arm(func, t) is Some((join, a)) &&
      select_arm(func, f) is Some((other, b)) &&
      other == join &&
      a.ty is (I32 | I64) &&
      a.ty == b.ty else {
      continue
    }
    for arm in [t, f] {
      for id in arm.instruction_ids() {
        head.append_inst(func.instruction_by_id(id).unwrap())
      }
      arm.clear_instructions_for_move()
      removed[arm.id] = true
    }
    let value = func.new_value(a.ty)
    head.append_inst(func.new_inst(Scalar(Select), [cond, a, b], [value]))
    head.set_terminator(
      Jump(join, [value]),
      metadata=head.terminator_metadata(),
    )
    result.mark_changed()
  }
  if result.changed {
    func.retain_blocks(block => !removed[block.id])
  }
  result
}
