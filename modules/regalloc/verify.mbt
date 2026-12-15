///|
#derive(Debug)
pub suberror VerifyError {
  Unassigned(vreg~ : VirtualReg)
  FixedConstraintViolation(
    vreg~ : VirtualReg,
    required~ : PhysicalReg,
    actual~ : Location,
  )
  InvalidPreference(vreg~ : VirtualReg, preferred~ : PhysicalReg)
  IncorrectValue(vreg~ : VirtualReg, location~ : Location)
  ScratchRegisterUnavailable(message~ : String)
  InvalidPlan(message~ : String)
}
