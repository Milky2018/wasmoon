///|
/// Borrowed values of one host callback. The view expires when the callback returns.
pub struct HostcallFrame {
  function : Int32
  arguments : Int32
  results : Int32
  priv base : Int64
  priv mut active : Bool
}

///|
pub fn HostcallFrame::argument(self : HostcallFrame, slot : Int32) -> Int64 {
  guard self.active && slot >= 0 && slot < self.arguments else {
    abort("invalid hostcall argument slot")
  }
  native_value_slot_read(self.base, slot)
}

///|
pub fn HostcallFrame::set_result(
  self : HostcallFrame,
  slot : Int32,
  value : Int64,
) -> Unit {
  guard self.active && slot >= 0 && slot < self.results else {
    abort("invalid hostcall result slot")
  }
  native_value_slot_write(self.base, self.arguments + slot, value)
}
