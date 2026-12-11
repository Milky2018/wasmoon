///|
fn volatile_bit(reg : @vcode.PhysicalReg, ty : @native.ValueType) -> UInt64 {
  guard is_allocatable(reg) else { return 0UL }
  match reg.class {
    Int if reg.id < 18 => 1UL << reg.id
    Int => 0UL
    // AAPCS64 preserves D8-D15 but not the high halves of Q8-Q15.
    _ if reg.id < 8 || reg.id > 15 || ty is V128 => 1UL << (32 + reg.id)
    _ => 0UL
  }
}

///|
fn live_call_registers(
  function : @vcode.Function[AArch64Inst],
  allocation : @vcode.Allocation,
) -> Map[Int32, UInt64] {
  @vcode.live_call_registers(
    function,
    allocation,
    volatile_bit,
    inst => {
      if is_function_input(inst) {
        Some(FunctionInput)
      } else if is_function_output(inst) {
        Some(FunctionOutput)
      } else if is_incoming_call_result(inst) {
        Some(IncomingCallResult)
      } else {
        None
      }
    },
    inst => {
      let incoming = if is_function_input(inst) {
        function_input(inst)
      } else {
        incoming_call_result(inst)
      }
      if incoming is Some((ty, source, operand_index)) {
        Incoming(ty~, source~, operand_index~)
      } else if inst is OutgoingReg(_, reg) {
        OutgoingReg(reg)
      } else {
        Other
      }
    },
    inst => inst is PreserveLiveCall(_),
  )
}

///|
fn call_save_size(mask : UInt64) -> Int32 {
  let ints = mask.to_uint().popcnt()
  (ints + 1) / 2 * 16 + (mask >> 32).popcnt() * 16
}

///|
/// Nest the call inside matching pushes and pops. SP is aligned at every
/// step and the frame pointer stays fixed while the runtime can suspend.
fn emit_preserving_call(
  buffer : CodeBuffer,
  mask : UInt64,
  target : @native.ExternalSymbol,
  argument : @vcode.PhysicalReg,
) -> Int32 {
  if mask == 0UL {
    emit_move(buffer, Ptr64, int_physical(0), argument)
    let offset = buffer.position()
    buffer.emit_word(0x94000000U)
    buffer.relocations.push(Relocation(offset, AArch64Call26, External(target)))
    return offset
  }
  let first = mask.ctz()
  let rest = mask & (mask - 1UL)
  let second = rest.ctz()
  let fp = first >= 32
  let pair = rest != 0UL && (second >= 32) == fp
  let (push, pop) = match (fp, pair) {
    (false, false) => (0xf81f0fe0U, 0xf84107e0U) // str/ldr X, 16-byte slot
    (true, false) => (0x3c9f0fe0U, 0x3cc107e0U) // str/ldr Q, 16-byte slot
    (false, true) => (0xa9bf03e0U, 0xa8c103e0U) // stp/ldp X, 16 bytes
    (true, true) => (0xadbf03e0U, 0xacc103e0U) // stp/ldp Q, 32 bytes
  }
  let fields = (first % 32).reinterpret_as_uint() |
    (if pair { (second % 32).reinterpret_as_uint() << 10 } else { 0U })
  buffer.emit_word(push | fields)
  let offset = emit_preserving_call(
    buffer,
    if pair {
      rest & (rest - 1UL)
    } else {
      rest
    },
    target,
    argument,
  )
  buffer.emit_word(pop | fields)
  offset
}
