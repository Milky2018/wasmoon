///|
struct StackSlot {
  owner : Ref[Unit]
  id : Int32
}

///|
fn StackSlot::StackSlot(owner : Ref[Unit], id : Int32) -> StackSlot {
  { owner, id, }
}

///|
pub impl Eq for StackSlot with fn equal(self, other) {
  physical_equal(self.owner, other.owner) && self.id == other.id
}

///|
pub impl Debug for StackSlot with fn to_repr(self) {
  Repr::literal("stack\{self.id}")
}

///|
priv struct StackSlotData {
  ty : ValueType
  size : Int32
  alignment : Int32
}

///|
#derive(Eq)
pub(all) enum Location {
  Register(PhysicalReg)
  Stack(StackSlot)
}

///|
pub impl Debug for Location with fn to_repr(self) {
  match self {
    Register(reg) => Repr(reg)
    Stack(slot) => Repr(slot)
  }
}

///|
#derive(Eq, Debug)
pub(all) enum EditKind {
  Spill(value~ : Value, reg~ : PhysicalReg, slot~ : StackSlot)
  Reload(value~ : Value, slot~ : StackSlot, reg~ : PhysicalReg)
  Move(value~ : Value, from~ : PhysicalReg, to~ : PhysicalReg)
  EdgeMove(
    source~ : Block,
    successor_index~ : Int32,
    value~ : Value,
    from~ : Location,
    to~ : Location,
  )
}

///|
/// Read-only summary of the transfers introduced by register allocation.
#derive(Eq, Debug)
pub struct AllocationStatistics {
  spill_slots : Int32
  spills : Int32
  reloads : Int32
  reg_moves : Int32
  spill_to_spill : Int32
}

///|
pub struct Edit {
  point : ProgramPoint?
  kind : EditKind
}

///|
pub fn Edit::spill(
  point : ProgramPoint,
  value : Value,
  reg : PhysicalReg,
  slot : StackSlot,
) -> Edit {
  { point: Some(point), kind: Spill(value~, reg~, slot~), }
}

///|
pub fn Edit::reload(
  point : ProgramPoint,
  value : Value,
  slot : StackSlot,
  reg : PhysicalReg,
) -> Edit {
  { point: Some(point), kind: Reload(value~, slot~, reg~), }
}

///|
pub fn Edit::register_move(
  point : ProgramPoint,
  value : Value,
  from : PhysicalReg,
  to : PhysicalReg,
) -> Edit {
  { point: Some(point), kind: Move(value~, from~, to~), }
}

///|
pub fn Edit::edge_move(
  source : Block,
  successor_index : Int32,
  value : Value,
  from : Location,
  to : Location,
) -> Edit {
  {
    point: None,
    kind: EdgeMove(source~, successor_index~, value~, from~, to~),
  }
}

///|
priv struct SafepointRootLocation {
  instruction : Instruction
  value : Value
  location : AllocationLocation
}

///|
/// The explicit prefix is followed by any implicit GC-root operands.
#valtype
priv struct AllocationOperandRange {
  start : Int32
  explicit_count : Int32
  count : Int32
}

///|
struct Allocation {
  source_owner : Ref[Unit]
  owner : Ref[Unit]
  function_name : String
  source_value_count : Int32
  source_block_count : Int32
  source_instruction_count : Int32
  value_types : Array[ValueType]
  operand_ranges : Array[AllocationOperandRange]
  operand_values : Array[Int32]
  value_locations : FixedArray[AllocationLocation?]
  operand_locations : FixedArray[AllocationLocation?]
  stack_slots : Array[StackSlotData]
  edits : Array[Edit]
  before_edits : FixedArray[Array[Edit]?]
  after_edits : FixedArray[Array[Edit]?]
  edge_edits : Map[(Int32, Int32), Array[Edit]]
  safepoint_roots : Array[SafepointRootLocation]
  safepoint_roots_by_instruction : Map[Int32, Array[Int32]]
}

///|
fn[Inst] Allocation::with_operand_ranges(
  function : Function[Inst],
  include_implicit~ : Bool,
) -> Allocation {
  let operand_values = if include_implicit {
    function.operands.map(operand => operand.vreg.id)
  } else {
    Array(capacity=function.operands.length())
  }
  let operand_ranges = function.instructions.map(data => {
    let explicit_count = data.operand_count
    if include_implicit {
      {
        start: data.operand_start,
        explicit_count,
        count: data.allocation_operand_count,
      }
    } else {
      let start = operand_values.length()
      for index in 0..<explicit_count {
        operand_values.push(
          function.operands[data.operand_start + index].vreg.id,
        )
      }
      { start, explicit_count, count: explicit_count, }
    }
  })
  let value_types = function.values.map(value => value.ty)
  {
    source_owner: function.owner,
    owner: Ref(()),
    function_name: function.name(),
    source_value_count: function.value_count(),
    source_block_count: function.block_count(),
    source_instruction_count: function.instruction_count(),
    value_types,
    operand_ranges,
    operand_values,
    value_locations: FixedArray::make(function.value_count(), None),
    operand_locations: FixedArray::make(operand_values.length(), None),
    stack_slots: [],
    edits: [],
    before_edits: FixedArray::make(function.instruction_count(), None),
    after_edits: FixedArray::make(function.instruction_count(), None),
    edge_edits: Map([]),
    safepoint_roots: [],
    safepoint_roots_by_instruction: Map([]),
  }
}

///|
pub fn[Inst] Allocation::for_function(function : Function[Inst]) -> Allocation {
  Allocation::with_operand_ranges(function, include_implicit=false)
}

///|
fn Allocation::owns_value(self : Allocation, value : Value) -> Bool {
  physical_equal(self.source_owner, value.owner) &&
  value.id >= 0 &&
  value.id < self.source_value_count
}

///|
fn Allocation::owns_instruction(
  self : Allocation,
  instruction : Instruction,
) -> Bool {
  physical_equal(self.source_owner, instruction.owner) &&
  instruction.id >= 0 &&
  instruction.id < self.source_instruction_count
}

///|
fn Allocation::owns_block(self : Allocation, block : Block) -> Bool {
  physical_equal(self.source_owner, block.owner) &&
  block.id >= 0 &&
  block.id < self.source_block_count
}

///|
fn Allocation::owns_slot(self : Allocation, slot : StackSlot) -> Bool {
  physical_equal(self.owner, slot.owner) &&
  slot.id >= 0 &&
  slot.id < self.stack_slots.length()
}

///|
fn Allocation::import_location(
  self : Allocation,
  location : Location,
) -> AllocationLocation? {
  match location {
    Register(reg) => Some(AllocationLocation::reg(reg))
    Stack(slot) =>
      if self.owns_slot(slot) {
        Some(AllocationLocation::spill(slot.id))
      } else {
        None
      }
  }
}

///|
fn Allocation::export_location(
  self : Allocation,
  location : AllocationLocation,
) -> Location? {
  if location.is_register() {
    Some(Register(location.register_unchecked()))
  } else {
    let index = location.spill_index_unchecked()
    if index >= 0 && index < self.stack_slots.length() {
      Some(Stack(StackSlot(self.owner, index)))
    } else {
      None
    }
  }
}

///|
fn Allocation::dense_location_matches(
  self : Allocation,
  location : AllocationLocation,
  ty : ValueType,
) -> Bool {
  if location.is_register() {
    location.register_unchecked().class == reg_class_for_value_type(ty)
  } else {
    let index = location.spill_index_unchecked()
    index >= 0 &&
    index < self.stack_slots.length() &&
    self.stack_slots[index].ty == ty
  }
}

///|
pub fn Allocation::source_instruction_count(self : Allocation) -> Int32 {
  self.source_instruction_count
}

///|
pub fn Allocation::create_stack_slot(
  self : Allocation,
  ty : ValueType,
  size : Int32,
  alignment : Int32,
) -> StackSlot {
  let slot = StackSlot(self.owner, self.stack_slots.length())
  self.stack_slots.push({ ty, size, alignment, })
  slot
}

///|
pub fn Allocation::stack_slot_count(self : Allocation) -> Int32 {
  self.stack_slots.length()
}

///|
pub fn Allocation::stack_slot_at(
  self : Allocation,
  index : Int32,
) -> StackSlot? {
  if index >= 0 && index < self.stack_slots.length() {
    Some(StackSlot(self.owner, index))
  } else {
    None
  }
}

///|
pub fn Allocation::stack_slot_type(
  self : Allocation,
  slot : StackSlot,
) -> ValueType? {
  if self.owns_slot(slot) {
    Some(self.stack_slots[slot.id].ty)
  } else {
    None
  }
}

///|
pub fn Allocation::stack_slot_size(
  self : Allocation,
  slot : StackSlot,
) -> Int32? {
  if self.owns_slot(slot) {
    Some(self.stack_slots[slot.id].size)
  } else {
    None
  }
}

///|
pub fn Allocation::stack_slot_alignment(
  self : Allocation,
  slot : StackSlot,
) -> Int32? {
  if self.owns_slot(slot) {
    Some(self.stack_slots[slot.id].alignment)
  } else {
    None
  }
}

///|
pub fn Allocation::assign_value(
  self : Allocation,
  value : Value,
  location : Location,
) -> Bool {
  if !self.owns_value(value) {
    return false
  }
  guard self.import_location(location) is Some(dense) else { return false }
  if !self.dense_location_matches(dense, self.value_types[value.id]) {
    return false
  }
  self.value_locations[value.id] = Some(dense)
  true
}

///|
/// Return the value's default transfer home.
///
/// A verified segmented allocation may keep the newest value in an
/// instruction- or edge-specific location until an edit returns it here.
pub fn Allocation::value_location(
  self : Allocation,
  value : Value,
) -> Location? {
  if self.owns_value(value) {
    self.value_locations[value.id].bind(location => {
      self.export_location(location)
    })
  } else {
    None
  }
}

///|
/// Return a canonical allocation location by dense value index.
///
/// Spill indices belong to this allocation and must not be used as public
/// stack-slot handles. Compiler infrastructure that needs such a handle must
/// call `stack_slot_at` on the same allocation.
pub fn Allocation::allocated_value_location_at(
  self : Allocation,
  value : Int32,
) -> AllocationLocation? {
  if value >= 0 && value < self.value_locations.length() {
    self.value_locations[value]
  } else {
    None
  }
}

///|
pub fn Allocation::assign_operand_location(
  self : Allocation,
  instruction : Instruction,
  operand_index : Int32,
  location : Location,
) -> Bool {
  if !self.owns_instruction(instruction) ||
    operand_index < 0 ||
    operand_index >= self.operand_ranges[instruction.id].explicit_count {
    return false
  }
  let index = self.operand_ranges[instruction.id].start + operand_index
  let value = self.operand_values[index]
  guard self.import_location(location) is Some(dense) else { return false }
  if !self.dense_location_matches(dense, self.value_types[value]) {
    return false
  }
  self.operand_locations[index] = Some(dense)
  true
}

///|
pub fn Allocation::assign_operand(
  self : Allocation,
  instruction : Instruction,
  operand_index : Int32,
  reg : PhysicalReg,
) -> Bool {
  self.assign_operand_location(instruction, operand_index, Register(reg))
}

///|
fn Allocation::assignment_for(
  self : Allocation,
  instruction : Instruction,
  operand_index : Int32,
) -> AllocationLocation? {
  if !self.owns_instruction(instruction) ||
    operand_index < 0 ||
    operand_index >= self.operand_ranges[instruction.id].explicit_count {
    return None
  }
  let index = self.operand_ranges[instruction.id].start + operand_index
  self.operand_locations[index]
}

///|
pub fn Allocation::operand_location(
  self : Allocation,
  instruction : Instruction,
  operand_index : Int32,
) -> Location? {
  guard self.assignment_for(instruction, operand_index) is Some(location) else {
    return None
  }
  self.export_location(location)
}

///|
/// Return a canonical allocation location by dense instruction and operand
/// indices. Spill indices belong to this allocation.
pub fn Allocation::allocated_operand_location_at(
  self : Allocation,
  instruction : Int32,
  operand : Int32,
) -> AllocationLocation? {
  if instruction < 0 || instruction >= self.operand_ranges.length() {
    return None
  }
  let range = self.operand_ranges[instruction]
  if operand >= 0 && operand < range.count {
    self.operand_locations[range.start + operand]
  } else {
    None
  }
}

///|
pub fn Allocation::add_edit(self : Allocation, edit : Edit) -> Bool {
  let valid = match edit.kind {
    Spill(value~, reg~, slot~) | Reload(value~, slot~, reg~) =>
      self.owns_value(value) &&
      self.owns_slot(slot) &&
      reg_class_for_value_type(self.value_types[value.id]) == reg.class &&
      self.stack_slots[slot.id].ty == self.value_types[value.id] &&
      edit.point is Some(point) &&
      physical_equal(point.owner, self.source_owner) &&
      self.owns_instruction(point.instruction)
    Move(value~, from~, to~) =>
      self.owns_value(value) &&
      from.class == reg_class_for_value_type(self.value_types[value.id]) &&
      to.class == from.class &&
      edit.point is Some(point) &&
      physical_equal(point.owner, self.source_owner) &&
      self.owns_instruction(point.instruction)
    EdgeMove(source~, successor_index~, value~, from~, to~) =>
      physical_equal(source.owner, self.source_owner) &&
      source.id >= 0 &&
      source.id < self.source_block_count &&
      successor_index >= 0 &&
      self.owns_value(value) &&
      self.location_matches(from, self.value_types[value.id]) &&
      self.location_matches(to, self.value_types[value.id])
  }
  if !valid {
    return false
  }
  self.append_edit(edit)
  true
}

///|
fn Allocation::append_edit(self : Allocation, edit : Edit) -> Unit {
  self.edits.push(edit)
  match edit.kind {
    EdgeMove(source~, successor_index~, ..) => {
      let key = (source.id, successor_index)
      match self.edge_edits.get(key) {
        Some(edits) => edits.push(edit)
        None => self.edge_edits[key] = [edit]
      }
    }
    _ =>
      if edit.point is Some(point) {
        let table = match point.placement {
          Before => self.before_edits
          After => self.after_edits
        }
        match table[point.instruction.id] {
          Some(edits) => edits.push(edit)
          None => table[point.instruction.id] = Some([edit])
        }
      }
  }
}

///|
/// Returns the allocation edits scheduled at one instruction point.
///
/// The returned view is read-only and remains valid while this allocation is
/// not mutated. Target emitters should query this index instead of scanning
/// `edits()` for every instruction.
pub fn Allocation::edits_at(
  self : Allocation,
  instruction : Instruction,
  placement : PointPlacement,
) -> ArrayView[Edit] {
  if !self.owns_instruction(instruction) {
    return []
  }
  let edits = match placement {
    Before => self.before_edits[instruction.id]
    After => self.after_edits[instruction.id]
  }
  match edits {
    Some(edits) => edits[:]
    None => []
  }
}

///|
/// Returns the allocation edits scheduled for one outgoing CFG edge.
///
/// The returned view is read-only and remains valid while this allocation is
/// not mutated. Target emitters should query this index instead of scanning
/// `edits()` for every edge.
pub fn Allocation::edge_edits_at(
  self : Allocation,
  source : Block,
  successor_index : Int32,
) -> ArrayView[Edit] {
  if !self.owns_block(source) ||
    successor_index < 0 ||
    self.edge_edits.is_empty() {
    return []
  }
  match self.edge_edits.get((source.id, successor_index)) {
    Some(edits) => edits[:]
    None => []
  }
}

///|
fn Allocation::record_safepoint_root(
  self : Allocation,
  root : SafepointRootLocation,
) -> Unit {
  let indices = match
    self.safepoint_roots_by_instruction.get(root.instruction.id) {
    Some(indices) => indices
    None => {
      let indices = []
      self.safepoint_roots_by_instruction[root.instruction.id] = indices
      indices
    }
  }
  indices.push(self.safepoint_roots.length())
  self.safepoint_roots.push(root)
}

///|
pub fn Allocation::add_safepoint_root(
  self : Allocation,
  instruction : Instruction,
  value : Value,
  location : Location,
) -> Bool {
  if !self.owns_instruction(instruction) || !self.owns_value(value) {
    return false
  }
  guard self.import_location(location) is Some(dense) else { return false }
  if !self.dense_location_matches(dense, self.value_types[value.id]) {
    return false
  }
  self.record_safepoint_root({ instruction, value, location: dense, })
  true
}

///|
pub fn Allocation::edits(self : Allocation) -> Array[Edit] {
  self.edits.copy()
}

///|
pub fn Allocation::edit_count(self : Allocation) -> Int32 {
  self.edits.length()
}

///|
pub fn Allocation::statistics(self : Allocation) -> AllocationStatistics {
  let mut spills = 0
  let mut reloads = 0
  let mut reg_moves = 0
  let mut spill_to_spill = 0
  for edit in self.edits {
    match edit.kind {
      Spill(..) => spills = spills + 1
      Reload(..) => reloads = reloads + 1
      Move(..) => reg_moves = reg_moves + 1
      EdgeMove(from~, to~, ..) =>
        match (from, to) {
          (Register(_), Stack(_)) => spills = spills + 1
          (Stack(_), Register(_)) => reloads = reloads + 1
          (Register(_), Register(_)) => reg_moves = reg_moves + 1
          (Stack(_), Stack(_)) => spill_to_spill = spill_to_spill + 1
        }
    }
  }
  {
    spill_slots: self.stack_slots.length(),
    spills,
    reloads,
    reg_moves,
    spill_to_spill,
  }
}

///|
pub fn Allocation::safepoint_roots(
  self : Allocation,
  instruction : Instruction,
) -> Array[(Value, Location)] {
  if !self.owns_instruction(instruction) {
    return []
  }
  let roots : Array[(Value, Location)] = []
  if self.safepoint_roots_by_instruction.get(instruction.id) is Some(indices) {
    for index in indices {
      let root = self.safepoint_roots[index]
      roots.push((root.value, self.export_location(root.location).unwrap()))
    }
  }
  roots
}

///|
#derive(Eq, Debug)
pub suberror AllocationVerifyError {
  SelectedFailure(cause~ : VCodeVerifyError)
  SourceMismatch
  MissingValueLocation(value~ : Value)
  ForeignLocation(value~ : Value)
  LocationClassMismatch(value~ : Value)
  MissingOperandLocation(instruction~ : Instruction, operand~ : Int32)
  OperandClassMismatch(instruction~ : Instruction, operand~ : Int32)
  RegisterConstraintViolation(instruction~ : Instruction, operand~ : Int32)
  FixedConstraintViolation(instruction~ : Instruction, operand~ : Int32)
  PreservedHomeConstraintViolation(instruction~ : Instruction, operand~ : Int32)
  TiedConstraintViolation(instruction~ : Instruction, operand~ : Int32)
  Interference(left~ : Value, right~ : Value, location~ : Location)
  ClobberViolation(instruction~ : Instruction, value~ : Value)
  InvalidStackSlotLayout(slot~ : StackSlot)
  InvalidEdit(index~ : Int32)
  MissingReload(instruction~ : Instruction, operand~ : Int32)
  InvalidEdgeMove(index~ : Int32)
  MissingSafepointRoot(instruction~ : Instruction, value~ : Value)
  UnexpectedSafepointRoot(instruction~ : Instruction, value~ : Value)
}

///|
pub impl Show for AllocationVerifyError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
struct FrameLayout {
  source_owner : Ref[Unit]
  allocation_owner : Ref[Unit]
  source_slot_count : Int32
  frame_size : Int32
  alignment : Int32
  slot_offsets : Array[Int32?]
}

///|
pub fn[Inst] FrameLayout::FrameLayout(
  function : Function[Inst],
  allocation : Allocation,
  frame_size : Int32,
  alignment : Int32,
) -> FrameLayout {
  {
    source_owner: function.owner,
    allocation_owner: allocation.owner,
    source_slot_count: allocation.stack_slot_count(),
    frame_size,
    alignment,
    slot_offsets: Array::make(allocation.stack_slot_count(), None),
  }
}

///|
pub fn FrameLayout::place_slot(
  self : FrameLayout,
  slot : StackSlot,
  offset : Int32,
) -> Bool {
  if !physical_equal(self.allocation_owner, slot.owner) ||
    slot.id < 0 ||
    slot.id >= self.source_slot_count {
    return false
  }
  self.slot_offsets[slot.id] = Some(offset)
  true
}

///|
pub fn FrameLayout::frame_size(self : FrameLayout) -> Int32 {
  self.frame_size
}

///|
pub fn FrameLayout::alignment(self : FrameLayout) -> Int32 {
  self.alignment
}

///|
pub fn FrameLayout::slot_offset(self : FrameLayout, slot : StackSlot) -> Int32? {
  if !physical_equal(self.allocation_owner, slot.owner) ||
    slot.id < 0 ||
    slot.id >= self.source_slot_count {
    return None
  }
  self.slot_offsets[slot.id]
}

///|
#derive(Eq, Debug)
pub suberror FrameVerifyError {
  AllocationFailure(cause~ : AllocationVerifyError)
  SourceMismatch
  InvalidFrameSize(size~ : Int32)
  InvalidFrameAlignment(alignment~ : Int32)
  MissingStackSlot(slot~ : StackSlot)
  MisalignedStackSlot(slot~ : StackSlot)
  OverlappingStackSlots(left~ : StackSlot, right~ : StackSlot)
  StackSlotOutOfFrame(slot~ : StackSlot)
}

///|
pub impl Show for FrameVerifyError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
#derive(Eq, Debug)
pub suberror EmissionVerifyError {
  FrameFailure(cause~ : FrameVerifyError)
}

///|
pub impl Show for EmissionVerifyError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}
