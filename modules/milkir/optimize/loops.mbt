// ============ Loop Invariant Code Motion (LICM) ============

///|
fn can_hoist_short_loop_global_value(
  func : @milkir.Function,
  inst : @milkir.Inst,
  loop_has_call : Bool,
  loop_may_write_context : Bool,
) -> Bool {
  if loop_has_call {
    return false
  }
  match inst.opcode {
    GlobalValue(global_value) =>
      match func.global_value_data(global_value) {
        Some(ContextField(_, Stable, _)) => true
        Some(ContextField(_, Mutable, _)) => !loop_may_write_context
        _ => false
      }
    _ => false
  }
}

///|
fn short_loop_effect_flags(
  func : @milkir.Function,
  blocks : ArrayView[@milkir.Block],
) -> (Bool, Bool) {
  let mut has_call = false
  let mut may_write_context = false
  for block in blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      match inst.opcode {
        Call(_) | Ext(_, _) => {
          has_call = true
          may_write_context = true
        }
        _ =>
          if opcode_semantics(inst.opcode).memory is (Write | Unknown) {
            may_write_context = true
          }
      }
    }
  }
  (has_call, may_write_context)
}

///|
/// The default JIT visits short 1-block and 2-block natural loops once. Pure
/// arithmetic and stable context fields can run in the unique entry predecessor
/// without full memory analysis or a new CFG.
fn hoist_single_block_arithmetic(
  func : @milkir.Function,
  analysis : FunctionAnalysis,
) -> Bool {
  let mut definitions : Array[Int32]? = None
  let mut changed = false
  for header in func.blocks {
    guard header.id != 0 &&
      analysis.cfg.get_predecessors(header.id) is [first, second] else {
      continue
    }
    let loop_shape : (Int32, Array[@milkir.Block])? = if (first == header.id) !=
      (second == header.id) {
      if header.instruction_count() <= 128 {
        let entry = if first == header.id { second } else { first }
        Some((entry, [header]))
      } else {
        None
      }
    } else {
      let candidate = if first != 0 &&
        analysis.dominance.dominates(header.id, first) &&
        !analysis.dominance.dominates(header.id, second) &&
        analysis.cfg.get_predecessors(first) == [header.id] {
        Some((second, first))
      } else if second != 0 &&
        analysis.dominance.dominates(header.id, second) &&
        !analysis.dominance.dominates(header.id, first) &&
        analysis.cfg.get_predecessors(second) == [header.id] {
        Some((first, second))
      } else {
        None
      }
      match candidate {
        Some((entry, body_id)) =>
          if entry != body_id && analysis.dominance.dominates(entry, header.id) {
            let body = func.blocks[analysis.block_idx[body_id]]
            if header.instruction_count() + body.instruction_count() <= 128 {
              Some((entry, [header, body]))
            } else {
              None
            }
          } else {
            None
          }
        None => None
      }
    }
    guard loop_shape is Some((entry, loop_blocks)) else { continue }
    if definitions is None {
      definitions = Some(loop_definition_blocks(func))
    }
    let defined_in = definitions.unwrap()
    let preheader = func.blocks[analysis.block_idx[entry]]
    let (has_call, may_write_context) = short_loop_effect_flags(
      func, loop_blocks,
    )
    if loop_blocks.length() > 1 && has_call {
      continue
    }
    for loop_block in loop_blocks {
      let mut i = 0
      while i < loop_block.instruction_count() {
        let inst = func
          .instruction_by_id(loop_block.instruction_ids()[i])
          .unwrap()
        let can_hoist_op = (
            inst.opcode is (Scalar(_) | Vector(_)) &&
            opcode_semantics(inst.opcode).can_stage_as_pure_candidate()
          ) ||
          can_hoist_short_loop_global_value(
            func, inst, has_call, may_write_context,
          )
        if can_hoist_op &&
          inst.operands.all(value => {
            let def_block = defined_in[value.id]
            !loop_blocks.any(b => b.id == def_block)
          }) {
          loop_block.take_inst_at(i) |> ignore
          preheader.append_inst(inst)
          for value in inst.results {
            defined_in[value.id] = entry
          }
          changed = true
        } else {
          i += 1
        }
      }
    }
  }
  changed
}

///|
/// Loop Invariant Code Motion
/// Moves loop-invariant computations out of loops to the preheader
pub fn hoist_loop_invariants(
  func : @milkir.Function,
  guard_entries~ : Bool = false,
) -> OptResult {
  let result = OptResult()
  // Rebuild only when an entry guard changes the CFG. Re-running a complete
  // scalar pipeline between placements can sink the same cheap constants
  // back into the loop and make instruction motion oscillate indefinitely.
  for _ in 0..<(if guard_entries { 16 } else { 1 }) {
    let cfg = @milkir.CFG::build(func)
    let loops = cfg.find_loops()
    if loops.is_empty() {
      break
    }
    let (placement, rebuild) = hoist_loop_invariants_once(
      func,
      cfg,
      loops,
      loop_definition_blocks(func),
      guard_entries~,
    )
    if placement.changed {
      result.mark_changed()
    }
    if !rebuild {
      break
    }
  }
  result
}

///|
fn hoist_loop_invariants_once(
  func : @milkir.Function,
  cfg : @milkir.CFG,
  loops : Array[@milkir.Loop],
  value_to_block : Array[Int32],
  guard_entries~ : Bool,
) -> (OptResult, Bool) {
  let result = OptResult()

  // Process each loop
  for loop_ in loops {
    let header_reads = if guard_entries {
      first_iteration_invariants(func, loop_, value_to_block, header_only=true)
    } else {
      Map([])
    }
    let body_reads = if guard_entries && header_reads.is_empty() {
      first_iteration_invariants(func, loop_, value_to_block)
    } else {
      Map([])
    }
    if (!header_reads.is_empty() || !body_reads.is_empty()) &&
      merge_loop_entries(func, cfg, loop_) {
      result.mark_changed()
      return (result, true)
    }
    // Find preheader - the unique predecessor outside the loop
    if cfg.get_loop_preheader(loop_) is Some(preheader_id) {
      // Find preheader block
      let preheader_block = func.blocks
        .iter()
        .find_first(block => block.id == preheader_id)
      if preheader_block is Some(preheader) {
        // Find loop-invariant instructions and move them
        let guarded = if !body_reads.is_empty() {
          guard_loop_entry(func, loop_, preheader, value_to_block)
        } else {
          None
        }
        let hoisted = hoist_from_loop(
          func,
          loop_,
          guarded.unwrap_or(preheader),
          value_to_block,
          if guarded is Some(_) {
            body_reads
          } else {
            header_reads
          },
        )
        if hoisted || guarded is Some(_) {
          result.mark_changed()
        }
        // A new guard changes nesting/preheaders. Rebuild CFG and definition
        // facts before processing another loop, rather than trusting stale sets.
        if guarded is Some(_) {
          return (result, true)
        }
      }
    }
  }
  (result, false)
}

///|
/// Check if a value is defined outside the loop
fn is_defined_outside_loop(
  value_id : Int32,
  loop_ : @milkir.Loop,
  value_to_block : Array[Int32],
) -> Bool {
  match value_to_block.get(value_id).unwrap_or(-1) {
    -2 => !loop_.contains(0)
    -1 => true
    block_id => !loop_.contains(block_id)
  }
}

///|
/// Check if an instruction is loop-invariant
/// An instruction is loop-invariant if:
/// 1. It has no observable effects and cannot trap
/// 2. All its operands are either defined outside the loop or are loop-invariant
fn is_loop_invariant(
  inst : @milkir.Inst,
  loop_ : @milkir.Loop,
  value_to_block : Array[Int32],
  invariant_values : @hashmap.HashMap[Int32, Bool],
  memory : LoopMemoryFacts,
  func : @milkir.Function,
  first_iteration~ : Bool = false,
) -> Bool {
  // Instructions with observable effects or traps cannot be hoisted.
  let admitted_load = memory.readable[inst.id]
  let semantics = opcode_semantics(inst.opcode)
  let first_read = first_iteration &&
    semantics.memory is Read &&
    !semantics.other_observable_effect
  if semantics.must_preserve_if_unused() && !admitted_load && !first_read {
    return false
  }

  let read_region = if admitted_load {
    match inst.args.get(0) {
      Some(base) => memory.pointers[base.id]
      None => None
    }
  } else {
    match inst.opcode {
      GlobalValue(global_value) =>
        match func.global_value_data(global_value) {
          Some(ContextField(_, Mutable, _)) => Some(Context)
          Some(ContextField(_, Stable, _)) =>
            if memory.effects_in_loop(func, loop_).writes_all {
              return false
            } else {
              None
            }
          _ => None
        }
      Ext(extension, _) =>
        match extension.effects {
          Some(effects) => effects.read
          None => None
        }
      Memory(
        Load(_)
        | LoadNarrow(_, _, _)
        | LoadAt(_, _)
        | LoadNarrowAt(_, _, _, _),
      ) =>
        inst.args.get(0).map(base => memory.pointers[base.id].unwrap_or(Other))
      _ => None
    }
  }
  if (admitted_load || first_read) && read_region is None {
    return false
  }
  let address_dependent = @analysis.depends_on_addresses(inst)
  if read_region is Some(_) || address_dependent {
    let effects = memory.effects_in_loop(func, loop_)
    if (address_dependent && effects.invalidates_addresses) ||
      (first_read && read_region == Some(Other) && !effects.writes.is_empty()) ||
      (read_region is Some(region) && effects.blocks_read(region)) {
      return false
    }
  }

  // Check all operands
  for op in inst.operands {
    let outside = is_defined_outside_loop(op.id, loop_, value_to_block)
    let invariant = invariant_values.get(op.id).unwrap_or(false)
    if !outside && !invariant {
      return false
    }
  }
  true
}

///|
/// Hoist loop-invariant instructions from a loop to its preheader
/// Returns true if any instructions were hoisted
fn hoist_from_loop(
  func : @milkir.Function,
  loop_ : @milkir.Loop,
  preheader : @milkir.Block,
  value_to_block : Array[Int32],
  first_iteration : Map[Int32, Bool],
) -> Bool {
  let mut any_hoisted = false
  let memory = LoopMemoryFacts::new(func)
  let invariant_values : @hashmap.HashMap[Int32, Bool] = HashMap([])

  // Iterate until no more invariants found
  let mut changed = true
  while changed {
    changed = false

    // Check each block in the loop
    for block_id in loop_.blocks {
      // Find the block
      for block in func.blocks {
        if block.id == block_id {
          // Check each instruction
          let mut i = 0
          while i < block.instruction_ids().length() {
            let inst = func
              .instruction_by_id(block.instruction_ids()[i])
              .unwrap()

            // Skip if already marked or has no result
            let already_invariant = match inst.first_result() {
              Some(v) => invariant_values.get(v.id).unwrap_or(false)
              None => true
            }
            if !already_invariant &&
              is_loop_invariant(
                inst,
                loop_,
                value_to_block,
                invariant_values,
                memory,
                func,
                first_iteration=first_iteration.contains(inst.id),
              ) {
              // Mark result as invariant
              if inst.first_result() is Some(v) {
                invariant_values.set(v.id, true)
              }

              // Move instruction to preheader (before terminator)
              block.take_inst_at(i) |> ignore
              preheader.append_inst(inst)

              // Update value_to_block
              for value in inst.results {
                value_to_block[value.id] = preheader.id
              }
              any_hoisted = true
              changed = true
              // Don't increment i since we removed current element
            } else {
              i = i + 1
            }
          }
          break
        }
      }
    }
  }
  any_hoisted
}

// ============ Strength Reduction ============

///|
/// Strength Reduction
/// Replaces expensive operations with cheaper equivalents
/// Examples: multiplication by power of 2 -> shift, division by power of 2 -> shift
fn reduce_strength(func : @milkir.Function) -> OptResult {
  let result = OptResult()

  // Build constant map
  let constants : @hashmap.HashMap[Int32, ConstValue] = HashMap([])
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      if inst.opcode is Scalar(IntConst(v)) && inst.first_result() is Some(r) {
        if r.ty is I32 {
          constants.set(r.id, I32(v.to_int()))
        } else {
          constants.set(r.id, I64(v))
        }
      }
    }
  }

  // Apply strength reduction
  for block in func.blocks {
    let rewritten : Array[@milkir.Inst] = []
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_by_id(inst_id).unwrap()
      match inst.opcode {
        // Multiplication by power of 2 -> left shift
        Scalar(IntBinary(Mul)) =>
          if inst.operands.length() == 2 {
            let (const_idx, shift_amount) = find_power_of_two_operand(
              inst.operands,
              constants,
            )
            if const_idx >= 0 && shift_amount >= 0 {
              // Save the non-constant operand before modifying
              let other_idx = if const_idx == 0 { 1 } else { 0 }
              let other_operand = inst.operands[other_idx]
              let const_operand = inst.operands[const_idx]
              let shift_operand = append_iconst(
                rewritten,
                func,
                const_operand.ty,
                shift_amount.to_int64(),
              )
              // Replace imul with ishl
              inst.set_opcode(Scalar(IntBinary(ShiftLeft)))
              inst.operands.clear()
              inst.operands.push(other_operand)
              inst.operands.push(shift_operand)
              result.mark_changed()
            }
          }
        // Division by power of 2 -> right shift (for unsigned)
        Scalar(IntBinary(UnsignedDiv)) =>
          if inst.operands.length() == 2 {
            let (const_idx, shift_amount) = find_power_of_two_operand(
              inst.operands,
              constants,
            )
            if const_idx == 1 && shift_amount >= 0 {
              let dividend = inst.operands[0]
              let divisor = inst.operands[1]
              let shift_operand = append_iconst(
                rewritten,
                func,
                divisor.ty,
                shift_amount.to_int64(),
              )
              // Only reduce if divisor is constant power of 2
              // Replace udiv with ushr (logical right shift)
              inst.set_opcode(Scalar(IntBinary(UnsignedShiftRight)))
              inst.operands.clear()
              inst.operands.push(dividend)
              inst.operands.push(shift_operand)
              result.mark_changed()
            }
          }
        // Modulo by power of 2 -> bitwise AND
        Scalar(IntBinary(UnsignedRem)) =>
          if inst.operands.length() == 2 {
            let (const_idx, shift_amount) = find_power_of_two_operand(
              inst.operands,
              constants,
            )
            if const_idx == 1 &&
              shift_amount >= 0 &&
              power_of_two_mask(inst.operands[1], constants) is Some(mask) {
              let dividend = inst.operands[0]
              let divisor = inst.operands[1]
              let mask_operand = append_iconst(
                rewritten,
                func,
                divisor.ty,
                mask,
              )
              // x % (2^n) == x & (2^n - 1)
              inst.set_opcode(Scalar(IntBinary(And)))
              inst.operands.clear()
              inst.operands.push(dividend)
              inst.operands.push(mask_operand)
              result.mark_changed()
            }
          }
        _ => ()
      }
      rewritten.push(inst)
    }
    block.set_instructions(rewritten)
  }
  result
}

///|
fn append_iconst(
  instructions : Array[@milkir.Inst],
  func : @milkir.Function,
  ty : @milkir.Type,
  value : Int64,
) -> @milkir.Value {
  let result = func.new_value(ty)
  instructions.push(func.new_inst(Scalar(IntConst(value)), [], [result]))
  result
}

///|
fn power_of_two_mask(
  value : @milkir.Value,
  constants : @hashmap.HashMap[Int32, ConstValue],
) -> Int64? {
  match constants.get(value.id) {
    Some(I32(v)) => Some((v - 1).to_int64())
    Some(I64(v)) => Some(v - 1L)
    _ => None
  }
}

///|
/// Find an operand that is a power of 2, returns (operand_index, log2_value) or (-1, -1)
fn find_power_of_two_operand(
  operands : Array[@milkir.Value],
  constants : @hashmap.HashMap[Int32, ConstValue],
) -> (Int32, Int32) {
  for i, op in operands {
    match constants.get(op.id) {
      Some(I32(v)) => if v > 0 && is_power_of_two(v) { return (i, log2_int(v)) }
      Some(I64(v)) =>
        if v > 0L && is_power_of_two_64(v) {
          return (i, log2_int64(v))
        }
      _ => ()
    }
  }
  (-1, -1)
}

///|
/// Check if an integer is a power of 2
fn is_power_of_two(n : Int32) -> Bool {
  n > 0 && (n & (n - 1)) == 0
}

///|
/// Check if a 64-bit integer is a power of 2
fn is_power_of_two_64(n : Int64) -> Bool {
  n > 0L && (n & (n - 1L)) == 0L
}

///|
/// Compute log2 of a power of 2
fn log2_int(n : Int32) -> Int32 {
  let mut v = n
  let mut r = 0
  while v > 1 {
    v = v / 2
    r = r + 1
  }
  r
}

///|
/// Compute log2 of a 64-bit power of 2
fn log2_int64(n : Int64) -> Int32 {
  let mut v = n
  let mut r = 0
  while v > 1L {
    v = v / 2L
    r = r + 1
  }
  r
}
