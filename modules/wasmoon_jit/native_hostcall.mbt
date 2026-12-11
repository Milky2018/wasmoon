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

/// Native hostcall scratch-area access.

///|
/// Get the runtime store function address for the current JIT -> hostcall.
///
/// This value is set by `wasmoon_jit_hostcall` right before invoking the
/// MoonBit hostcall callback.
pub fn get_hostcall_func_addr() -> Int32 {
  c_jit_get_hostcall_func_idx()
}

///|
/// Get the pointer to the hostcall scratch `values_vec` buffer.
fn checked_hostcall_slot(slot : Int32) -> Int64 {
  guard slot >= 0 &&
    slot.to_int64() <
    get_hostcall_num_arg_slots().to_int64() +
    get_hostcall_num_result_slots().to_int64() else {
    abort("invalid hostcall slot")
  }
  c_jit_get_hostcall_values_ptr()
}

///|
pub fn hostcall_value_slot_read(slot : Int32) -> Int64 {
  native_value_slot_read(checked_hostcall_slot(slot), slot)
}

///|
pub fn hostcall_value_slot_write(slot : Int32, value : Int64) -> Unit {
  native_value_slot_write(checked_hostcall_slot(slot), slot, value)
}

///|
/// Get the number of argument *slots* in `values_vec`.
///
/// Note: slots are 8 bytes each; V128 occupies 2 slots.
pub fn get_hostcall_num_arg_slots() -> Int32 {
  c_jit_get_hostcall_num_args()
}

///|
/// Get the number of result *slots* in `values_vec`.
///
/// Note: slots are 8 bytes each; V128 occupies 2 slots.
pub fn get_hostcall_num_result_slots() -> Int32 {
  c_jit_get_hostcall_num_results()
}
