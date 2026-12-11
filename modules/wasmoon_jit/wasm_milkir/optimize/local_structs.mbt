///|
priv struct LocalStruct {
  object : @milkir.Value
  type_index : Int32
  fields : Array[@milkir.Value]
  block : Int32
}

///|
fn terminator_values(term : @milkir.Terminator) -> Array[@milkir.Value] {
  match term {
    Jump(_, args) | Return(args) => args
    Branch(condition, _, left, _, right) => [condition] + left + right
    Brz(condition, _, _) | Brnz(condition, _, _) => [condition]
    BrTable(index, _, _) => [index]
    Trap(_, _) | TrapExit(_) => []
  }
}

///|
/// Scalarize private scalar and GC-reference boxes, keeping their allocation.
/// Only allocations with direct field uses are admitted. Passing
/// the reference through a call, copy, phi, return or any other operation
/// rejects the candidate; no alias or interprocedural assumptions are needed.
fn promote_local_structs(function : @milkir.Function) -> Bool {
  guard function.blocks.get(0) is Some(entry) else { return false }
  let cfg = @milkir.CFG::build(function)
  if !cfg.get_predecessors(entry.id).is_empty() ||
    cfg.reverse_postorder().length() != function.blocks.length() {
    return false
  }
  let switches : Array[Int32] = []
  let table_targets : Set[Int32] = Set([])
  for block in function.blocks {
    if block.terminator is Some(BrTable(_, targets, default_target)) {
      switches.push(block.id)
      table_targets.insert(default_target) |> ignore
      for id in targets {
        table_targets.insert(id) |> ignore
      }
    }
  }
  let candidates : Array[LocalStruct] = []
  let mut field_count = 0
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      if field_count < 16 &&
        @wasm_milkir.decode_opcode(inst.opcode) is Some(StructNew(type_index)) &&
        !inst.args.is_empty() &&
        inst.args.length() <= 16 - field_count &&
        inst.args.all(v => v.ty is (I32 | I64 | F32 | F64 | Ref)) &&
        inst.results is [object] {
        candidates.push({
          object,
          type_index,
          fields: inst.args.copy(),
          block: block.id,
        })
        field_count += inst.args.length()
      }
    }
  }
  if candidates.is_empty() || function.blocks.length() > 4096 / field_count {
    return false
  }
  let indexes : Map[Int32, Int32] = Map([])
  for index, candidate in candidates {
    indexes[candidate.object.id] = index
  }
  let eligible = Array::make(candidates.length(), true)
  // Every field access is dominated by its allocation. If a switch can be
  // reached without that allocation, every path from it to an access must
  // execute the allocation and reset the field. Its edges need no field SSA.
  if !switches.is_empty() {
    let dom = cfg.compute_dominance()
    for i, candidate in candidates {
      eligible[i] = !switches.any(id => dom.dominates(candidate.block, id))
    }
  }
  let reads = Array::make(candidates.length(), false)
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      for operand_index, operand in inst.args {
        if indexes.get(operand.id) is Some(index) {
          let candidate = candidates[index]
          if operand_index != 0 {
            eligible[index] = false
            continue
          }
          match @wasm_milkir.decode_opcode(inst.opcode) {
            Some(StructGet(type_index, field)) =>
              if type_index == candidate.type_index &&
                inst.results is [result] &&
                candidate.fields.get(field) is Some(initial) &&
                result.ty == initial.ty {
                reads[index] = true
              } else {
                eligible[index] = false
              }
            Some(StructSet(type_index, field)) =>
              if type_index != candidate.type_index ||
                candidate.fields.get(field) is None {
                eligible[index] = false
              }
            _ => eligible[index] = false
          }
        }
      }
    }
    if block.terminator is Some(term) {
      for value in terminator_values(term) {
        if indexes.get(value.id) is Some(index) {
          eligible[index] = false
        }
      }
    }
  }
  let fields : Array[@milkir.Value] = []
  indexes.clear()
  for index, candidate in candidates {
    if eligible[index] && reads[index] {
      indexes[candidate.object.id] = fields.length()
      fields.append(candidate.fields)
    }
  }
  if fields.is_empty() {
    return false
  }
  // Incoming state before a box's allocation is unobservable: the verified
  // reference definition dominates every admitted use. Reset at the allocation
  // itself, so conditional allocations and repeated loop executions never
  // inherit another dynamic object's state. Keep the allocation and its traps.
  let seeds : Array[@milkir.Value] = []
  let prefix : Array[@milkir.Inst] = []
  for field in fields {
    let value = function.new_value(field.ty)
    let zero : @milkir.ScalarOp = match field.ty {
      F32 => FloatConst32(0)
      F64 => FloatConst64(0)
      _ => IntConst(0L)
    }
    prefix.push(function.new_inst(Scalar(zero), [], [value]))
    seeds.push(value)
  }
  let entry_instructions = function
    .block_instruction_ids(entry)
    .map(id => function.instruction_by_id(id).unwrap())
  entry.set_instructions(prefix + entry_instructions)
  let parameters : Map[Int32, Array[@milkir.Value]] = Map([])
  for block in function.blocks {
    if block.id != entry.id && !table_targets.contains(block.id) {
      parameters[block.id] = fields.map(field => {
        function.append_block_param(block, field.ty)
      })
    }
  }
  for block in function.blocks {
    let current = if block.id == entry.id || table_targets.contains(block.id) {
      seeds.copy()
    } else {
      parameters[block.id].copy()
    }
    let removed : Map[Int32, Bool] = Map([])
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      if @wasm_milkir.decode_opcode(inst.opcode) is Some(StructNew(_)) &&
        inst.results is [object] &&
        indexes.get(object.id) is Some(index) {
        for j, initial in inst.args {
          current[index + j] = initial
        }
      }
      if inst.args.get(0) is Some(object) &&
        indexes.get(object.id) is Some(index) {
        match @wasm_milkir.decode_opcode(inst.opcode) {
          Some(StructGet(_, field)) => {
            inst.args.clear()
            inst.args.push(current[index + field])
            inst.set_opcode(Scalar(Copy))
          }
          Some(StructSet(_, field)) => {
            current[index + field] = inst.args[1]
            removed[id] = true
          }
          _ => ()
        }
      }
    }
    block.retain_instruction_ids(id => !removed.contains(id))
    if block.terminator is Some(term) {
      fn args_for(
        target : Int32,
        args : Array[@milkir.Value],
      ) -> Array[@milkir.Value] {
        if table_targets.contains(target) {
          args
        } else {
          args + current
        }
      }
      let rewritten : @milkir.Terminator = match term {
        Jump(target, args) => Jump(target, args_for(target, args))
        Branch(condition, left, left_args, right, right_args) =>
          Branch(
            condition,
            left,
            args_for(left, left_args),
            right,
            args_for(right, right_args),
          )
        Brz(condition, left, right) =>
          Branch(
            condition,
            right,
            args_for(right, []),
            left,
            args_for(left, []),
          )
        Brnz(condition, left, right) =>
          Branch(
            condition,
            left,
            args_for(left, []),
            right,
            args_for(right, []),
          )
        _ => term
      }
      block.set_terminator(rewritten, metadata=block.terminator_metadata())
    }
  }
  true
}
