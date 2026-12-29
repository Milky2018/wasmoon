///|
#valtype
priv enum ResidencyEffect {
  SnapshotBefore
  ForgetValue(Int32)
  Write(register~ : Int32, value~ : Int32)
  Reload(
    register~ : Int32,
    value~ : Int32,
    edit~ : Int32,
    batch_start~ : Int32,
    batch_end~ : Int32,
  )
}

///|
priv struct SpillWriteback {
  edit : Int32
  mut definitions : Int32
  mut definition_block : Int32
  mut read_block : Int32?
  mut multiple_read_blocks : Bool
}

///|
fn SpillWriteback::read_in(self : SpillWriteback, block : Int32) -> Unit {
  if self.read_block is Some(previous) && previous != block {
    self.multiple_read_blocks = true
  }
  self.read_block = Some(block)
}

///|
/// Operand assignment starts each block independently. Once its choices are
/// fixed, use predecessor register contents to forward reloads and place
/// outstanding spill-home transfers on the edges that need them.
fn[F : FunctionView, S : AllocationSink] place_split_transfers(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  register_indexes : PhysicalRegisterIndex,
  successors : Array[Array[Int32]],
  has_predecessor : Array[Bool],
  loop_depths : Array[Int32],
) -> Unit {
  if successors.is_empty() || plan.edits.is_empty() {
    return
  }
  let registers = environment.allocatable_regs
  let destinations : Array[Int32?] = Array::make(registers.length(), None)
  let tracked_ids : Array[Int32] = []
  let tracked_owners : Array[Int32] = []
  let mut values : FixedArray[Bool] = []
  let mut stores : FixedArray[SpillWriteback?] = []
  let store_order : Array[Int32] = []
  fn track(reg : PhysicalReg) -> Unit {
    if register_indexes.find(registers, reg) is Some(index) &&
      destinations[index] is None {
      destinations[index] = Some(tracked_ids.length())
      tracked_ids.push(reg.id)
      tracked_owners.push(index)
    }
  }
  for i, edit in plan.edits {
    let value = edit.value.id
    let home = plan.sink.value_location(value)
    if edit.position is Before(_) &&
      edit.from.is_spill() &&
      home == Some(edit.from) &&
      edit.to.register() is Some(reg) {
      track(reg)
    } else if edit.position is After(_) &&
      edit.to.is_spill() &&
      home == Some(edit.to) &&
      edit.from.register() is Some(reg) {
      track(reg)
    } else {
      continue
    }
    if values.is_empty() {
      values = FixedArray::make(function.value_count(), false)
      stores = FixedArray::make(function.value_count(), None)
    }
    values[value] = true
    if edit.position is After(_) {
      if stores[value] is None {
        store_order.push(value)
      }
      stores[value] = Some({
        edit: i,
        definitions: 0,
        definition_block: -1,
        read_block: None,
        multiple_read_blocks: false,
      })
    }
  }
  if values.is_empty() {
    return
  }
  for reg in registers {
    track(reg)
  }
  fn destination(reg : PhysicalReg) -> Int32? {
    match register_indexes.find(registers, reg) {
      Some(index) => destinations[index]
      None => None
    }
  }
  let effects : Array[ResidencyEffect] = []
  let effect_offsets = FixedArray::make(function.block_count() + 1, 0)
  let reload_blocks : Array[Int32] = []
  let mut next_edit = 0
  let blocks_of_edits = Array::make(plan.edits.length(), -1)
  let entry_reloads : Array[(Int32, Int32)] = []
  let timings : FixedArray[OperandTiming] = [Early, Late]
  fn record_definition(
    block : Int32,
    value : VirtualReg,
    location : Location,
  ) -> Unit {
    if stores[value.id] is Some(store) {
      store.definitions += 1
      store.definition_block = block
    }
    if values[value.id] {
      effects.push(ForgetValue(value.id))
    }
    if location.is_register() &&
      destination(location.register_unchecked()) is Some(register) {
      effects.push(Write(register~, value=value.id))
    }
  }
  fn record_edits(
    block : Int32,
    first : Int32,
    position : EditPosition,
    can_move : Bool,
  ) -> Unit {
    for i in first..<next_edit {
      let edit = plan.edits[i]
      blocks_of_edits[i] = block
      if edit.position == position &&
        edit.to.register() is Some(reg) &&
        destination(reg) is Some(register) {
        let value = edit.value.id
        if position is Before(_) &&
          edit.from.is_spill() &&
          plan.sink.value_location(value) == Some(edit.from) {
          if reload_blocks.last() != Some(block) {
            reload_blocks.push(block)
          }
          effects.push(
            Reload(
              register~,
              value~,
              edit=i,
              batch_start=first,
              batch_end=next_edit,
            ),
          )
          // At the first instruction the reload can move to incoming edges
          // if no other parallel copy still needs the old destination.
          if can_move &&
            (for i in 0..<function.block_parameter_count(block) {
              let parameter = function.block_parameter_at(block, i)
              if parameter == edit.value ||
                move_aliases(
                  plan.sink.value_location(parameter.id).unwrap(),
                  edit.to,
                ) {
                break false
              }
            } nobreak {
              true
            }) &&
            !plan.edits[first:next_edit].any(other => {
              other.position == position && move_aliases(other.from, edit.to)
            }) {
            entry_reloads.push((block, i))
          }
        } else {
          effects.push(Write(register~, value~))
        }
      }
    }
  }
  for block in 0..<function.block_count() {
    // Edge moves write parameter homes, and each parameter acquires a new
    // identity even when its incoming argument shares the same spill slot.
    if block == 0 {
      for i in 0..<function.entry_value_count() {
        let value = function.entry_value_at(i)
        if stores[value.id] is Some(store) {
          store.definitions += 1
        }
      }
    }
    for succ in 0..<successors[block].length() {
      for i in 0..<function.edge_argument_count(block, succ) {
        if stores[function.edge_argument_at(block, succ, i).id] is Some(store) {
          store.read_in(block)
        }
      }
    }
    for index in 0..<function.block_parameter_count(block) {
      let parameter = function.block_parameter_at(block, index)
      record_definition(
        block,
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
      if first < next_edit {
        effects.push(SnapshotBefore)
        record_edits(
          block,
          first,
          Before(inst),
          index == 0 &&
          block != 0 &&
          !function.instruction_reads_value_homes(inst),
        )
      }
      let operands = function.instruction_operands(inst)
      for timing in timings {
        for operand_index, operand in operands {
          if operand.timing == timing &&
            !(operand.role is Def) &&
            stores[operand.vreg.id] is Some(store) &&
            (
              operand.constraint is PreservedHome ||
              plan.sink.operand_location(inst, operand_index) ==
              plan.sink.value_location(operand.vreg.id) ||
              function.instruction_reads_value_homes(inst)
            ) {
            // ABI materialization and stack maps can read the canonical home.
            store.read_in(block)
          }
          if operand.timing == timing &&
            (operand.role is Def || operand.role is UseDef) {
            record_definition(
              block,
              operand.vreg,
              plan.sink.operand_location(inst, operand_index).unwrap(),
            )
          }
        }
        if timing == Early {
          for reg in function.instruction_clobbers(inst) {
            if destination(reg) is Some(register) {
              effects.push(Write(register~, value=-1))
            }
          }
        }
      }
      if first < next_edit {
        record_edits(block, first, After(inst), false)
      }
    }
    effect_offsets[block + 1] = effects.length()
  }
  let (redundant, incoming, exits) = redundant_reloads_at_block_entries(
    effects,
    effect_offsets,
    successors,
    has_predecessor,
    tracked_ids.length(),
    plan.edits.length(),
  )
  let incoming_edges : Array[Array[(Int32, Int32)]] = Array::makei(
    successors.length(),
    _ => [],
  )
  for source, targets in successors {
    for successor, target in targets {
      incoming_edges[target].push((source, successor))
    }
  }
  let transfers : Array[AllocationEdit] = []
  for (block, i) in entry_reloads {
    if redundant[i] {
      continue
    }
    let edit = plan.edits[i]
    let value = edit.value.id
    let dest = destination(edit.to.register_unchecked()).unwrap()
    let edges = incoming_edges[block]
    // An edge copy buys something only if at least one path supplies the
    // value in a register. All copies read the predecessor's pre-edge state.
    if !edges.any(edge => exits[edge.0].contains(value)) {
      continue
    }
    redundant[i] = true
    if incoming[block] is Some(entry_state) {
      entry_state[dest] = value
    }
    for (source, successor) in edges {
      if exits[source][dest] == value {
        continue
      }
      let from = match exits[source].search(value) {
        Some(index) =>
          reg_location({ id: tracked_ids[index], class: edit.value.class, })
        None => {
          if stores[value] is Some(store) {
            store.read_in(source)
          }
          edit.from
        }
      }
      transfers.push({
        ..edit,
        from,
        position: Edge(
          source_block=function.block_id_at(source),
          successor_index=successor,
        ),
      })
    }
  }
  // Forward remaining intra-block reloads from any other register holding the
  // same value before the parallel edit batch when doing so cannot form a cycle.
  let before_resident = FixedArray::make(tracked_ids.length(), -1)
  let resident = FixedArray::make(tracked_ids.length(), -1)
  for block in reload_blocks {
    guard incoming[block] is Some(entry_state) else { continue }
    entry_state.blit_to(resident, len=resident.length())
    // Every Reload belongs to an edit batch starting with SnapshotBefore.
    for effect in effects[effect_offsets[block]:effect_offsets[block + 1]] {
      match effect {
        SnapshotBefore =>
          resident.blit_to(before_resident, len=resident.length())
        ForgetValue(value) =>
          for reg, occupant in resident {
            if occupant == value {
              resident[reg] = -1
            }
          }
        Write(register~, value~) => resident[register] = value
        Reload(register~, value~, edit~, batch_start~, batch_end~) => {
          if !redundant[edit] && before_resident.search(value) is Some(src_slot) {
            let edit_rec = plan.edits[edit]
            let src_reg : PhysicalReg = {
              id: tracked_ids[src_slot],
              class: edit_rec.value.class,
            }
            if registers.contains(src_reg) &&
              register_indexes.find(registers, src_reg) ==
              Some(tracked_owners[src_slot]) {
              let src_loc = reg_location(src_reg)
              let dst_loc = edit_rec.to
              let worklist : Array[Location] = [dst_loc]
              let mut creates_cycle = false
              let mut cursor = 0
              while cursor < worklist.length() && !creates_cycle {
                let current = worklist[cursor]
                cursor += 1
                for j in batch_start..<batch_end {
                  if j == edit || redundant[j] {
                    continue
                  }
                  let other = plan.edits[j]
                  if other.position != edit_rec.position ||
                    !move_aliases(other.from, current) {
                    continue
                  }
                  if move_aliases(other.to, src_loc) {
                    creates_cycle = true
                    break
                  }
                  if !worklist.any(loc => move_aliases(loc, other.to)) {
                    worklist.push(other.to)
                  }
                }
              }
              if !creates_cycle {
                plan.edits[edit] = { ..edit_rec, from: src_loc, }
              }
            }
          }
          resident[register] = value
        }
      }
    }
  }
  // After forwarding reloads, materialize a single-definition value only on
  // entry to the block that actually reads its spill home. A loop header
  // would repeat the store, so leave its dominating definition in place.
  for i, edit in plan.edits {
    if !redundant[i] &&
      edit.from.is_spill() &&
      plan.sink.value_location(edit.value.id) == Some(edit.from) &&
      stores[edit.value.id] is Some(store) {
      store.read_in(blocks_of_edits[i])
    }
  }
  for value in store_order {
    let store = stores[value].unwrap()
    if store.definitions != 1 || store.multiple_read_blocks {
      continue
    }
    guard store.read_block is Some(block) else {
      redundant[store.edit] = true
      continue
    }
    let edges = incoming_edges[block]
    if block == 0 ||
      block == store.definition_block ||
      edges.is_empty() ||
      loop_depths.get(block) != Some(0) ||
      !edges.all(edge => exits[edge.0].contains(value)) {
      continue
    }
    redundant[store.edit] = true
    let edit = plan.edits[store.edit]
    for (source, successor) in edges {
      let index = exits[source].search(value).unwrap()
      transfers.push({
        ..edit,
        from: reg_location({ id: tracked_ids[index], class: edit.value.class, }),
        position: Edge(
          source_block=function.block_id_at(source),
          successor_index=successor,
        ),
      })
    }
  }
  let mut kept = 0
  for i, edit in plan.edits {
    if !redundant[i] {
      plan.edits[kept] = edit
      kept += 1
    }
  }
  plan.edits.truncate(kept)
  plan.edits.append(transfers)
}

///|
/// Meet all predecessor exits, including loop backedges. None means a block
/// has no observed predecessor exit yet. A register containing -1 is unknown
/// on a visited path, including the initial entry into the function.
fn redundant_reloads_at_block_entries(
  effects : Array[ResidencyEffect],
  effect_offsets : FixedArray[Int32],
  successors : Array[Array[Int32]],
  has_predecessor : Array[Bool],
  register_count : Int32,
  edit_count : Int32,
) -> (
  Array[Bool],
  FixedArray[FixedArray[Int32]?],
  FixedArray[FixedArray[Int32]],
) {
  let order = @allocation_types.verification_block_order(
    successors,
    has_predecessor,
    include_unreachable=false,
  )
  let reachable = Array::make(successors.length(), false)
  for block in order {
    reachable[block] = true
  }
  let incoming : FixedArray[FixedArray[Int32]?] = FixedArray::make(
    successors.length(),
    None,
  )
  let pending = Array::make(successors.length(), false)
  for block in 0..<successors.length() {
    if !reachable[block] {
      order.push(block)
    }
    if block == 0 || !has_predecessor[block] || !reachable[block] {
      incoming[block] = Some(FixedArray::make(register_count, -1))
      pending[block] = true
    }
  }
  let redundant = Array::make(edit_count, false)
  let exits : FixedArray[FixedArray[Int32]] = FixedArray::make(
    successors.length(),
    [],
  )
  let mut changed = true
  while changed {
    changed = false
    for block in order {
      if !pending[block] {
        continue
      }
      pending[block] = false
      let resident = if exits[block].is_empty() {
        incoming[block].unwrap().copy()
      } else {
        let previous = exits[block]
        incoming[block].unwrap().blit_to(previous, len=register_count)
        previous
      }
      for effect in effects[effect_offsets[block]:effect_offsets[block + 1]] {
        match effect {
          SnapshotBefore => ()
          ForgetValue(value) =>
            for reg, occupant in resident {
              if occupant == value {
                resident[reg] = -1
              }
            }
          Write(register~, value~) => resident[register] = value
          Reload(register~, value~, edit~, ..) => {
            redundant[edit] = resident[register] == value
            resident[register] = value
          }
        }
      }
      exits[block] = resident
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
  (redundant, incoming, exits)
}
