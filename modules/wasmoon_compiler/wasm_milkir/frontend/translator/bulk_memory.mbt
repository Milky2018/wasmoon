///|
/// Revisit frontend runtime calls after inlining and constant propagation.
/// Runtime offsets are already normalized to i64 for either memory index type.
pub fn TranslationContext::specialize_bulk_memory(
  self : TranslationContext,
  func : @milkir.Function,
) -> Bool {
  guard self.memory_is_shared.get(0) == Some(false) &&
    !func.external_symbols.is_empty() else {
    return false
  }
  let symbols = self.embedding_env.wasm_runtime_symbols
  let copy = symbols.symbol_name(MemoryCopy)
  let fill = symbols.symbol_name(MemoryFill)
  guard func.external_symbols.any(s => s.name == copy || s.name == fill) else {
    return false
  }
  let builder = @milkir.FunctionBuilder::for_function(func)
  let env = FuncEnvironment(
    self.embedding_env,
    self.global_types,
    memory_is_shared=self.memory_is_shared,
  )
  let mut changed = false
  for block in func.blocks.copy() {
    let mut ids = block.instruction_ids()
    let term = block.terminator.unwrap()
    let mut saved_metadata = None
    for i in 0..<ids.length() {
      let id = ids[i]
      let call = func.instruction_at(id)
      let candidate = match (call.opcode, call.args) {
        (Call(Direct(s, _)), [vmctx, d, sidx, dst, src, n]) if s.name == copy &&
          builder.get_const_value(d) == Some(0L) &&
          builder.get_const_value(sidx) == Some(0L) =>
          Some((vmctx, dst, BulkSource::Copy(src), n))
        (Call(Direct(s, _)), [vmctx, d, dst, val, n]) if s.name == fill &&
          builder.get_const_value(d) == Some(0L) =>
          Some((vmctx, dst, Fill(val), n))
        _ => None
      }
      guard candidate is Some((vmctx, dst, source, n)) &&
        builder.get_const_value(n) is Some(size) &&
        size is (1L | 2L | 4L | 8L | 16L) else {
        if saved_metadata is Some(_) {
          builder.current_block().append_inst(call)
        }
        continue
      }
      if saved_metadata is None {
        // Snapshot the original layout only when a split will invalidate it.
        ids = ids.to_owned()[:]
        saved_metadata = Some(block.terminator_metadata())
        block.clear_instructions_for_move()
        for j in 0..<i {
          block.append_inst(func.instruction_at(ids[j]))
        }
        builder.switch_to_block(block)
      }
      let offset = for item in call.metadata {
        if item is SourceByteOffset(k) {
          break Some(k)
        }
      } nobreak {
        None
      }
      builder.set_source_byte_offset(offset) |> ignore
      let current = builder.current_block()
      let trap = builder.create_block()
      builder.switch_to_block(trap)
      builder.trap(MemoryOutOfBounds)
      builder.switch_to_block(current)
      env.emit_fixed_bulk(builder, vmctx, dst, source, size, trap~)
      func.discard_inst(call)
    }
    if saved_metadata is Some(metadata) {
      builder.current_block().set_terminator(term, metadata~)
      changed = true
    }
  }
  changed
}
