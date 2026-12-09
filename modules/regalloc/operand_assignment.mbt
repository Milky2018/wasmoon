///|
fn live_home_value_at(
  register_home_segments : Array[Array[Int32]],
  segments : Array[AllocationSegment],
  register_index : Int32,
  point : ProgramPoint,
  block_order : Array[Int32],
) -> VirtualReg? {
  let home_segments = register_home_segments[register_index]
  let mut lo = 0
  let mut hi = home_segments.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if segments[home_segments[mid]].range.end.compare_with_order(
        point, block_order,
      ) <
      0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo < home_segments.length() &&
    segments[home_segments[lo]].range.contains(point, block_order) {
    return Some(segments[home_segments[lo]].value)
  }
  None
}

///|
fn live_register_value_at(
  register_home_segments : Array[Array[Int32]],
  resident_by_register : Array[Int32],
  segments : Array[AllocationSegment],
  register_index : Int32,
  point : ProgramPoint,
  block_order : Array[Int32],
) -> VirtualReg? {
  let resident = resident_by_register[register_index]
  if resident >= 0 && segments[resident].range.contains(point, block_order) {
    return Some(segments[resident].value)
  }
  live_home_value_at(
    register_home_segments, segments, register_index, point, block_order,
  )
}

///|
fn[F : FunctionView, S : AllocationSink] borrow_allocatable_register(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  register_home_segments : Array[Array[Int32]],
  resident_by_register : Array[Int32],
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  borrow_slots : Array[Int32?],
  restored_residents : Array[(Int32, Int32)],
  block : Int32,
  instruction_index : Int32,
  block_order : Array[Int32],
  class : RegClass,
  used : Array[PhysicalReg],
) -> PhysicalReg? {
  let instruction = function.block_instruction_at(block, instruction_index)
  let point = operand_program_point(block, instruction_index, Early)
  let clobbers = function.instruction_clobbers(instruction)
  let mut occupied_candidate : (Int32, VirtualReg)? = None
  for register_index, reg in environment.allocatable_regs {
    if reg.class != class ||
      contains_physical_register(used, reg) ||
      contains_physical_register(clobbers, reg) {
      continue
    }
    match
      live_register_value_at(
        register_home_segments, resident_by_register, segments, register_index, point,
        block_order,
      ) {
      None => return Some(reg)
      Some(value) =>
        if function
          .instruction_operands(instruction)
          .any(op => op.vreg == value && !(op.role is Use)) ||
          !value_live_after_instruction(
            function, block, instruction_index, value, segments, segments_by_value,
            block_order,
          ) {
          // A restore is needed only for an incoming value that survives the instruction.
          return Some(reg)
        } else if occupied_candidate is None {
          occupied_candidate = Some((register_index, value))
        }
    }
  }
  guard occupied_candidate is Some((index, occupant)) else { return None }
  let reg = environment.allocatable_regs[index]
  restored_residents.push((index, resident_by_register[index]))
  let slot = match borrow_slots[occupant.id] {
    Some(slot) => slot
    None => {
      let slot = plan.sink.create_spill_slot(
        occupant.id,
        function.value_spill_size(occupant.id),
        function.value_spill_alignment(occupant.id),
      )
      borrow_slots[occupant.id] = Some(slot)
      slot
    }
  }
  plan.edits.push({
    value: occupant,
    from: reg_location(reg),
    to: spill_location(slot),
    position: Before(instruction),
  })
  plan.edits.push({
    value: occupant,
    from: spill_location(slot),
    to: reg_location(reg),
    position: After(instruction),
  })
  Some(reg)
}

///|
fn operand_reads_late(operand : Operand) -> Bool {
  operand.timing is Late && !(operand.role is Def)
}

///|
/// An all-home register assignment cannot require an operand transfer.
/// Check the complete function before changing the sink so a complex
/// instruction can still use the general assignment path.
fn[F : FunctionView, S : AllocationSink] try_assign_home_operands(
  plan : AllocationWork[S],
  function : F,
  segments : Array[AllocationSegment],
) -> Bool {
  for segment in segments {
    guard segment.location is Some(SegmentReg(reg)) &&
      plan.sink.value_location(segment.value.id) is Some(home) &&
      home == reg_location(reg) else {
      return false
    }
  }
  let block_count = function.block_count()
  for block in 0..<block_count {
    for index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, index)
      let mut early_def = false
      let mut late_use = false
      for operand in function.instruction_operands(instruction) {
        guard operand.tie_id < 0 &&
          plan.sink.value_location(operand.vreg.id) is Some(home) &&
          home.is_register() else {
          return false
        }
        let reg = home.register_unchecked()
        if operand.constraint is FixedReg(required) && required != reg {
          return false
        }
        if operand.timing is Early && !(operand.role is Use) {
          early_def = true
        }
        if operand_reads_late(operand) {
          late_use = true
        }
      }
      if early_def && late_use {
        return false
      }
    }
  }
  for block in 0..<block_count {
    for index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, index)
      for operand_index, operand in function.instruction_operands(instruction) {
        plan.sink.assign_operand(
          instruction,
          operand_index,
          plan.sink.value_location(operand.vreg.id).unwrap(),
        )
      }
    }
  }
  true
}

///|
/// Prepare transfer-free operands without changing the sink. The caller still
/// applies the shared residency and clobber updates after assigning them.
fn[S : AllocationSink] prepare_instruction_home_operands(
  sink : S,
  block : Int32,
  instruction_index : Int32,
  operands : ArrayView[Operand],
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  block_order : Array[Int32],
  assigned : Array[Location?],
  resident_operand_segments : Array[Int32?],
) -> Bool {
  assigned.clear()
  resident_operand_segments.clear()
  let mut early_def = false
  let mut late_use = false
  for operand in operands {
    if operand.tie_id >= 0 {
      return false
    }
    if operand.timing is Early && !(operand.role is Use) {
      early_def = true
    }
    if operand_reads_late(operand) {
      late_use = true
    }
  }
  if early_def && late_use {
    return false
  }
  for operand in operands {
    guard sink.value_location(operand.vreg.id) is Some(home) &&
      home.is_register() else {
      return false
    }
    let reg = home.register_unchecked()
    if operand.constraint is FixedReg(required) && required != reg {
      return false
    }
    let segment = segment_at(
      segments,
      segments_by_value,
      operand.vreg,
      operand_program_point(block, instruction_index, operand.timing),
      block_order,
    )
    if segment is Some(id) {
      guard segments[id].location is Some(SegmentReg(allocated)) &&
        allocated == reg else {
        return false
      }
    }
    assigned.push(Some(home))
    resident_operand_segments.push(segment)
  }
  true
}

///|
fn[F : FunctionView, S : AllocationSink] assign_segment_operands(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
  block_order~ : Array[Int32] = [],
  loop_depths~ : Array[Int32] = [],
  session~ : AllocationSession = AllocationSession(),
) -> Unit raise VerifyError {
  if try_assign_home_operands(plan, function, segments) {
    return
  }
  let borrow_slots : Array[Int32?] = Array::make(function.value_count(), None)
  let register_indexes = PhysicalRegisterIndex::for_session(
    session,
    environment.allocatable_regs,
  )
  let register_home_segments : Array[Array[Int32]] = [
    for _ in environment.allocatable_regs => []
  ]
  let block_entry_segments : Array[Array[Int32]] = []
  for _ in 0..<function.block_count() {
    block_entry_segments.push([])
  }
  for segment in segments {
    if segment.location is Some(_) &&
      plan.sink.value_location(segment.value.id) is Some(home) &&
      home.is_register() &&
      register_indexes.find(
        environment.allocatable_regs,
        home.register_unchecked(),
      )
      is Some(index) {
      register_home_segments[index].push(segment.id)
    }
    if segment.range.start.inst == -1 &&
      segment.range.start.block >= 0 &&
      segment.range.start.block < function.block_count() &&
      segment.location is Some(SegmentReg(reg)) &&
      plan.sink.value_location(segment.value.id) == Some(reg_location(reg)) {
      block_entry_segments[segment.range.start.block].push(segment.id)
    }
  }
  for home_segments in register_home_segments {
    home_segments.sort_by(fn(left, right) {
      let left_range = segments[left].range
      let right_range = segments[right].range
      let end_order = left_range.end.compare_with_order(
        right_range.end,
        block_order,
      )
      if end_order != 0 {
        end_order
      } else {
        left_range.start.compare_with_order(right_range.start, block_order)
      }
    })
  }
  let forwarded : Array[Bool] = []
  let assignment_order : Array[Int32] = []
  let assigned : Array[Location?] = []
  let natural_locations : Array[Location] = []
  let candidates : Array[Location?] = []
  let operand_segments : Array[Int32?] = []
  let used_temps : Array[PhysicalReg] = []
  let restored_residents : Array[(Int32, Int32)] = []
  let tie_slot_by_id : Map[Int32, Int32] = Map([])
  let operand_tie_slots : Array[Int32?] = []
  let crosses_clobber : Array[Bool] = []
  let tied_crosses_clobber : Array[Bool] = []
  let tied_constraints : Array[OperandConstraint?] = []
  let tied_locations : Array[Location?] = []
  let tied_phases : Array[TiedOperandPhases] = []
  let protected_tied_homes : Array[(Int32, Location)] = []
  let resident_operand_segments : Array[Int32?] = []
  let has_predecessor = Array::make(function.block_count(), false)
  let successors = Array::makei(function.block_count(), block => {
    Array::makei(function.block_successor_count(block), index => {
      let target = function.block_successor_at(block, index)
      has_predecessor[target] = true
      target
    })
  })
  let resident_by_register = Array::make(
    environment.allocatable_regs.length(),
    -1,
  )
  for block in 0..<function.block_count() {
    resident_by_register.fill(-1)
    if has_predecessor[block] {
      for segment_id in block_entry_segments[block] {
        guard segments[segment_id].location is Some(SegmentReg(reg)) else {
          continue
        }
        if register_indexes.find(environment.allocatable_regs, reg)
          is Some(index) {
          resident_by_register[index] = segment_id
        }
      }
    }
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      let operands = link_internal_reads(
        function.instruction_operands(instruction),
        forwarded,
      )
      let clobbers = function.instruction_clobbers(instruction)
      let register_homes_only = prepare_instruction_home_operands(
        plan.sink,
        block,
        instruction_index,
        operands,
        segments,
        segments_by_value,
        block_order,
        assigned,
        resident_operand_segments,
      )
      if register_homes_only {
        restored_residents.clear()
        for operand in 0..<operands.length() {
          plan.sink.assign_operand(
            instruction,
            operand,
            assigned[operand].unwrap(),
          )
        }
      } else {
        assignment_order.clear()
        assigned.clear()
        natural_locations.clear()
        candidates.clear()
        operand_segments.clear()
        used_temps.clear()
        restored_residents.clear()
        tie_slot_by_id.clear()
        operand_tie_slots.clear()
        tied_constraints.clear()
        tied_locations.clear()
        tied_phases.clear()
        protected_tied_homes.clear()
        crosses_clobber.clear()
        tied_crosses_clobber.clear()
        let late = operand_program_point(block, instruction_index, Late)
        resident_operand_segments.clear()
        let mut phase_mask = 0
        for operand_index, operand in operands {
          if operand.timing is Early &&
            (operand.role is Def || operand.role is UseDef) {
            phase_mask = phase_mask | 1
          }
          if operand_reads_late(operand) {
            phase_mask = phase_mask | 2
          }
          let crosses = !clobbers.is_empty() &&
            operand_crosses_clobber(
              operand, operands, late, segments, segments_by_value, block_order,
            )
          crosses_clobber.push(crosses)
          assigned.push(None)
          resident_operand_segments.push(None)
          let tie_slot = if operand.tie_id < 0 {
            None
          } else {
            match tie_slot_by_id.get(operand.tie_id) {
              Some(slot) => Some(slot)
              None => {
                let slot = tied_constraints.length()
                tie_slot_by_id[operand.tie_id] = slot
                tied_crosses_clobber.push(false)
                tied_constraints.push(None)
                tied_locations.push(None)
                tied_phases.push({
                  incoming: None,
                  late: None,
                  early_def: None,
                  late_def: None,
                  early_live_out: false,
                })
                Some(slot)
              }
            }
          }
          operand_tie_slots.push(tie_slot)
          if tie_slot is Some(slot) {
            if !(operand.role is Def) &&
              (forwarded.is_empty() || !forwarded[operand_index]) {
              tied_phases[slot].incoming = Some(operand.vreg)
            }
            if operand_reads_late(operand) {
              tied_phases[slot].late = Some(operand.vreg)
            }
            if !(operand.role is Use) {
              match operand.timing {
                Early => tied_phases[slot].early_def = Some(operand.vreg)
                Late => tied_phases[slot].late_def = Some(operand.vreg)
              }
            }
            if crosses {
              tied_crosses_clobber[slot] = true
            }
            // Filter every candidate in the group, including candidates
            // proposed by an output that precedes its input in the operand list.
            if tied_write_destroys_live_input(
                function, block, instruction_index, operands, operand, segments,
                segments_by_value, block_order,
              ) {
              protected_tied_homes.push(
                (slot, plan.sink.value_location(operand.vreg.id).unwrap()),
              )
            }
            let requirement : OperandConstraint = if operand.constraint
              is PreservedHome {
              let home = plan.sink.value_location(operand.vreg.id).unwrap()
              if tied_locations[slot] is Some(previous) && previous != home {
                raise InvalidPlan(
                  message="tied operands require different preserved homes",
                )
              }
              tied_locations[slot] = Some(home)
              AnyLocation
            } else {
              operand.constraint
            }
            let constraint = match tied_constraints[slot] {
              None => requirement
              Some(FixedReg(required)) =>
                match requirement {
                  FixedReg(other) if other != required =>
                    raise InvalidPlan(
                      message="tied operands require different fixed registers",
                    )
                  _ => FixedReg(required)
                }
              Some(AnyReg) =>
                match requirement {
                  FixedReg(required) => FixedReg(required)
                  _ => AnyReg
                }
              Some(AnyLocation) | Some(PreservedHome) => requirement
            }
            tied_constraints[slot] = Some(constraint)
          }
        }
        for slot, preserved in tied_locations {
          if preserved is Some(home) {
            match tied_constraints[slot] {
              Some(AnyReg) if home.is_spill() =>
                raise InvalidPlan(
                  message="tied register operand requires a spill home",
                )
              Some(FixedReg(reg)) if home != reg_location(reg) =>
                raise InvalidPlan(
                  message="tied fixed register differs from preserved home",
                )
              _ =>
                tied_constraints[slot] = Some(
                  match home.register() {
                    Some(reg) => FixedReg(reg)
                    None => PreservedHome
                  },
                )
            }
          }
        }
        if tied_phases.length() > 1 {
          for group in tied_phases {
            if group.early_def is Some(value) && group.late_def != Some(value) {
              group.early_live_out = value_live_after_instruction(
                function, block, instruction_index, value, segments, segments_by_value,
                block_order,
              )
            }
          }
        }
        fn excluded_registers(index : Int32) -> ArrayView[PhysicalReg] {
          if crosses_clobber[index] ||
            (
              operand_tie_slots[index] is Some(slot) &&
              tied_crosses_clobber[slot]
            ) {
            clobbers
          } else {
            []
          }
        }
        for operand_index, operand in operands {
          let home = plan.sink.value_location(operand.vreg.id).unwrap()
          let segment = segment_at(
            segments,
            segments_by_value,
            operand.vreg,
            operand_program_point(block, instruction_index, operand.timing),
            block_order,
          )
          operand_segments.push(segment)
          let natural = match segment {
            Some(segment) =>
              match segments[segment].location {
                Some(SegmentReg(reg)) => reg_location(reg)
                Some(SegmentSpill) | None => home
              }
            None => home
          }
          natural_locations.push(natural)
          let any_location = if operand.role is Def { home } else { natural }
          let tie_slot = operand_tie_slots[operand_index]
          let constraint = match tie_slot {
            Some(slot) => tied_constraints[slot].unwrap_or(operand.constraint)
            None => operand.constraint
          }
          let excluded = excluded_registers(operand_index)
          let preferred = match constraint {
            FixedReg(reg) => {
              if contains_physical_register(excluded, reg) {
                raise InvalidPlan(
                  message="operand must survive a clobber of its fixed register",
                )
              }
              reg_location(reg)
            }
            AnyLocation => any_location
            AnyReg => natural
            PreservedHome =>
              match tie_slot {
                Some(slot) => tied_locations[slot].unwrap()
                None => home
              }
          }
          let candidate = match preferred.register() {
            Some(reg) if contains_physical_register(excluded, reg) =>
              if constraint is AnyLocation && home.is_spill() {
                Some(home)
              } else {
                None
              }
            None if constraint is AnyReg => None
            _ => Some(preferred)
          }
          candidates.push(candidate)
          if clobbers.is_empty() || !excluded.is_empty() {
            assignment_order.push(operand_index)
          }
        }
        fn conflicts_with_tie(slot : Int32, index : Int32) -> Bool {
          operand_tie_slots[index] != Some(slot) &&
          tied_phases[slot].conflicts(
            operands[index],
            !forwarded.is_empty() && forwarded[index],
          )
        }
        // A mandated tie cannot move. Relocate flexible operands whose
        // candidate would be overwritten by its preload or an early write.
        for slot, constraint in tied_constraints {
          let required = match constraint {
            Some(FixedReg(reg)) => reg_location(reg)
            Some(PreservedHome) => tied_locations[slot].unwrap()
            _ => continue
          }
          tied_locations[slot] = Some(required)
          for index, operand in operands {
            if candidates[index] is Some(location) &&
              move_aliases(location, required) &&
              conflicts_with_tie(slot, index) {
              let constraint = match operand_tie_slots[index] {
                Some(other) => tied_constraints[other].unwrap()
                None => operand.constraint
              }
              if constraint is FixedReg(_) || constraint is PreservedHome {
                raise InvalidPlan(
                  message="overlapping operands require the same location",
                )
              }
              let home = plan.sink.value_location(operand.vreg.id).unwrap()
              candidates[index] = if constraint is AnyLocation &&
                home.is_spill() &&
                !move_aliases(home, required) {
                Some(home)
              } else {
                None
              }
            }
          }
        }
        fn conflicts_with_other_operands(
          slot : Int32,
          location : Location,
        ) -> Bool {
          for other, selected in tied_locations {
            if other != slot &&
              selected is Some(used) &&
              move_aliases(used, location) &&
              tied_phases[slot].interferes(tied_phases[other]) {
              return true
            }
          }
          for index in 0..<operands.length() {
            if operand_tie_slots[index] is Some(peer) &&
              tied_locations[peer] is Some(_) {
              continue
            }
            if candidates[index] is Some(other) &&
              move_aliases(other, location) &&
              conflicts_with_tie(slot, index) {
              return true
            }
          }
          false
        }
        // Commit one location per group so later ties see its actual reads
        // and writes, regardless of the order of the instruction's operands.
        for slot, constraint in tied_constraints {
          if !(constraint is Some(AnyReg) || constraint is Some(AnyLocation)) {
            if tied_locations[slot] is Some(location) &&
              conflicts_with_other_operands(slot, location) {
              raise InvalidPlan(
                message="overlapping operands require the same location",
              )
            }
            continue
          }
          for index, operand in operands {
            guard operand_tie_slots[index] == Some(slot) &&
              candidates[index] is Some(location) else {
              continue
            }
            if location.is_spill() &&
              tied_phases[slot].incoming is Some(input) &&
              plan.sink.value_location(input.id) is Some(source) &&
              source.is_spill() &&
              source != location &&
              !environment.scratch_regs.any(reg => reg.class == input.class) {
              // A preload between two spill slots needs a move scratch register.
              candidates[index] = None
              continue
            }
            if protected_tied_homes.any(entry => {
                entry.0 == slot && move_aliases(entry.1, location)
              }) ||
              conflicts_with_other_operands(slot, location) {
              candidates[index] = None
            } else if tied_locations[slot] is None ||
              (constraint is Some(AnyLocation) && operand.role is Use) {
              tied_locations[slot] = Some(location)
            }
          }
        }
        for index in 0..<operands.length() {
          if operand_tie_slots[index] is Some(slot) {
            candidates[index] = tied_locations[slot]
          }
          if candidates[index] is Some(location) &&
            location.register() is Some(reg) &&
            !contains_physical_register(used_temps, reg) {
            used_temps.push(reg)
          }
        }
        // Reserve surviving scratch registers before assigning the other operands.
        if assignment_order.length() < operands.length() {
          for operand_index in 0..<operands.length() {
            if excluded_registers(operand_index).is_empty() {
              assignment_order.push(operand_index)
            }
          }
        }
        for operand_index in assignment_order {
          let operand = operands[operand_index]
          let home = plan.sink.value_location(operand.vreg.id).unwrap()
          let tie_slot = operand_tie_slots[operand_index]
          let tied_location : Location? = match tie_slot {
            Some(slot) => tied_locations[slot]
            None => None
          }
          // Split segments can put a late read and an early definition in the
          // same natural register. Reloads execute before the whole instruction,
          // so their local assignments must remain distinct across both phases.
          // Keep fixed/tied readers in place and move the unconstrained operand.
          let mut phase_conflict = false
          if phase_mask == 3 &&
            tie_slot is None &&
            (operand.constraint is AnyReg || operand.constraint is AnyLocation) &&
            candidates[operand_index] is Some(candidate) &&
            candidate.register() is Some(reg) {
            for other_index, other in operands {
              guard other.vreg != operand.vreg &&
                candidates[other_index] is Some(other_location) &&
                other_location.register() is Some(other_reg) &&
                same_physical_register(other_reg, reg) else {
                continue
              }
              let early_definition = other.timing is Early &&
                (other.role is Def || other.role is UseDef)
              let fixed_late_read = other.timing is Late &&
                (other.role is Use || other.role is UseDef) &&
                (
                  other.tie_id >= 0 ||
                  !(other.constraint is AnyReg ||
                  other.constraint is AnyLocation)
                )
              if (
                  operand.timing is Late &&
                  (operand.role is Use || operand.role is UseDef) &&
                  early_definition
                ) ||
                (
                  operand.timing is Early &&
                  (operand.role is Def || operand.role is UseDef) &&
                  fixed_late_read
                ) {
                phase_conflict = true
                break
              }
            }
          }
          let selected = match tied_location {
            Some(location) => location
            None =>
              match
                (match tie_slot {
                  Some(slot) =>
                    tied_constraints[slot].unwrap_or(operand.constraint)
                  None => operand.constraint
                }) {
                FixedReg(reg) => reg_location(reg)
                PreservedHome => home
                AnyReg | AnyLocation if !phase_conflict &&
                  candidates[operand_index] is Some(location) => location
                AnyLocation if phase_conflict && home.is_spill() => home
                AnyReg | AnyLocation => {
                  let temporary = match
                    find_scratch_reg(
                      environment,
                      operand.vreg.class,
                      used_temps,
                      excluded_registers(operand_index),
                    ) {
                    Some(reg) => Some(reg)
                    None =>
                      borrow_allocatable_register(
                        plan,
                        function,
                        environment,
                        register_home_segments,
                        resident_by_register,
                        segments,
                        segments_by_value,
                        borrow_slots,
                        restored_residents,
                        block,
                        instruction_index,
                        block_order,
                        operand.vreg.class,
                        used_temps,
                      )
                  }
                  guard temporary is Some(reg) else {
                    raise ScratchRegisterUnavailable(
                      message="no register for spilled operand",
                    )
                  }
                  used_temps.push(reg)
                  reg_location(reg)
                }
              }
          }
          assigned[operand_index] = Some(selected)
          if tie_slot is Some(slot) {
            tied_locations[slot] = Some(selected)
          }
          resident_operand_segments[operand_index] = match
            operand_segments[operand_index] {
            Some(segment) if natural_locations[operand_index] == selected =>
              Some(segment)
            _ => None
          }
        }
        for operand_index, location in assigned {
          plan.sink.assign_operand(
            instruction,
            operand_index,
            location.unwrap(),
          )
        }
      }
      for timing in [OperandTiming::Early, Late] {
        for operand_index, operand in operands {
          if operand.timing != timing {
            continue
          }
          let selected = assigned[operand_index].unwrap()
          let home = if register_homes_only {
            selected
          } else {
            plan.sink.value_location(operand.vreg.id).unwrap()
          }
          if !(operand.role is Def) &&
            (forwarded.is_empty() || !forwarded[operand_index]) {
            match resident_operand_segments[operand_index] {
              Some(segment) => {
                let register = if selected.is_register() {
                  register_indexes.find(
                    environment.allocatable_regs,
                    selected.register_unchecked(),
                  )
                } else {
                  None
                }
                match register {
                  Some(index) if resident_by_register[index] != segment => {
                    add_use_transfer(plan, instruction, operand, home, selected)
                    resident_by_register[index] = segment
                  }
                  None =>
                    add_use_transfer(plan, instruction, operand, home, selected)
                  _ => ()
                }
              }
              None => {
                add_use_transfer(plan, instruction, operand, home, selected)
                if selected.is_register() {
                  if register_indexes.find(
                      environment.allocatable_regs,
                      selected.register_unchecked(),
                    )
                    is Some(index) {
                    resident_by_register[index] = -1
                  }
                }
              }
            }
          }
        }
        for operand_index, operand in operands {
          if operand.timing != timing ||
            !(operand.role is Def || operand.role is UseDef) {
            continue
          }
          let selected = assigned[operand_index].unwrap()
          let home = if register_homes_only {
            selected
          } else {
            plan.sink.value_location(operand.vreg.id).unwrap()
          }
          if home != selected &&
            (
              timing is Late ||
              (
                !operands.any(other => {
                  other.timing is Late &&
                  other.vreg == operand.vreg &&
                  !(other.role is Use)
                }) &&
                value_live_after_instruction(
                  function,
                  block,
                  instruction_index,
                  operand.vreg,
                  segments,
                  segments_by_value,
                  block_order,
                )
              )
            ) {
            plan.edits.push({
              value: operand.vreg,
              from: selected,
              to: home,
              position: After(instruction),
            })
          }
          if resident_operand_segments[operand_index] is Some(segment) &&
            selected.is_register() {
            if register_indexes.find(
                environment.allocatable_regs,
                selected.register_unchecked(),
              )
              is Some(index) {
              resident_by_register[index] = segment
            }
          } else if selected.is_register() {
            if register_indexes.find(
                environment.allocatable_regs,
                selected.register_unchecked(),
              )
              is Some(index) {
              resident_by_register[index] = -1
            }
          }
        }
        if timing == Early {
          for clobber in clobbers {
            if register_indexes.find(environment.allocatable_regs, clobber)
              is Some(index) {
              resident_by_register[index] = -1
            }
          }
        }
      }
      for (register, resident) in restored_residents {
        resident_by_register[register] = resident
      }
    }
  }
  place_split_transfers(
    plan, function, environment, register_indexes, successors, has_predecessor, loop_depths,
  )
}
