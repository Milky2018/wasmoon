///|
fn volatile_bit(reg : @vcode.PhysicalReg, ty : @native.ValueType) -> UInt64 {
  ignore(ty)
  guard is_allocatable(reg) && !is_callee_saved(reg) else { return 0UL }
  match reg.class {
    Int => 1UL << reg.id
    Float | Vector | FpVector => 1UL << (32 + reg.id)
  }
}

///|
fn live_call_registers(
  function : @vcode.Function[X64Inst],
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
/// Save live volatile registers locally around a rootless unary runtime call.
/// RSP stays 16-byte aligned at the call site while RBP remains fixed.
fn emit_preserving_call(
  buffer : CodeBuffer,
  mask : UInt64,
  target : @native.ExternalSymbol,
  argument : @vcode.PhysicalReg,
) -> Int32 {
  let int_regs : Array[Int32] = []
  let mut int_bits = mask & 0xFFFFFFFFUL
  while int_bits != 0UL {
    let id = int_bits.ctz()
    int_regs.push(id)
    int_bits = int_bits & (int_bits - 1UL)
  }
  let fp_regs : Array[Int32] = []
  let mut fp_bits = mask >> 32
  while fp_bits != 0UL {
    let id = fp_bits.ctz()
    fp_regs.push(id)
    fp_bits = fp_bits & (fp_bits - 1UL)
  }
  for id in int_regs {
    buffer.encoder.x86_emit_push_r64(id)
  }
  let sub_bytes = (int_regs.length() & 1) * 8 + fp_regs.length() * 16
  if sub_bytes > 0 {
    buffer.encoder.x86_emit_sub_rsp_imm(sub_bytes)
  }
  for index, id in fp_regs {
    buffer.encoder.x86_emit_movdqu_m128_xmm(4, index * 16, id)
  }
  emit_move(buffer, Ptr64, int_physical(7), argument)
  let metadata_offset = buffer.position()
  buffer.emit_byte(0xE8)
  let displacement = buffer.position()
  emit_u32_le(buffer.encoder, 0)
  buffer.relocations.push(
    Relocation(displacement, X64PcRelative32, External(target)),
  )
  for index, id in fp_regs {
    buffer.encoder.x86_emit_movdqu_xmm_m128(id, 4, index * 16)
  }
  if sub_bytes > 0 {
    buffer.encoder.x86_emit_add_rsp_imm(sub_bytes)
  }
  for rev in 0..<int_regs.length() {
    buffer.encoder.x86_emit_pop_r64(int_regs[int_regs.length() - 1 - rev])
  }
  metadata_offset
}
