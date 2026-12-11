///|
/// External value for imports
#derive(Eq, Debug)
pub(all) enum ExternVal {
  Func(Int32) // function address in store
  Table(Int32) // table address in store
  Memory(Int32) // memory address in store
  Global(Int32) // global address in store
  Tag(Int32) // tag address in store (type index)
}

///|
pub impl Show for ExternVal with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub fn ExternVal::func(addr : Int32) -> ExternVal {
  Func(addr)
}

///|
pub fn ExternVal::table(addr : Int32) -> ExternVal {
  Table(addr)
}

///|
pub fn ExternVal::memory(addr : Int32) -> ExternVal {
  Memory(addr)
}

///|
pub fn ExternVal::global(addr : Int32) -> ExternVal {
  Global(addr)
}

///|
pub fn ExternVal::tag(addr : Int32) -> ExternVal {
  Tag(addr)
}
