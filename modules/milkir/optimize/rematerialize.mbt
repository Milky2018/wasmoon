///|
fn is_cheap_rematerializable_value(
  func : @milkir.Function,
  value : @milkir.Value,
) -> Bool {
  guard func.defining_inst(value) is Some(inst) else { return false }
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
  let uses = compute_use_counts(func)
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      if inst.results is [value] {
        defining_blocks[value.id] = block.id
      }
    }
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

  for block in func.blocks {
    let rewritten : Array[@milkir.Inst] = []
    fn sink(value : @milkir.Value) -> @milkir.Value {
      if value.id < 0 ||
        value.id >= original_value_count ||
        uses[value.id] != 1 ||
        defining_blocks[value.id] < 0 ||
        defining_blocks[value.id] == block.id ||
        !is_cheap_rematerializable_value(func, value) {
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
      rewritten.push(clone)
      result.mark_changed()
      localized
    }

    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      for index, operand in inst.operands {
        let replacement = sink(operand)
        if replacement.id != operand.id {
          inst.operands[index] = replacement
        }
      }
      rewritten.push(inst)
    }
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, sink) is Some(replacement) {
      block.set_terminator(replacement, metadata=block.terminator_metadata())
    }
    if rewritten.length() != block.instruction_ids().length() {
      block.set_instructions(rewritten)
    }
  }
  result
}
