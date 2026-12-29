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
fn[F : FunctionView, S : AllocationSink] borrow_allocatable_register(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  register_indexes : PhysicalRegisterIndex,
  register_home_segments : Array[Array[Int32]],
  resident_by_register : Array[Int32],
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  borrow_restores : Array[Int32?],
  restored_residents : Array[(Int32, Int32, Int32, Int32)],
  recent_value_by_register : Array[Int32],
  recent_use_tick_by_register : Array[Int32],
  block : Int32,
  instruction_index : Int32,
  block_order : Array[Int32],
  class : RegClass,
  used : Array[PhysicalReg],
  excluded : ArrayView[PhysicalReg],
  preferred~ : ArrayView[PhysicalReg] = [],
) -> PhysicalReg? {
  // Only build the home index when reserved scratch registers run out.
  // Homes and segment boundaries are fixed throughout operand assignment.
  if register_home_segments.is_empty() {
    for _ in environment.allocatable_regs {
      register_home_segments.push([])
    }
    for segment_id, segment in segments {
      if !(segment.location is Unassigned) &&
        plan.sink.value_location(segment.value.id) is Some(home) &&
        home.is_register() &&
        register_indexes.find(
          environment.allocatable_regs,
          home.register_unchecked(),
        )
        is Some(index) {
        register_home_segments[index].push(segment_id)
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
    borrow_restores.resize(function.value_count(), None)
  }
  let instruction = function.block_instruction_at(block, instruction_index)
  let point = operand_program_point(block, instruction_index, Early)
  let clobbers = function.instruction_clobbers(instruction)
  fn live_borrow_occupant(register_index : Int32) -> VirtualReg? {
    match
      live_home_value_at(
        register_home_segments, segments, register_index, point, block_order,
      ) {
      None => None
      Some(value) =>
        if function
          .instruction_operands(instruction)
          .any(op => op.vreg == value && !(op.role is Use)) ||
          !value_live_after_instruction(
            function, block, instruction_index, value, segments, segments_by_value,
            block_order,
          ) {
          None
        } else {
          Some(value)
        }
    }
  }
  fn can_borrow_without_restore(reg : PhysicalReg) -> Bool {
    if reg.class != class ||
      contains_physical_register(used, reg) ||
      contains_physical_register(excluded, reg) ||
      !environment.allocatable_regs.contains(reg) {
      return false
    }
    if contains_physical_register(clobbers, reg) {
      return true
    }
    guard register_indexes.find(environment.allocatable_regs, reg)
      is Some(register_index) else {
      return false
    }
    live_borrow_occupant(register_index) is None
  }
  for reg in preferred {
    if can_borrow_without_restore(reg) {
      return Some(reg)
    }
  }
  let mut best_free : (PhysicalReg, Int32)? = None
  let mut occupied_candidate : (PhysicalReg, Int32, VirtualReg)? = None
  for reg in environment.allocatable_regs {
    if reg.class != class ||
      contains_physical_register(used, reg) ||
      contains_physical_register(excluded, reg) {
      continue
    }
    // A phase-local borrow can use a clobbered register. Its incoming
    // contents would be lost at the clobber, so there is nothing to restore.
    if contains_physical_register(clobbers, reg) {
      return Some(reg)
    }
    let register_index = register_indexes
      .find(environment.allocatable_regs, reg)
      .unwrap()
    // A cached copy of a spill home can be discarded. Prefer uncached or
    // least-recently-used free registers so spilled values stay cached across
    // interleaved instructions instead of thrashing on the first register.
    match live_borrow_occupant(register_index) {
      None => {
        if recent_value_by_register[register_index] < 0 {
          return Some(reg)
        }
        let tick = recent_use_tick_by_register[register_index]
        if !(best_free is Some((_, best_tick)) && best_tick <= tick) {
          best_free = Some((reg, tick))
        }
      }
      Some(value) =>
        if occupied_candidate is None {
          occupied_candidate = Some((reg, register_index, value))
        }
    }
  }
  if best_free is Some((reg, _)) {
    return Some(reg)
  }
  guard occupied_candidate is Some((reg, index, occupant)) else { return None }
  let occupant_location = reg_location({ ..reg, class: occupant.class, })
  // Early and late operands can borrow the same register. The first borrow
  // already scheduled its restore and may have kept the occupant spilled
  // across the previous instruction. Saving it again would copy a temporary.
  if borrow_restores[occupant.id] is Some(i) &&
    plan.edits[i].position == After(instruction) &&
    plan.edits[i].to == occupant_location {
    return Some(reg)
  }
  restored_residents.push(
    (
      index,
      resident_by_register[index],
      recent_value_by_register[index],
      recent_use_tick_by_register[index],
    ),
  )
  // The last restore also identifies the occupant's private save slot.
  // A late borrow can follow an early read of the occupant, which still
  // needs the previous restore even when the two borrows are adjacent.
  let mut save = true
  let slot = match borrow_restores[occupant.id] {
    Some(i) => {
      let previous = plan.edits[i]
      if instruction_index > 0 &&
        previous.position ==
        After(function.block_instruction_at(block, instruction_index - 1)) &&
        previous.to == occupant_location &&
        !function.instruction_reads_value_homes(instruction) &&
        !function
        .instruction_operands(instruction)
        .any(op => op.vreg == occupant) {
        // Keep edit indices stable until all operands have been assigned.
        plan.edits[i] = { ..previous, to: previous.from, }
        save = false
      }
      previous.from
    }
    None =>
      spill_location(
        plan.sink.create_spill_slot(
          occupant.id,
          function.value_spill_size(occupant.id),
          function.value_spill_alignment(occupant.id),
        ),
      )
  }
  if save {
    plan.edits.push({
      value: occupant,
      from: occupant_location,
      to: slot,
      position: Before(instruction),
    })
  }
  borrow_restores[occupant.id] = Some(plan.edits.length())
  plan.edits.push({
    value: occupant,
    from: slot,
    to: occupant_location,
    position: After(instruction),
  })
  Some(reg)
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
    guard segment.location is SegmentReg(reg) &&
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
        if operand_writes_early(operand) {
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
/// A register home guarantees that every segment uses that register. Only
/// spill homes need segment identity to suppress redundant reloads.
fn[S : AllocationSink] prepare_instruction_home_operands(
  sink : S,
  operands : ArrayView[Operand],
  locations : Array[Location],
) -> Bool {
  locations.clear()
  let mut early_def = false
  let mut late_use = false
  for operand in operands {
    if operand.tie_id >= 0 {
      return false
    }
    if operand_writes_early(operand) {
      early_def = true
    }
    if operand_reads_late(operand) {
      late_use = true
    }
    guard sink.value_location(operand.vreg.id) is Some(home) &&
      home.is_register() else {
      return false
    }
    let reg = home.register_unchecked()
    if operand.constraint is FixedReg(required) && required != reg {
      return false
    }
    locations.push(home)
  }
  !(early_def && late_use)
}

///|
#valtype
priv struct PlacementSite {
  block : Int32
  instruction_index : Int32
  operands : ArrayView[Operand]
}

///|
#valtype
priv struct PlacedOperand {
  index : Int32
  location : Location
  next : Int32
}

///|
fn[F : FunctionView, S : AllocationSink] assign_segment_operands(
  plan : AllocationWork[S],
  function : F,
  environment : MachineEnv,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  block_order~ : Array[Int32] = [],
  loop_depths~ : Array[Int32] = [],
  session~ : AllocationSession = AllocationSession(),
) -> Unit raise VerifyError {
  if try_assign_home_operands(plan, function, segments) {
    return
  }
  let borrow_restores : Array[Int32?] = []
  let register_indexes = PhysicalRegisterIndex::for_session(
    session,
    environment.allocatable_regs,
  )
  let register_home_segments : Array[Array[Int32]] = []
  // Link entry segments in their original order without allocating a list
  // for every block. Only segments starting at block entry participate.
  let first_entry = FixedArray::make(function.block_count(), -1)
  let next_entry = FixedArray::make(segments.length(), -1)
  for segment_id in segments.length()>..0 {
    let segment = segments[segment_id]
    if segment.range.start.inst == -1 &&
      segment.range.start.block >= 0 &&
      segment.range.start.block < function.block_count() &&
      segment.location is SegmentReg(reg) &&
      plan.sink.value_location(segment.value.id) == Some(reg_location(reg)) {
      let block = segment.range.start.block
      next_entry[segment_id] = first_entry[block]
      first_entry[block] = segment_id
    }
  }
  let placement_heads : Array[Int32] = []
  let placements : Array[PlacedOperand] = []
  let forwarded : Array[Bool] = []
  let assignment_order : Array[Int32] = []
  let assigned : Array[Bool] = []
  let locations : Array[Location] = []
  let candidates : Array[Location?] = []
  let operand_segments : Array[Int32?] = []
  let blocked_temps : Array[PhysicalReg] = []
  let preferred_borrow_regs : Array[PhysicalReg] = []
  let restored_residents : Array[(Int32, Int32, Int32, Int32)] = []
  let tie_slot_by_id : Map[Int32, Int32] = Map([])
  let operand_tie_slots : Array[Int32?] = []
  let crosses_clobber : Array[Bool] = []
  let ties : Array[OperandTie] = []
  let protected_tied_homes : Array[(Int32, Location)] = []
  let resident_operand_segments : Array[Int32?] = []
  // Only values placed away from their home can leave a second copy
  // in the recent-register table when their home is redefined.
  let copied = FixedArray::make(function.value_count(), false)
  let timings : FixedArray[OperandTiming] = [Early, Late]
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
  let recent_value_by_register = Array::make(
    environment.allocatable_regs.length(),
    -1,
  )
  let recent_use_tick_by_register = Array::make(
    environment.allocatable_regs.length(),
    -2,
  )
  fn early_result_live_out(
    block : Int32,
    instruction_index : Int32,
    operands : ArrayView[Operand],
    value : VirtualReg,
  ) -> Bool {
    !operands.any(op => {
      op.vreg == value && op.timing is Late && !(op.role is Use)
    }) &&
    value_live_after_instruction(
      function, block, instruction_index, value, segments, segments_by_value, block_order,
    )
  }
  // Pass the current instruction explicitly so the placement helpers only
  // capture the scratch arrays once, outside the instruction loop.
  fn place_operand_ties(site : PlacementSite) -> Unit raise VerifyError {
    let { block, instruction_index, operands, } = site
    fn conflicts_with_tie(slot : Int32, index : Int32) -> Bool {
      guard operand_tie_slots[index] != Some(slot) else { return false }
      let phases = OperandPhases::empty().with_operand(
        operands[index],
        !forwarded.is_empty() && forwarded[index],
      )
      if operand_tie_slots[index] is Some(_) {
        // An unplaced group's proposals do not yet locate its outputs.
        // Its full interference is checked when the group is placed.
        return ties[slot].phases.reads_conflict(phases)
      }
      let live_out = phases.early_def is Present(value) &&
        ties[slot].phases.late_def is Present(_) &&
        early_result_live_out(block, instruction_index, operands, value)
      ties[slot].phases.interferes({ ..phases, early_live_out: live_out, })
    }
    // A mandated tie cannot move. Relocate flexible operands whose
    // candidate would be overwritten by its preload or an early write.
    for slot, group in ties {
      let required = match group.constraint {
        FixedReg(reg) => reg_location(reg)
        PreservedHome => group.preserved_home.unwrap()
        _ => continue
      }
      group.location = Some(required)
      for index, operand in operands {
        if candidates[index] is Some(location) &&
          move_aliases(location, required) &&
          conflicts_with_tie(slot, index) {
          let constraint = match operand_tie_slots[index] {
            Some(other) => ties[other].constraint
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
    fn available_spill(index : Int32, used : Location) -> Location? {
      let op = operands[index]
      guard operand_tie_slots[index] is None &&
        op.constraint is AnyLocation &&
        plan.sink.value_location(op.vreg.id) is Some(home) &&
        home.is_spill() &&
        !move_aliases(home, used) else {
        return None
      }
      for slot, tie in ties {
        if tie.location is Some(other) &&
          move_aliases(other, home) &&
          conflicts_with_tie(slot, index) {
          return None
        }
      }
      Some(home)
    }
    fn conflicts_with_other_operands(
      slot : Int32,
      location : Location,
    ) -> Bool {
      for other, peer in ties {
        if other != slot &&
          peer.location is Some(used) &&
          move_aliases(used, location) &&
          ties[slot].phases.interferes(peer.phases) {
          return true
        }
      }
      for index in 0..<operands.length() {
        if operand_tie_slots[index] is Some(peer) &&
          ties[peer].location is Some(_) {
          continue
        }
        if candidates[index] is Some(other) &&
          move_aliases(other, location) &&
          conflicts_with_tie(slot, index) &&
          available_spill(index, location) is None {
          return true
        }
      }
      false
    }
    fn overwrites_live_input(slot : Int32, location : Location) -> Bool {
      protected_tied_homes.any(entry => {
        entry.0 == slot && move_aliases(entry.1, location)
      })
    }
    fn different_spill_home(value : PhaseValue, location : Location) -> Bool {
      value is Present(v) &&
      plan.sink.value_location(v.id) is Some(home) &&
      home.is_spill() &&
      home != location
    }
    // Commit one location per group so later ties see its actual reads
    // and writes, regardless of the order of the instruction's operands.
    for slot, group in ties {
      if !(group.constraint is AnyReg || group.constraint is AnyLocation) {
        if group.location is Some(location) &&
          overwrites_live_input(slot, location) &&
          group.phases.incoming is Present(input) &&
          !operands.any(op => op.vreg == input && !(op.role is Use)) &&
          value_live_after_instruction(
            function, block, instruction_index, input, segments, segments_by_value,
            block_order,
          ) {
          raise InvalidPlan(message="tied output overwrites a live input home")
        }
        if group.location is Some(location) &&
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
          !environment.scratch_regs.any(reg => reg.class == operand.vreg.class) &&
          (
            different_spill_home(group.phases.incoming, location) ||
            different_spill_home(group.phases.late_def, location) ||
            (
              group.phases.early_live_out &&
              different_spill_home(group.phases.early_def, location)
            )
          ) {
          // Both preloads and writebacks between spill slots need a move scratch.
          candidates[index] = None
          continue
        }
        if overwrites_live_input(slot, location) ||
          conflicts_with_other_operands(slot, location) {
          candidates[index] = None
        } else if group.location is None ||
          (group.constraint is AnyLocation && operand.role is Use) {
          group.location = Some(location)
        }
      }
      if group.location is Some(location) {
        for index in 0..<operands.length() {
          if candidates[index] is Some(other) &&
            move_aliases(other, location) &&
            conflicts_with_tie(slot, index) &&
            available_spill(index, location) is Some(home) {
            candidates[index] = Some(home)
          }
        }
      }
    }
    for index in 0..<operands.length() {
      if operand_tie_slots[index] is Some(slot) {
        candidates[index] = ties[slot].location
      }
    }
  }
  fn operand_phases(site : PlacementSite, index : Int32) -> OperandPhases {
    if operand_tie_slots[index] is Some(slot) {
      return ties[slot].phases
    }
    let phases = OperandPhases::empty().with_operand(
      site.operands[index],
      false,
    )
    {
      ..phases,
      early_live_out: phases.early_def is Present(v) &&
      early_result_live_out(
        site.block,
        site.instruction_index,
        site.operands,
        v,
      ),
    }
  }
  fn peer_location(
    site : PlacementSite,
    index : Int32,
    include_candidates : Bool,
  ) -> Location? {
    match (operand_tie_slots[index], assigned[index]) {
      (Some(slot), _) => ties[slot].location
      (None, true) => Some(locations[index])
      (None, false) if include_candidates ||
        site.operands[index].constraint is FixedReg(_) ||
        site.operands[index].constraint is PreservedHome => candidates[index]
      _ => None
    }
  }
  fn placement_bucket(location : Location) -> Int32 {
    let id = if location.is_register() {
      location.register_unchecked().id
    } else {
      location.spill_index_unchecked()
    }
    (id.hash() & 0x7fffffff) % placement_heads.length()
  }
  fn record_placement(
    site : PlacementSite,
    index : Int32,
    location : Location,
  ) -> Unit {
    let bucket = placement_bucket(location)
    let head = placement_heads[bucket]
    for i = head; i >= 0; i = placements[i].next {
      let peer = placements[i]
      if move_aliases(peer.location, location) &&
        operand_phases(site, peer.index) == operand_phases(site, index) {
        return
      }
    }
    placement_heads[bucket] = placements.length()
    placements.push({ index, location, next: head, })
  }
  fn conflicts_with_placed(
    site : PlacementSite,
    index : Int32,
    location : Location,
  ) -> Bool {
    let head = placement_heads[placement_bucket(location)]
    for i = head; i >= 0; i = placements[i].next {
      let peer = placements[i]
      if move_aliases(peer.location, location) &&
        operand_phases(site, index).interferes(operand_phases(site, peer.index)) {
        return true
      }
    }
    false
  }
  fn excluded_registers(
    index : Int32,
    clobbers : ArrayView[PhysicalReg],
  ) -> ArrayView[PhysicalReg] {
    if crosses_clobber[index] ||
      (operand_tie_slots[index] is Some(slot) && ties[slot].crosses_clobber) {
      clobbers
    } else {
      []
    }
  }
  for block in 0..<function.block_count() {
    resident_by_register.fill(-1)
    recent_value_by_register.fill(-1)
    recent_use_tick_by_register.fill(-2)
    if has_predecessor[block] {
      for segment_id = first_entry[block]
          segment_id >= 0
          segment_id = next_entry[segment_id] {
        guard segments[segment_id].location is SegmentReg(reg) else { continue }
        if register_indexes.find(environment.allocatable_regs, reg)
          is Some(index) {
          resident_by_register[index] = segment_id
          recent_value_by_register[index] = segments[segment_id].value.id
          recent_use_tick_by_register[index] = -1
        }
      }
    }
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      let operands = function.instruction_operands(instruction)
      let clobbers = function.instruction_clobbers(instruction)
      if operands.is_empty() && clobbers.is_empty() {
        continue
      }
      let register_homes_only = prepare_instruction_home_operands(
        plan.sink,
        operands,
        locations,
      )
      // The home path already ruled out an early definition with a late read.
      let operands = if register_homes_only {
        forwarded.clear()
        operands
      } else {
        link_internal_reads(operands, forwarded)
      }
      restored_residents.clear()
      if !register_homes_only {
        assignment_order.clear()
        assigned.clear()
        locations.clear()
        candidates.clear()
        operand_segments.clear()
        tie_slot_by_id.clear()
        operand_tie_slots.clear()
        ties.clear()
        protected_tied_homes.clear()
        crosses_clobber.clear()
        let late = operand_program_point(block, instruction_index, Late)
        resident_operand_segments.clear()
        for operand_index, operand in operands {
          let crosses = !clobbers.is_empty() &&
            operand_crosses_clobber(
              operand, operands, late, segments, segments_by_value, block_order,
            )
          crosses_clobber.push(crosses)
          assigned.push(false)
          resident_operand_segments.push(None)
          let tie_slot = if operand.tie_id < 0 {
            None
          } else {
            match tie_slot_by_id.get(operand.tie_id) {
              Some(slot) => Some(slot)
              None => {
                let slot = ties.length()
                tie_slot_by_id[operand.tie_id] = slot
                ties.push({
                  constraint: AnyLocation,
                  preserved_home: None,
                  location: None,
                  crosses_clobber: false,
                  phases: OperandPhases::empty(),
                })
                Some(slot)
              }
            }
          }
          operand_tie_slots.push(tie_slot)
          if tie_slot is Some(slot) {
            let group = ties[slot]
            let internal_read = !forwarded.is_empty() &&
              forwarded[operand_index]
            let phases = OperandPhases::empty().with_operand(
              operand, internal_read,
            )
            let live_out = phases.early_def is Present(value) &&
              early_result_live_out(block, instruction_index, operands, value)
            if group.phases.interferes({ ..phases, early_live_out: live_out, }) {
              raise InvalidPlan(
                message="tied operands have overlapping phase lifetimes",
              )
            }
            group.phases = {
              ..group.phases.with_operand(operand, internal_read),
              early_live_out: group.phases.early_live_out || live_out,
            }
            if crosses {
              group.crosses_clobber = true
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
              if group.preserved_home is Some(previous) && previous != home {
                raise InvalidPlan(
                  message="tied operands require different preserved homes",
                )
              }
              group.preserved_home = Some(home)
              AnyLocation
            } else {
              operand.constraint
            }
            group.constraint = match group.constraint {
              FixedReg(required) =>
                match requirement {
                  FixedReg(other) if other != required =>
                    raise InvalidPlan(
                      message="tied operands require different fixed registers",
                    )
                  _ => FixedReg(required)
                }
              AnyReg =>
                match requirement {
                  FixedReg(required) => FixedReg(required)
                  _ => AnyReg
                }
              AnyLocation | PreservedHome => requirement
            }
          }
        }
        for group in ties {
          if group.preserved_home is Some(home) {
            match group.constraint {
              AnyReg if home.is_spill() =>
                raise InvalidPlan(
                  message="tied register operand requires a spill home",
                )
              FixedReg(reg) if home != reg_location(reg) =>
                raise InvalidPlan(
                  message="tied fixed register differs from preserved home",
                )
              _ =>
                group.constraint = match home.register() {
                  Some(reg) => FixedReg(reg)
                  None => PreservedHome
                }
            }
          }
        }
        for operand_index, operand in operands {
          let home = plan.sink.value_location(operand.vreg.id).unwrap()
          // Even in a mixed instruction, only spill homes can have a
          // different natural location or need reload tracking.
          let segment = if home.is_spill() {
            segment_at(
              segments,
              segments_by_value,
              operand.vreg,
              operand_program_point(block, instruction_index, operand.timing),
              block_order,
            )
          } else {
            None
          }
          operand_segments.push(segment)
          let natural = match segment {
            Some(segment) =>
              match segments[segment].location {
                SegmentReg(reg) => reg_location(reg)
                SegmentSpill | Unassigned => home
              }
            None => home
          }
          locations.push(natural)
          let any_location = if operand.role is Def { home } else { natural }
          let tie_slot = operand_tie_slots[operand_index]
          let constraint = match tie_slot {
            Some(slot) => ties[slot].constraint
            None => operand.constraint
          }
          let excluded = excluded_registers(operand_index, clobbers)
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
                Some(slot) => ties[slot].preserved_home.unwrap()
                None => home
              }
          }
          let candidate = if preferred.is_spill() {
            if constraint is AnyReg {
              None
            } else {
              Some(preferred)
            }
          } else if !excluded.is_empty() &&
            contains_physical_register(excluded, preferred.register_unchecked()) {
            if constraint is AnyLocation && home.is_spill() {
              Some(home)
            } else {
              None
            }
          } else {
            Some(preferred)
          }
          candidates.push(candidate)
          if clobbers.is_empty() || !excluded.is_empty() {
            assignment_order.push(operand_index)
          }
        }
        let site : PlacementSite = { block, instruction_index, operands, }
        if !ties.is_empty() {
          place_operand_ties(site)
        }
        // Reuse one bucket per operand, independent of the register ID space.
        // Aliased register classes must land in the same bucket.
        placements.clear()
        reset_dense_array(placement_heads, operands.length(), -1)
        // Fixed operands and ties constrain even the first assignment.
        for index in 0..<operands.length() {
          if peer_location(site, index, false) is Some(location) {
            record_placement(site, index, location)
          }
        }
        // Reserve surviving scratch registers before assigning the other operands.
        if assignment_order.length() < operands.length() {
          for operand_index in 0..<operands.length() {
            if excluded_registers(operand_index, clobbers).is_empty() {
              assignment_order.push(operand_index)
            }
          }
        }
        for operand_index in assignment_order {
          let operand = operands[operand_index]
          let tie_slot = operand_tie_slots[operand_index]
          let tied_location : Location? = match tie_slot {
            Some(slot) => ties[slot].location
            None => None
          }
          // A candidate can overlap another operand when segment splitting
          // or a fixed constraint changes the location used by this instruction.
          // Keep mandated locations and already placed operands.
          if tie_slot is None &&
            candidates[operand_index] is Some(candidate) &&
            conflicts_with_placed(site, operand_index, candidate) {
            if !(operand.constraint is AnyReg ||
              operand.constraint is AnyLocation) {
              raise InvalidPlan(
                message="overlapping operands require the same location",
              )
            }
            let home = plan.sink.value_location(operand.vreg.id).unwrap()
            candidates[operand_index] = if operand.constraint is AnyLocation &&
              home.is_spill() &&
              home != candidate &&
              !conflicts_with_placed(site, operand_index, home) {
              Some(home)
            } else {
              None
            }
          }
          let selected = match tied_location {
            Some(location) => location
            None =>
              match
                (match tie_slot {
                  Some(slot) => ties[slot].constraint
                  None => operand.constraint
                }) {
                FixedReg(reg) => reg_location(reg)
                PreservedHome =>
                  plan.sink.value_location(operand.vreg.id).unwrap()
                AnyReg | AnyLocation if candidates[operand_index]
                  is Some(location) => location
                AnyReg | AnyLocation => {
                  // A temporary can reuse a read's register once that phase's
                  // reads have finished. Check the whole tie for each location.
                  blocked_temps.clear()
                  let phases = operand_phases(site, operand_index)
                  for other in 0..<operands.length() {
                    let peer = operand_tie_slots[other]
                    if other == operand_index ||
                      (tie_slot is Some(_) && peer == tie_slot) {
                      continue
                    }
                    if peer_location(site, other, true) is Some(loc) &&
                      loc.is_register() &&
                      phases.interferes(operand_phases(site, other)) {
                      blocked_temps.push(loc.register_unchecked())
                    }
                  }
                  let excluded = excluded_registers(operand_index, clobbers)
                  let temporary = match
                    find_scratch_reg(
                      environment,
                      operand.vreg.class,
                      blocked_temps,
                      excluded,
                    ) {
                    Some(reg) => Some(reg)
                    None => {
                      preferred_borrow_regs.clear()
                      if !(operand.role is Def) {
                        for reg in environment.allocatable_regs {
                          if reg.class == operand.vreg.class &&
                            register_indexes.find(
                              environment.allocatable_regs,
                              reg,
                            )
                            is Some(idx) &&
                            recent_value_by_register[idx] == operand.vreg.id {
                            preferred_borrow_regs.push(reg)
                          }
                        }
                      } else {
                        let reuse_mask = function.instruction_reusable_inputs(
                          instruction,
                        )
                        if reuse_mask != 0 &&
                          !operands[:operand_index].any(op => {
                            op.role is Def || op.role is UseDef
                          }) {
                          for u in 0..<operands.length() {
                            if u >= 31 {
                              break
                            }
                            if (reuse_mask & (1 << u)) != 0 &&
                              (
                                operands[u].role is Use ||
                                operands[u].role is UseDef
                              ) &&
                              assigned[u] &&
                              locations[u].is_register() {
                              preferred_borrow_regs.push(
                                locations[u].register_unchecked(),
                              )
                            }
                          }
                        }
                      }
                      borrow_allocatable_register(
                        plan,
                        function,
                        environment,
                        register_indexes,
                        register_home_segments,
                        resident_by_register,
                        segments,
                        segments_by_value,
                        borrow_restores,
                        restored_residents,
                        recent_value_by_register,
                        recent_use_tick_by_register,
                        block,
                        instruction_index,
                        block_order,
                        operand.vreg.class,
                        blocked_temps,
                        excluded,
                        preferred=preferred_borrow_regs[:],
                      )
                    }
                  }
                  guard temporary is Some(reg) else {
                    raise ScratchRegisterUnavailable(
                      message="no register for spilled operand",
                    )
                  }
                  reg_location(reg)
                }
              }
          }
          if peer_location(site, operand_index, false) is None {
            record_placement(site, operand_index, selected)
          }
          assigned[operand_index] = true
          if tie_slot is Some(slot) {
            ties[slot].location = Some(selected)
          }
          resident_operand_segments[operand_index] = match
            operand_segments[operand_index] {
            Some(segment) if locations[operand_index] == selected =>
              Some(segment)
            _ => None
          }
          // Once placed, peers need the selected location instead of the
          // original segment location. Keep both paths unboxed in one buffer.
          locations[operand_index] = selected
        }
      }
      for operand_index, location in locations {
        plan.sink.assign_operand(instruction, operand_index, location)
      }
      for timing in timings {
        for operand_index, operand in operands {
          let { timing: phase, role, vreg, .. } = operand
          if phase != timing ||
            role is Def ||
            (!forwarded.is_empty() && forwarded[operand_index]) {
            continue
          }
          let selected = locations[operand_index]
          let home = if register_homes_only {
            selected
          } else {
            plan.sink.value_location(vreg.id).unwrap()
          }
          let register = if selected.is_register() {
            register_indexes.find(
              environment.allocatable_regs,
              selected.register_unchecked(),
            )
          } else {
            None
          }
          if register is Some(index) {
            recent_value_by_register[index] = vreg.id
            recent_use_tick_by_register[index] = instruction_index
          }
          if register_homes_only {
            if register is Some(index) {
              resident_by_register[index] = -1
            }
            continue
          }
          if selected != home {
            copied[vreg.id] = true
          }
          match resident_operand_segments[operand_index] {
            Some(segment) =>
              match register {
                Some(index) if resident_by_register[index] != segment => {
                  add_use_transfer(plan, instruction, vreg, home, selected)
                  resident_by_register[index] = segment
                }
                None =>
                  add_use_transfer(plan, instruction, vreg, home, selected)
                _ => ()
              }
            None => {
              add_use_transfer(plan, instruction, vreg, home, selected)
              if register is Some(index) {
                resident_by_register[index] = -1
              }
            }
          }
        }
        for operand_index, operand in operands {
          let { timing: phase, role, vreg, .. } = operand
          if phase != timing || !(role is Def || role is UseDef) {
            continue
          }
          let selected = locations[operand_index]
          let home = if register_homes_only {
            selected
          } else {
            plan.sink.value_location(vreg.id).unwrap()
          }
          if home != selected &&
            (
              timing is Late ||
              early_result_live_out(block, instruction_index, operands, vreg)
            ) {
            plan.edits.push({
              value: vreg,
              from: selected,
              to: home,
              position: After(instruction),
            })
          }
          let resident = if register_homes_only {
            None
          } else {
            resident_operand_segments[operand_index]
          }
          // A redirected definition can update a value without changing its
          // segment id. Drop the old copy in the segment's assigned register.
          if !register_homes_only &&
            resident is None &&
            operand_segments[operand_index] is Some(segment) &&
            segments[segment].location is SegmentReg(reg) &&
            register_indexes.find(environment.allocatable_regs, reg)
            is Some(index) &&
            resident_by_register[index] == segment {
            resident_by_register[index] = -1
          }
          if selected != home {
            copied[vreg.id] = true
          }
          if copied[vreg.id] {
            for slot, occupant in recent_value_by_register {
              if occupant == vreg.id {
                recent_value_by_register[slot] = -1
                recent_use_tick_by_register[slot] = -2
              }
            }
          }
          if selected.is_register() &&
            register_indexes.find(
              environment.allocatable_regs,
              selected.register_unchecked(),
            )
            is Some(index) {
            resident_by_register[index] = resident.unwrap_or(-1)
            recent_value_by_register[index] = vreg.id
            recent_use_tick_by_register[index] = instruction_index
          }
        }
        if timing == Early {
          for clobber in clobbers {
            if register_indexes.find(environment.allocatable_regs, clobber)
              is Some(index) {
              resident_by_register[index] = -1
              recent_value_by_register[index] = -1
              recent_use_tick_by_register[index] = -2
            }
          }
        }
      }
      for (register, resident, recent, recent_tick) in restored_residents {
        resident_by_register[register] = resident
        recent_value_by_register[register] = recent
        recent_use_tick_by_register[register] = recent_tick
      }
    }
  }
  if !borrow_restores.is_empty() {
    plan.edits.retain(edit => edit.from != edit.to)
  }
  place_split_transfers(
    plan, function, environment, register_indexes, successors, has_predecessor, loop_depths,
  )
}
