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

  for block in func.blocks {
    let ids = block.instruction_ids()
    let mut rewritten : Array[@milkir.Inst]? = None
    let pending_clones : Array[@milkir.Inst] = []
    fn sink(value : @milkir.Value) -> @milkir.Value {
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
      pending_clones.push(clone)
      result.mark_changed()
      localized
    }

    for inst_index, inst_id in ids {
      let inst = func.instruction_by_id(inst_id).unwrap()
      for index, operand in inst.operands {
        let replacement = sink(operand)
        if replacement.id != operand.id {
          inst.operands[index] = replacement
        }
      }
      if !pending_clones.is_empty() {
        let output = match rewritten {
          Some(existing) => existing
          None => {
            let prefix = Array::makei(inst_index, i => {
              func.instruction_by_id(ids[i]).unwrap()
            })
            rewritten = Some(prefix)
            prefix
          }
        }
        for clone in pending_clones {
          output.push(clone)
        }
        pending_clones.clear()
      }
      if rewritten is Some(output) {
        output.push(inst)
      }
    }
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, sink) is Some(replacement) {
      if !pending_clones.is_empty() {
        let output = match rewritten {
          Some(existing) => existing
          None => {
            let prefix = Array::makei(ids.length(), i => {
              func.instruction_by_id(ids[i]).unwrap()
            })
            rewritten = Some(prefix)
            prefix
          }
        }
        for clone in pending_clones {
          output.push(clone)
        }
        pending_clones.clear()
      }
      block.set_terminator(replacement, metadata=block.terminator_metadata())
    }
    if rewritten is Some(output) {
      block.set_instructions(output)
    }
  }
  result
}
