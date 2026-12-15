///|
/// Program counters captured by the current native trap activation.
pub fn captured_trap_pcs() -> Array[Int64] {
  guard c_jit_get_trap_pc() != 0L else { return [] }
  Array::makei(c_jit_get_trap_frame_count(), c_jit_get_trap_frame_pc)
}
