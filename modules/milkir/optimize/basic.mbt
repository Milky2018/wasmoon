// IR Optimization Passes
// Implements target-independent optimizations on the high-level IR

///|
/// Result of an optimization pass
#derive(Eq)
pub struct OptResult {
  mut changed : Bool // Whether the IR was modified
}

///|
fn OptResult::OptResult() -> OptResult {
  { changed: false, }
}

///|
/// Mark that the IR was changed
fn OptResult::mark_changed(self : OptResult) -> Unit {
  self.changed = true
}

// ============ Dead Code Elimination ============

///|
/// Dead Code Elimination (DCE)
/// Removes instructions whose results are never used
fn eliminate_dead_code(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  let use_counts = compute_use_counts(func)
  let dead_insts = FixedArray::make(func.next_inst_id, false)
  let worklist : Array[@milkir.Inst] = []
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      match inst.results {
        [] => continue
        [value] => if use_counts[value.id] != 0 { continue }
        results => if results.any(v => use_counts[v.id] != 0) { continue }
      }
      if !opcode_semantics(inst.opcode).must_preserve_if_unused() {
        dead_insts[inst.id] = true
        worklist.push(inst)
        result.mark_changed()
      }
    }
  }
  while worklist.pop() is Some(inst) {
    for operand in inst.operands {
      let count = use_counts[operand.id]
      if count > 0 {
        let remaining = count - 1
        use_counts[operand.id] = remaining
        if remaining == 0 && func.defining_inst(operand) is Some(definition) {
          if !dead_insts[definition.id] &&
            definition.results.all(value => use_counts[value.id] == 0) &&
            !opcode_semantics(definition.opcode).must_preserve_if_unused() {
            dead_insts[definition.id] = true
            worklist.push(definition)
            result.mark_changed()
          }
        }
      }
    }
  }
  if result.changed {
    let keep = (inst_id : Int32) => !dead_insts[inst_id]
    for block in func.blocks {
      block.retain_instruction_ids(keep)
    }
  }
  result
}

// ============ Constant Folding ============

///|
/// Constant Folding
/// Evaluates constant expressions at compile time using the acyclic folding rules
fn fold_constants(func : @milkir.Function, has_copy : Ref[Bool]) -> OptResult {
  let result = OptResult()
  if fold_linear_constants(func, has_copy) {
    result.mark_changed()
  }
  result
}

// ============ Copy Propagation ============

///|
/// Alias/copy canonicalization pass.
/// Resolves visible copy chains along the dominator tree and rewrites operands
/// to canonical values (Cranelift analogue: `resolve_all_aliases()`).
pub fn canonicalize_aliases(func : @milkir.Function) -> OptResult {
  canonicalize_aliases_with_analysis(func, None)
}

///|
fn canonicalize_aliases_with_analysis(
  func : @milkir.Function,
  known_analysis : FunctionAnalysis?,
  has_copy? : Bool,
) -> OptResult {
  let result = OptResult()
  if !has_copy.unwrap_or_else(() => {
      func.blocks.any(block => {
        block
        .instruction_ids()
        .any(id => func.instruction_at(id).opcode is Scalar(Copy))
      })
    }) {
    return result
  }
  let analysis = match known_analysis {
    Some(existing) => existing
    None => FunctionAnalysis::build(func)
  }
  // Active alias environment for the current dominator-tree path.
  let aliases : Array[@milkir.Value?] = Array::make(func.next_value_id, None)
  let alias_stack : Array[Int32] = []
  fn enter(block_id : Int32) -> (Int32, Bool) {
    let idx = analysis.block_idx[block_id]
    let block = func.blocks[idx]
    // Record stack depth so aliases introduced in this block pop on exit.
    let marker = alias_stack.length()
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      // Canonicalize operands through currently visible alias chain.
      for i, op in inst.operands {
        guard aliases[op.id] is Some(source) else { continue }
        let resolved = resolve_copy(source, aliases)
        if resolved.id != op.id {
          inst.operands[i] = resolved
          result.mark_changed()
        }
      }
      // If this instruction defines a copy, make its destination an alias.
      if inst.opcode is Scalar(Copy) &&
        inst.first_result() is Some(dest) &&
        inst.operands.length() > 0 {
        aliases[dest.id] = Some(inst.operands[0])
        alias_stack.push(dest.id)
      }
    }
    // Canonicalize terminator operands as well.
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, value => resolve_copy(value, aliases))
      is Some(updated) {
      block.set_terminator(updated, metadata=block.terminator_metadata())
      result.mark_changed()
    }
    (marker, true)
  }

  // Walk dominated children, then pop this block's aliases.
  if analysis.cfg.is_valid(0) {
    @milkir.visit_dominator_tree(analysis.domtree, 0, enter, fn(marker) {
      while alias_stack.length() > marker {
        aliases[alias_stack.pop().unwrap()] = None
      }
    })
  }
  result
}

///|
/// Resolve a value through copy chain
fn resolve_copy(
  v : @milkir.Value,
  copies : Array[@milkir.Value?],
) -> @milkir.Value {
  let mut current = v
  while copies[current.id] is Some(source) {
    current = source
  }
  current
}
