///|
#valtype
priv enum RegisterReservation {
  InstructionClobber
  FixedOperand(Int32)
}

///|
#valtype
priv struct RegisterEvent {
  point : ProgramPoint
  reservation : RegisterReservation
}

///|
priv struct RegisterClobberPoints {
  events : Array[RegisterEvent]
  keys : Array[Int64]
}

///|
priv struct RegisterClobberIndex {
  by_register : Array[RegisterClobberPoints]
  mut lower_bound_hint : Int32
}

///|
#valtype
priv struct OptionalProgramPoint {
  present : Bool
  point : ProgramPoint
}

///|
fn no_program_point() -> OptionalProgramPoint {
  { present: false, point: ProgramPoint(-1, -1), }
}

///|
fn some_program_point(point : ProgramPoint) -> OptionalProgramPoint {
  { present: true, point, }
}

///|
priv struct PhysicalRegisterIndex {
  stride : Int32
  indexes : Array[Int32]
  aliases : Array[(Int32, Int32)]
}

///|
fn physical_register_class_index(class : RegClass) -> Int32 {
  match class {
    Int => 0
    Float => 1
    Vector => 2
    FpVector => 1
  }
}

///|
fn PhysicalRegisterIndex::for_session(
  session : AllocationSession,
  registers : Array[PhysicalReg],
) -> PhysicalRegisterIndex {
  let mut max_id = -1
  for register in registers {
    max_id = max_id.max(register.id)
  }
  // Real ISAs use compact register ids. Keep malformed or unconventional
  // embeddings from turning an external id into an unbounded allocation.
  let stride = if max_id >= 0 && max_id <= 255 { max_id + 1 } else { 0 }
  reset_dense_array(session.physical_register_indexes, stride * 3, -1)
  let index : PhysicalRegisterIndex = {
    stride,
    indexes: session.physical_register_indexes,
    aliases: [],
  }
  if stride > 0 {
    // The dense lookup uses the last typed slot for each physical register.
    for i = registers.length() - 1; i >= 0; i = i - 1 {
      let reg = registers[i]
      if reg.id >= 0 {
        let key = physical_register_class_index(reg.class) * stride + reg.id
        let owner = index.indexes[key]
        if owner >= 0 {
          index.aliases.push((i, owner))
        } else {
          index.indexes[key] = i
        }
      }
    }
  }
  if stride == 0 || registers.any(reg => reg.id < 0) {
    let first : Map[(Int32, Int32), Int32] = Map([])
    for i, reg in registers {
      if stride == 0 || reg.id < 0 {
        let key = physical_reg_key(reg)
        match first.get(key) {
          Some(owner) => index.aliases.push((i, owner))
          None => first[key] = i
        }
      }
    }
  }
  index
}

///|
fn same_physical_register(left : PhysicalReg, right : PhysicalReg) -> Bool {
  left.id == right.id &&
  physical_register_class_index(left.class) ==
  physical_register_class_index(right.class)
}

///|
fn alias_register_index(
  registers : ArrayView[PhysicalReg],
  target : PhysicalReg,
) -> Int32? {
  for index, reg in registers {
    if same_physical_register(reg, target) {
      return Some(index)
    }
  }
  None
}

///|
fn contains_physical_register(
  registers : ArrayView[PhysicalReg],
  target : PhysicalReg,
) -> Bool {
  alias_register_index(registers, target) is Some(_)
}

///|
fn PhysicalRegisterIndex::find(
  self : PhysicalRegisterIndex,
  registers : Array[PhysicalReg],
  register : PhysicalReg,
) -> Int32? {
  if self.stride > 0 && register.id >= 0 && register.id < self.stride {
    let index = self.indexes[physical_register_class_index(register.class) *
      self.stride +
      register.id]
    if index >= 0 {
      return Some(index)
    }
    return None
  }
  alias_register_index(registers, register)
}

///|
fn RegisterClobberIndex::RegisterClobberIndex(
  register_count : Int32,
) -> RegisterClobberIndex {
  let by_register : Array[RegisterClobberPoints] = []
  for _ in 0..<register_count {
    by_register.push({ events: [], keys: [], })
  }
  { by_register, lower_bound_hint: 0, }
}

///|
fn RegisterClobberIndex::reset(
  self : RegisterClobberIndex,
  register_count : Int32,
) -> Unit {
  self.lower_bound_hint = 0
  while self.by_register.length() < register_count {
    self.by_register.push({ events: [], keys: [], })
  }
  for register in self.by_register {
    register.events.clear()
    register.keys.clear()
  }
}

///|
fn[F : FunctionView] build_register_clobber_index(
  function : F,
  environment : MachineEnv,
  block_order : Array[Int32],
  register_indexes : PhysicalRegisterIndex,
  index~ : RegisterClobberIndex,
) -> RegisterClobberIndex {
  index.reset(environment.allocatable_regs.length())
  let timings : FixedArray[OperandTiming] = [Early, Late]
  for block in 0..<function.block_count() {
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      let early = ProgramPoint(block, instruction_index * 2)
      for clobber in function.instruction_clobbers(instruction) {
        if register_indexes.find(environment.allocatable_regs, clobber)
          is Some(register) {
          index.by_register[register].events.push({
            point: early,
            reservation: InstructionClobber,
          })
        }
      }
      let operands = function.instruction_operands(instruction)
      for timing in timings {
        let point = operand_program_point(block, instruction_index, timing)
        for operand in operands {
          guard operand.timing == timing &&
            operand.constraint is FixedReg(reg) &&
            register_indexes.find(environment.allocatable_regs, reg)
            is Some(register) else {
            continue
          }
          let events = index.by_register[register].events
          let event = { point, reservation: FixedOperand(operand.vreg.id), }
          // A fixed read and write can hand off the same register in one phase.
          // Reserve the home for the result so the input can be copied in before
          // the instruction, even when the input is still live afterwards.
          if events.last() is Some(previous) &&
            previous.point == point &&
            previous.reservation is FixedOperand(_) {
            if operand.role != Use {
              events[events.length() - 1] = event
            }
          } else {
            events.push(event)
          }
        }
      }
    }
  }
  let block_order_is_monotonic = for block in 1..<function.block_count() {
    if program_point_block_order(ProgramPoint(block - 1, 0), block_order) >
      program_point_block_order(ProgramPoint(block, 0), block_order) {
      break false
    }
  } nobreak {
    true
  }
  for clobbers in index.by_register {
    if !block_order_is_monotonic {
      clobbers.events.sort_by(fn(left, right) {
        left.point.compare_with_order(right.point, block_order)
      })
    }
    for event in clobbers.events {
      clobbers.keys.push(ordered_program_point_key(event.point, block_order))
    }
  }
  // Events are recorded once per physical register. Bundle probes use the
  // typed allocation slot, so each alias must see the same reservations.
  for (slot, owner) in register_indexes.aliases {
    index.by_register[slot].events.append(index.by_register[owner].events)
    index.by_register[slot].keys.append(index.by_register[owner].keys)
  }
  index
}

///|
fn RegisterClobberIndex::first_intersection(
  self : RegisterClobberIndex,
  register : Int32,
  segment_ids : Array[Int32],
  occupied : RegisterAllocationIndex,
) -> OptionalProgramPoint {
  guard !segment_ids.is_empty() else { return no_program_point() }
  let clobbers = self.by_register[register]
  let keys = clobbers.keys
  guard !keys.is_empty() else { return no_program_point() }
  let start = occupied.starts[segment_ids[0]]
  let mut lo = 0
  let mut hi = keys.length()
  // Calls often reserve several registers at the same points. Check both
  // sides in this register's own list before reusing a lower bound.
  let hint = self.lower_bound_hint
  if hint <= hi &&
    (hint == 0 || keys[hint - 1] < start) &&
    (hint == hi || keys[hint] >= start) {
    lo = hint
    hi = hint
  }
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if keys[mid] < start {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  self.lower_bound_hint = lo
  let mut segment_index = 0
  while lo < keys.length() && segment_index < segment_ids.length() {
    let segment = segment_ids[segment_index]
    let key = keys[lo]
    if key > occupied.ends[segment] {
      segment_index += 1
      continue
    }
    if key >= occupied.starts[segment] {
      let event = clobbers.events[lo]
      let conflicts = match event.reservation {
        // Clobbers occur after Early reads. A dying input may occupy the register.
        InstructionClobber => key < occupied.ends[segment]
        // Fixed operands occupy the phase itself, including singleton live ranges.
        FixedOperand(owner) => owner != occupied.segments[segment].value.id
      }
      if conflicts {
        return some_program_point(event.point)
      }
    }
    lo += 1
  }
  no_program_point()
}

///|
fn find_scratch_reg(
  environment : MachineEnv,
  class : RegClass,
  used : Array[PhysicalReg],
  excluded : ArrayView[PhysicalReg],
) -> PhysicalReg? {
  for reg in environment.operand_scratch_regs {
    if reg.class == class &&
      !contains_physical_register(used, reg) &&
      !contains_physical_register(excluded, reg) {
      return Some(reg)
    }
  }
  None
}

///|
fn[S] add_use_transfer(
  plan : AllocationWork[S],
  instruction : Int32,
  operand : Operand,
  home : Location,
  selected : Location,
) -> Unit {
  if home == selected {
    return
  }
  plan.edits.push({
    value: operand.vreg,
    from: home,
    to: selected,
    position: Before(instruction),
  })
}

///|
/// Add parallel copies for SSA block arguments to the live-through transfers
/// already placed during operand assignment.
fn[F : FunctionView, S : AllocationSink] assign_edge_transfers(
  plan : AllocationWork[S],
  function : F,
) -> Unit raise VerifyError {
  for block_index in 0..<function.block_count() {
    for successor_index in 0..<function.block_successor_count(block_index) {
      let target = function.block_successor_at(block_index, successor_index)
      let count = function
        .edge_argument_count(block_index, successor_index)
        .min(function.block_parameter_count(target))
      for argument_index in 0..<count {
        let argument = function.edge_argument_at(
          block_index, successor_index, argument_index,
        )
        let parameter = function.block_parameter_at(target, argument_index)
        guard plan.sink.value_location(argument.id) is Some(from) else {
          raise Unassigned(vreg=argument)
        }
        guard plan.sink.value_location(parameter.id) is Some(to) else {
          raise Unassigned(vreg=parameter)
        }
        if from != to {
          plan.edits.push({
            value: argument,
            from,
            to,
            position: Edge(
              source_block=function.block_id_at(block_index),
              successor_index~,
            ),
          })
        }
      }
    }
  }
}

///|
fn[F : FunctionView] verify_operand_preferences(
  function : F,
  environment : MachineEnv,
) -> Unit raise VerifyError {
  for block in 0..<function.block_count() {
    for instruction_index in 0..<function.block_instruction_count(block) {
      let instruction = function.block_instruction_at(block, instruction_index)
      for operand in function.instruction_operands(instruction) {
        if operand.preference is Some(preferred) &&
          (
            preferred.class != operand.vreg.class ||
            !environment.allocatable_regs.contains(preferred)
          ) {
          raise InvalidPreference(vreg=operand.vreg, preferred~)
        }
      }
    }
  }
}

///|
fn[F : FunctionView] allocate_segments_with_context(
  function : F,
  environment : MachineEnv,
  ranges : LiveRangeSet,
  session : AllocationSession,
  config~ : RegallocConfig = RegallocConfig(),
) -> (
  Array[AllocationSegment],
  Array[Array[Int32]],
  AllocationContext,
  Array[Int32],
  Array[SpillSet],
  Array[Int32],
) raise VerifyError {
  config.enter_phase(Some(SegmentConstruction))
  let loop_depths = ranges.loop_depths
  let (segments, segments_by_value) = build_allocation_segments(
    ranges,
    loop_depths~,
    allocatable=environment.allocatable_regs,
    preordered=true,
  )
  config.enter_phase(Some(BundleFormation))
  let bundle_plan = build_production_bundle_plan(
    function,
    ranges,
    segments,
    verify=config.verify,
  )
  config.enter_phase(Some(BundleAllocation))
  let (context, segment_owner, spill_sets, segment_spill_set, statistics) = allocate_bundles(
    function,
    environment,
    ranges,
    segments,
    segments_by_value,
    loop_depths,
    bundle_plan,
    session,
    verify=config.verify,
  )
  config.report_bundle_statistics(statistics)
  (
    segments, segments_by_value, context, segment_owner, spill_sets, segment_spill_set,
  )
}

///|
fn[F : FunctionView, S : AllocationSink] allocate_bundle_plan(
  function : F,
  environment : MachineEnv,
  session : AllocationSession,
  config : RegallocConfig,
  sink : S,
) -> AllocationWork[S] raise VerifyError {
  config.enter_phase(Some(LiveRanges))
  let ranges = build_function_live_ranges(function)
  let (segments, segments_by_value, _, _, spill_sets, segment_spill_set) = allocate_segments_with_context(
    function,
    environment,
    ranges,
    session,
    config~,
  )
  for value_segments in segments_by_value {
    if value_segments.length() < 2 {
      continue
    }
    value_segments.sort_by(fn(left, right) {
      let by_start = segments[left].range.start.compare_with_order(
        segments[right].range.start,
        ranges.block_order,
      )
      if by_start != 0 {
        by_start
      } else {
        left - right
      }
    })
  }
  let plan : AllocationWork[S] = { sink, edits: [], }
  config.enter_phase(Some(HomeAssignment))
  assign_value_homes(
    plan, function, environment, ranges, segments, segments_by_value, spill_sets,
    segment_spill_set,
  )
  config.enter_phase(Some(OperandAssignment))
  assign_segment_operands(
    plan,
    function,
    environment,
    segments,
    segments_by_value,
    session~,
    block_order=ranges.block_order,
    loop_depths=ranges.loop_depths,
  )
  config.enter_phase(Some(EdgeTransfers))
  assign_edge_transfers(plan, function)
  plan
}

///|
/// The phases proper: everything from the first `enter_phase` onwards.
///
/// Split out so the terminating event can be attached to every way this
/// returns. A single body cannot express that — MoonBit has no `finally`,
/// and a `raise` runs straight past a trailing call.
fn[F : FunctionView, S : AllocationSink] run_allocation_phases(
  function : F,
  environment : MachineEnv,
  session : AllocationSession,
  config : RegallocConfig,
  sink : S,
) -> Unit raise VerifyError {
  let plan = allocate_bundle_plan(function, environment, session, config, sink)
  config.enter_phase(Some(EditResolution))
  resolve_instruction_edits(plan, environment)
  if config.verify {
    config.enter_phase(Some(Verification))
    verify_function_allocation(function, environment, sink)
  }
}

///|
/// Allocate directly from a read-only machine-function view.
///
/// The observer sees `Some(phase)` as each phase begins and exactly one
/// `None` once the last one ends, *including when allocation fails*. A raise
/// used to skip that `None`, leaving whoever was measuring with a phase that
/// never ended — `Verification` most often, since verifying the finished
/// plan is both the likeliest raise and the last phase to open.
pub fn[F : FunctionView] allocate_function(
  function : F,
  environment : MachineEnv,
  config~ : RegallocConfig = RegallocConfig(),
) -> AllocationPlan raise VerifyError {
  AllocationSession().allocate_function(function, environment, config~)
}

///|
/// Allocate one function while retaining scratch capacity for the next serial
/// call on this session.
pub fn[F : FunctionView] AllocationSession::allocate_function(
  self : AllocationSession,
  function : F,
  environment : MachineEnv,
  config~ : RegallocConfig = RegallocConfig(),
) -> AllocationPlan raise VerifyError {
  let plan = AllocationPlan(function.value_count())
  self.allocate_into(function, environment, plan, config~)
  plan.seal_operand_storage(function)
  plan
}

///|
/// Allocate into fresh embedding-owned output storage. On failure, discard the
/// partially written sink. Verification queries the same output that is returned.
pub fn[F : FunctionView, S : AllocationSink] AllocationSession::allocate_into(
  self : AllocationSession,
  function : F,
  environment : MachineEnv,
  sink : S,
  config~ : RegallocConfig = RegallocConfig(),
) -> Unit raise VerifyError {
  {
    errdefer config.enter_phase(None)
    config.enter_phase(Some(InputValidation))
    verify_operand_preferences(function, environment)
    run_allocation_phases(function, environment, self, config, sink)
  }
  config.enter_phase(None)
}
