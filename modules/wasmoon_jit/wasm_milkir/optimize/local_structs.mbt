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
  let field_budget = (4096 / function.blocks.length()).min(16)
  guard field_budget > 0 else { return false }
  let cfg = @milkir.CFG::build(function)
  if !cfg.get_predecessors(entry.id).is_empty() ||
    cfg.reverse_postorder().length() != function.blocks.length() {
    return false
  }
  let switches : Array[Int32] = []
  let table_targets : Set[Int32] = Set([])
  let reads : Set[Int32] = Set([])
  let ineligible : Set[Int32] = Set([])
  for block in function.blocks {
    for id in block.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      let op = @wasm_milkir.decode_opcode(inst.opcode)
      // The catch edge returns to try_table.begin with heap writes from the
      // throwing path. Ordinary CFG edges cannot carry that field state.
      if op is Some(TryTableBegin(_)) {
        return false
      }
      for i, operand in inst.args {
        guard operand.ty == Ref &&
          function.defining_inst(operand) is Some(allocation) &&
          @wasm_milkir.decode_opcode(allocation.opcode) is Some(StructNew(t)) else {
          continue
        }
        match op {
          Some(StructGet(type_index, field)) if i == 0 &&
            t == type_index &&
            allocation.args.get(field) is Some(initial) &&
            inst.results is [result] &&
            initial.ty == result.ty => reads.insert(operand.id) |> ignore
          Some(StructSet(type_index, field)) if i == 0 &&
            t == type_index &&
            allocation.args.get(field) is Some(_) => ()
          _ => ineligible.insert(operand.id) |> ignore
        }
      }
    }
    if block.terminator is Some(term) {
      for v in terminator_values(term) {
        if v.ty == Ref {
          ineligible.insert(v.id) |> ignore
        }
      }
    }
    if block.terminator is Some(BrTable(_, targets, default_target)) {
      switches.push(block.id)
      table_targets.insert(default_target) |> ignore
      for id in targets {
        table_targets.insert(id) |> ignore
      }
    }
  }
  guard !reads.is_empty() else { return false }
  // A switch edge cannot carry field SSA. Exclude its dominators once,
  // since an allocation in any of those blocks can be live across the switch.
  let switch_dominators : Set[Int32] = Set([])
  if !switches.is_empty() {
    let idom = cfg.compute_dominators()
    for switch_block in switches {
      let mut ancestor = switch_block
      while switch_dominators.insert_and_check(ancestor) {
        ancestor = idom[ancestor]
      }
    }
  }
  let indexes : Map[Int32, Int32] = Map([])
  let fields : Array[@milkir.Value] = []
  for block in function.blocks {
    if fields.length() == field_budget {
      break
    }
    if switch_dominators.contains(block.id) {
      continue
    }
    for id in block.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      if inst.results is [object] &&
        reads.contains(object.id) &&
        !ineligible.contains(object.id) &&
        inst.args.length() <= field_budget - fields.length() &&
        inst.args.all(v => v.ty is (I32 | I64 | F32 | F64 | Ref | CallableRef)) {
        indexes[object.id] = fields.length()
        fields.append(inst.args)
      }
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
