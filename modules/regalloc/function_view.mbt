///|
/// Read-only machine-function input consumed by register allocation.
///
/// Values and instructions have stable dense ids. Blocks passed to CFG methods
/// are dense layout indices; `block_id_at` maps them to the embedding's stable
/// block id for diagnostics and edge edits. The allocator may retain derived
/// liveness data, but does not retain the view.
pub(open) trait FunctionView {
  fn value_count(Self) -> Int32
  fn value_class(Self, Int32) -> RegClass
  fn value_spill_size(Self, Int32) -> Int32
  fn value_spill_alignment(Self, Int32) -> Int32
  fn values_share_spill_slot(Self, Int32, Int32) -> Bool
  fn has_spill_slot_classes(Self) -> Bool = _
  fn entry_value_count(Self) -> Int32
  fn entry_value_at(Self, Int32) -> VirtualReg
  fn block_count(Self) -> Int32
  fn block_id_at(Self, Int32) -> Int32
  fn block_parameter_count(Self, Int32) -> Int32
  fn block_parameter_at(Self, Int32, Int32) -> VirtualReg
  fn block_instruction_count(Self, Int32) -> Int32
  fn block_instruction_at(Self, Int32, Int32) -> Int32
  fn block_successor_count(Self, Int32) -> Int32
  fn block_successor_at(Self, Int32, Int32) -> Int32
  fn edge_argument_count(Self, Int32, Int32) -> Int32
  fn edge_argument_at(Self, Int32, Int32, Int32) -> VirtualReg
  fn instruction_operands(Self, Int32) -> ArrayView[Operand]
  fn instruction_clobbers(Self, Int32) -> ArrayView[PhysicalReg]
  fn instruction_returns_twice(Self, Int32) -> Bool = _
  fn instruction_reads_value_homes(Self, Int32) -> Bool = _
  fn instruction_reusable_inputs(Self, Int32) -> Int32 = _
}

///|
/// Opt in only when values_share_spill_slot is an equivalence relation.
/// The allocator can then check compatibility against one representative.
impl FunctionView with fn has_spill_slot_classes(_self) {
  false
}

///|
/// A second return restores registers but leaves the caller's stack modified.
impl FunctionView with fn instruction_returns_twice(_self, _instruction) {
  false
}

///|
/// Most instructions read their assigned operands. Embeddings that emit a
/// group of parallel transfers from canonical homes declare those extra reads.
impl FunctionView with fn instruction_reads_value_homes(_self, _instruction) {
  false
}

///|
/// Targets with two-address destructive encodings return a bitmask of input
/// operand indices (0..30) whose register the first output prefers to reuse
/// when their lifetimes do not overlap.
impl FunctionView with fn instruction_reusable_inputs(_self, _instruction) {
  0
}

///|
/// Physical-register policy supplied by the embedding target.
///
/// `scratch_regs` resolve allocator-inserted edits. The operand scratch subset
/// may additionally hold unconstrained instruction operands; targets may
/// restrict that subset when their emitter reserves scratch registers for local
/// expansion. Fixed-operand registers are reserved from both scratch roles and become
/// legal only when an instruction explicitly names one with `FixedReg`.
struct MachineEnv {
  allocatable_regs : Array[PhysicalReg]
  scratch_regs : Array[PhysicalReg]
  operand_scratch_regs : Array[PhysicalReg]
  fixed_operand_regs : Array[PhysicalReg]
}

///|
pub fn MachineEnv::MachineEnv(
  allocatable_regs : Array[PhysicalReg],
  scratch_regs : Array[PhysicalReg],
) -> MachineEnv {
  {
    allocatable_regs: allocatable_regs.copy(),
    scratch_regs: scratch_regs.copy(),
    operand_scratch_regs: scratch_regs.copy(),
    fixed_operand_regs: [],
  }
}

///|
/// Select the reserved scratch registers that may hold instruction operands.
/// Edit resolution continues to use the full scratch-register set.
pub fn MachineEnv::with_operand_scratch_regs(
  self : MachineEnv,
  operand_scratch_regs : Array[PhysicalReg],
) -> MachineEnv {
  { ..self, operand_scratch_regs: operand_scratch_regs.copy(), }
}

///|
/// Declare reserved registers that may be used only by matching `FixedReg`
/// instruction operands and peers required to share their location.
///
/// These registers are not value homes or allocator-chosen scratches. A fixed
/// operand may still require an explicit edit that moves its value into the
/// named register at the instruction boundary.
pub fn MachineEnv::with_fixed_operand_regs(
  self : MachineEnv,
  fixed_operand_regs : Array[PhysicalReg],
) -> MachineEnv {
  { ..self, fixed_operand_regs: fixed_operand_regs.copy(), }
}

///|
pub fn MachineEnv::allocatable_regs(self : MachineEnv) -> Array[PhysicalReg] {
  self.allocatable_regs.copy()
}

///|
pub fn MachineEnv::scratch_regs(self : MachineEnv) -> Array[PhysicalReg] {
  self.scratch_regs.copy()
}

///|
pub fn MachineEnv::operand_scratch_regs(
  self : MachineEnv,
) -> Array[PhysicalReg] {
  self.operand_scratch_regs.copy()
}

///|
pub fn MachineEnv::fixed_operand_regs(self : MachineEnv) -> Array[PhysicalReg] {
  self.fixed_operand_regs.copy()
}
