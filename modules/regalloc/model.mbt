///|
pub type RegClass = @allocation_types.RegClass

///|
pub type OperandTiming = @allocation_types.OperandTiming

///|
pub type OperandRole = @allocation_types.OperandRole

///|
pub type PhysicalReg = @allocation_types.PhysicalReg

///|
pub type OperandConstraint = @allocation_types.AllocationConstraint

///|
pub type VirtualReg = @allocation_types.VirtualReg

///|
pub type Operand = @allocation_types.AllocationOperand

///|
pub type Location = @allocation_types.AllocationLocation

///|
fn reg_location(reg : PhysicalReg) -> Location {
  Location::reg(reg)
}

///|
fn spill_location(index : Int32) -> Location {
  Location::spill(index)
}

///|
fn physical_reg_key(reg : PhysicalReg) -> (Int32, Int32) {
  (physical_register_class_index(reg.class), reg.id)
}

///|
