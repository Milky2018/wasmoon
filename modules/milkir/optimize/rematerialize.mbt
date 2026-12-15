///|
fn is_cheap_rematerializable_inst(
  func : @milkir.Function,
  inst : @milkir.Inst,
) -> Bool {
  if is_cheap_rematerializable_constant(inst) {
    return true
  }
  match (inst.opcode, inst.operands) {
    (Scalar(Convert(UnsignedExtend)), [source]) =>
      match func.defining_inst(source) {
        Some(source_inst) => is_cheap_rematerializable_constant(source_inst)
        None => false
      }
    _ => false
  }
}

///|
fn sink_single_use_materializations(
  func : @milkir.Function,
  analysis~ : FunctionAnalysis? = None,
) -> OptResult {
  let result = OptResult()
  if func.blocks.length() < 2 {
    return result
  }
  let original_value_count = func.next_value_id
  let defining_blocks = Array::make(original_value_count, -1)
  let sinkable = Array::make(original_value_count, false)
  let uses = compute_use_counts(func)
  let mut any_sinkable = false
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      if inst.results is [value] {
        defining_blocks[value.id] = block.id
        if uses[value.id] == 1 && is_cheap_rematerializable_inst(func, inst) {
          sinkable[value.id] = true
          any_sinkable = true
        }
      }
    }
  }
  if !any_sinkable {
    return result
  }

  let mut depths : Array[Int32]? = None
  fn loop_depths() -> Array[Int32] {
    if depths is Some(known) {
      return known
    }
    let loops = match analysis {
      Some(graph) => graph.natural_loops()
      None => @milkir.CFG::build(func).find_loops()
    }
    let known = Array::make(func.next_block_id, 0)
    for loop_ in loops {
      for block in loop_.blocks {
        known[block] += 1
      }
    }
    depths = Some(known)
    known
  }

  // set_instructions copies the IDs, so all blocks can reuse this buffer.
  let rewritten : Array[@milkir.Inst] = []
  fn sink(
    value : @milkir.Value,
    block : @milkir.Block,
    prefix_len : Int32,
  ) -> @milkir.Value {
    if value.id < 0 ||
      value.id >= original_value_count ||
      !sinkable[value.id] ||
      defining_blocks[value.id] < 0 ||
      defining_blocks[value.id] == block.id {
      return value
    }
    // Avoid repeating a materialization that LICM moved out of a loop.
    let depth = loop_depths()
    if depth[block.id] > depth[defining_blocks[value.id]] {
      return value
    }
    guard func.defining_inst(value) is Some(definition) else { return value }
    let localized = func.new_value(value.ty)
    let clone = func.new_inst(definition.opcode, definition.operands.copy(), [
      localized,
    ])
    for metadata in definition.metadata {
      clone.add_metadata(metadata)
    }
    if rewritten.is_empty() {
      for id in block.instruction_ids()[:prefix_len] {
        rewritten.push(func.instruction_by_id(id).unwrap())
      }
    }
    rewritten.push(clone)
    result.mark_changed()
    localized
  }

  // Share one callback across terminators instead of capturing each block.
  let mut term_block = func.blocks[0]
  let sink_term_operand = value => {
    sink(value, term_block, term_block.instruction_count())
  }
  for block in func.blocks {
    let ids = block.instruction_ids()
    for inst_index, inst_id in ids {
      let inst = func.instruction_by_id(inst_id).unwrap()
      for index, operand in inst.operands {
        let replacement = sink(operand, block, inst_index)
        if replacement.id != operand.id {
          inst.operands[index] = replacement
        }
      }
      if !rewritten.is_empty() {
        rewritten.push(inst)
      }
    }
    term_block = block
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, sink_term_operand) is Some(replacement) {
      block.set_terminator(replacement, metadata=block.terminator_metadata())
    }
    if !rewritten.is_empty() {
      block.set_instructions(rewritten)
      rewritten.clear()
    }
  }
  result
}
