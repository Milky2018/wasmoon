///|
/// A target physical register identified within one register class.
#derive(Eq)
#valtype
pub(all) struct PhysicalReg {
  id : Int32
  class : RegClass
}

///|
pub fn PhysicalReg::PhysicalReg(id : Int32, class : RegClass) -> PhysicalReg {
  { id, class, }
}

///|
pub impl Debug for PhysicalReg with fn to_repr(self) {
  Repr::literal("p\{self.id}:\{self.class.text()}")
}

///|
pub extend PhysicalReg with Debug::{to_repr}

///|
pub extend PhysicalReg with Eq::{not_equal, equal}
