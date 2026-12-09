///|
priv enum ResidencyEffect {
  ForgetValue(Int32)
  Write(register~ : Int32, value~ : Int32)
  Reload(register~ : Int32, value~ : Int32, edit~ : Int32)
}

///|
/// Operand assignment starts each block independently. Once its choices are
/// fixed, propagate the contents of reload destinations over the CFG. Removing
/// a reload whose destination already contains its value preserves these facts.
fn[F : FunctionView, S : AllocationSink] remove_resident_reloads(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  register_indexes : PhysicalRegisterIndex,
  successors : Array[Array[Int32]],
  has_predecessor : Array[Bool],
) -> Unit {
  if successors.length() <= 1 {
    return
  }
  let registers = environment.allocatable_regs
  let destinations : Array[Int32?] = Array::make(registers.length(), None)
  let mut destination_count = 0
  let values : Set[Int32] = Set([])
  for edit in plan.edits {
    if edit.position is Before(_) &&
      edit.from.is_spill() &&
      edit.to.register() is Some(reg) &&
      register_indexes.find(registers, reg) is Some(index) &&
      plan.sink.value_location(edit.value.id) == Some(edit.from) {
      if destinations[index] is None {
        destinations[index] = Some(destination_count)
        destination_count += 1
      }
      values.insert(edit.value.id)
    }
  }
  if values.is_empty() {
    return
  }
  fn destination(reg : PhysicalReg) -> Int32? {
    register_indexes.find(registers, reg).bind(index => destinations[index])
  }
  let effects : Array[Array[ResidencyEffect]] = []
  let mut next_edit = 0
  for block in 0..<function.block_count() {
    let block_effects : Array[ResidencyEffect] = []
    effects.push(block_effects)
    fn record_definition(value : VirtualReg, location : Location) -> Unit {
      if values.contains(value.id) {
        block_effects.push(ForgetValue(value.id))
      }
      if location.register() is Some(reg) && destination(reg) is Some(register) {
        block_effects.push(Write(register~, value=value.id))
      }
    }
    // Edge moves write parameter homes, and each parameter acquires a new
    // identity even when its incoming argument shares the same spill slot.
    for index in 0..<function.block_parameter_count(block) {
      let parameter = function.block_parameter_at(block, index)
      record_definition(
        parameter,
        plan.sink.value_location(parameter.id).unwrap(),
      )
    }
    for index in 0..<function.block_instruction_count(block) {
      let inst = function.block_instruction_at(block, index)
      // Assignment appends all edits for an instruction together. Borrowed
      // register restores can precede operand reloads in this list.
      let first = next_edit
      while next_edit < plan.edits.length() {
        match plan.edits[next_edit].position {
          Before(i) | After(i) if i == inst => next_edit += 1
          _ => break
        }
      }
      fn record_edits(position : EditPosition) -> Unit {
        for i in first..<next_edit {
          let edit = plan.edits[i]
          if edit.position == position &&
            edit.to.register() is Some(reg) &&
            destination(reg) is Some(register) {
            let value = edit.value.id
            if position is Before(_) &&
              edit.from.is_spill() &&
              plan.sink.value_location(value) == Some(edit.from) {
              block_effects.push(Reload(register~, value~, edit=i))
            } else {
              block_effects.push(Write(register~, value~))
            }
          }
        }
      }
      record_edits(Before(inst))
      for timing in [OperandTiming::Early, Late] {
        for operand_index, operand in function.instruction_operands(inst) {
          if operand.timing == timing &&
            (operand.role is Def || operand.role is UseDef) {
            record_definition(
              operand.vreg,
              plan.sink.operand_location(inst, operand_index).unwrap(),
            )
          }
        }
        if timing == Early {
          for reg in function.instruction_clobbers(inst) {
            if destination(reg) is Some(register) {
              block_effects.push(Write(register~, value=-1))
            }
          }
        }
      }
      record_edits(After(inst))
    }
  }
  let redundant = redundant_reloads_at_block_entries(
    effects,
    successors,
    has_predecessor,
    destination_count,
    plan.edits.length(),
  )
  let mut kept = 0
  for i, edit in plan.edits {
    if !redundant[i] {
      plan.edits[kept] = edit
      kept += 1
    }
  }
  plan.edits.truncate(kept)
}

///|
/// Meet all predecessor exits, including loop backedges. None means a block
/// has no observed predecessor exit yet. A register containing -1 is unknown
/// on a visited path, including the initial entry into the function.
fn redundant_reloads_at_block_entries(
  effects : Array[Array[ResidencyEffect]],
  successors : Array[Array[Int32]],
  has_predecessor : Array[Bool],
  register_count : Int32,
  edit_count : Int32,
) -> Array[Bool] {
  let order = @allocation_types.verification_block_order(
    successors,
    has_predecessor,
    include_unreachable=false,
  )
  let reachable = Array::make(successors.length(), false)
  for block in order {
    reachable[block] = true
  }
  let incoming : Array[Array[Int32]?] = Array::make(successors.length(), None)
  let pending = Array::make(successors.length(), false)
  for block in 0..<successors.length() {
    if !reachable[block] {
      order.push(block)
    }
    if block == 0 || !has_predecessor[block] || !reachable[block] {
      incoming[block] = Some(Array::make(register_count, -1))
      pending[block] = true
    }
  }
  let redundant = Array::make(edit_count, false)
  let mut changed = true
  while changed {
    changed = false
    for block in order {
      if !pending[block] {
        continue
      }
      pending[block] = false
      let resident = incoming[block].unwrap().copy()
      for effect in effects[block] {
        match effect {
          ForgetValue(value) =>
            for reg, occupant in resident {
              if occupant == value {
                resident[reg] = -1
              }
            }
          Write(register~, value~) => resident[register] = value
          Reload(register~, value~, edit~) => {
            redundant[edit] = resident[register] == value
            resident[register] = value
          }
        }
      }
      for target in successors[block] {
        match incoming[target] {
          None => {
            incoming[target] = Some(resident.copy())
            pending[target] = true
          }
          Some(previous) =>
            for reg, value in previous {
              if value >= 0 && value != resident[reg] {
                previous[reg] = -1
                pending[target] = true
              }
            }
        }
        if pending[target] {
          changed = true
        }
      }
    }
  }
  redundant
}
