///|
/// Machine-code bytes for Wasm-ABI import trampolines that call the
/// `wasmoon_jit_hostcall` C bridge.
#derive(Debug, Eq)
pub suberror HostcallImportTrampolineError {
  UnsupportedHostcallImportTrampoline(message~ : String)
}

///|
pub impl Show for HostcallImportTrampolineError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn unsupported_hostcall_import(
  message : String,
) -> Unit raise HostcallImportTrampolineError {
  raise UnsupportedHostcallImportTrampoline(message~)
}

///|
fn align_to(value : Int32, align : Int32) -> Int32 {
  if value == 0 {
    0
  } else {
    (value + align - 1) / align * align
  }
}

///|
const A64_INDIRECT_RESULT_REG : Int32 = 8

///|
const A64_SAVED_VALUES_REG : Int32 = 19

///|
const A64_SAVED_CALLEE_REG : Int32 = 20

///|
const A64_SAVED_RESULT_AREA_REG : Int32 = 23

///|
fn a64_emit_adjust_imm(
  code : @aarch64_target.MachineCodeBuffer,
  rd : Int32,
  rn : Int32,
  imm : Int32,
  subtract~ : Bool = false,
) -> Unit raise HostcallImportTrampolineError {
  if imm < 0 {
    unsupported_hostcall_import(
      "hostcall import trampoline stack adjustment must be non-negative",
    )
  }
  let mut remaining = imm
  let mut source = rn
  while true {
    let chunk = if remaining > 4095 { 4095 } else { remaining }
    code.emit_word(
      @aarch64_target.encode_imm_binary(
        W64,
        if subtract {
          Sub
        } else {
          Add
        },
        chunk.to_uint64(),
        rd,
        source,
      ),
    )
    remaining = remaining - chunk
    source = rd
    if remaining == 0 {
      break
    }
  }
}

///|
fn a64_emit_load_imm64_fixed(
  code : @aarch64_target.MachineCodeBuffer,
  rd : Int32,
  value : Int64,
) -> Unit {
  for index in 0..<4 {
    let imm16 = ((value >> (16 * index)) & 0xffffL)
      .to_int()
      .reinterpret_as_uint()
    code.emit_word(
      @aarch64_target.encode_move_wide(
        W64,
        if index == 0 {
          Movz
        } else {
          Movk
        },
        rd,
        index,
        imm16,
      ),
    )
  }
}

///|
fn a64_emit_add_byte_offset(
  code : @aarch64_target.MachineCodeBuffer,
  rd : Int32,
  rn : Int32,
  offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  if offset < 0 {
    unsupported_hostcall_import(
      "hostcall import trampoline AArch64 memory offset must be non-negative",
    )
  }
  a64_emit_adjust_imm(code, rd, rn, offset)
}

///|
fn a64_scratch_gpr_for(rt : Int32) -> Int32 {
  if rt == @aarch64_target.IP0_REG {
    @aarch64_target.IP1_REG
  } else {
    @aarch64_target.IP0_REG
  }
}

///|
fn a64_emit_memory_slot(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  base : Int32,
  offset : Int32,
  load~ : Bool = false,
) -> Unit raise HostcallImportTrampolineError {
  if reg < 0 || reg > 31 || base < 0 || base > 31 {
    unsupported_hostcall_import(
      "hostcall import trampoline AArch64 register out of range",
    )
  }
  let (class_, scratch) : (@aarch64_target.UnsignedOffsetClass, Int32) = match
    ty {
    F32 => (Simd32, @aarch64_target.IP0_REG)
    F64 => (Simd64, @aarch64_target.IP0_REG)
    V128 => (Simd128, @aarch64_target.IP0_REG)
    _ => (Gpr64, a64_scratch_gpr_for(reg))
  }
  match
    @aarch64_target.encode_unsigned_offset_mem(class_, reg, base, offset, load~) {
    Some(word) => code.emit_word(word)
    None => {
      a64_emit_add_byte_offset(code, scratch, base, offset)
      code.emit_word(
        @aarch64_target.encode_unsigned_offset_mem(
          class_,
          reg,
          scratch,
          0,
          load~,
        ).unwrap(),
      )
    }
  }
}

///|
fn a64_emit_blr(code : @aarch64_target.MachineCodeBuffer, rn : Int32) -> Unit {
  code.emit_word(@aarch64_target.encode_register_branch(rn, link=true))
}

///|
fn a64_emit_ret(code : @aarch64_target.MachineCodeBuffer) -> Unit {
  code.emit_word(@aarch64_target.AARCH64_RET)
}

///|
fn a64_emit_store_slot(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  a64_emit_memory_slot(code, ty, reg, @aarch64_target.SP_ZR_REG, offset)
}

///|
fn a64_emit_load_slot(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  a64_emit_memory_slot(
    code,
    ty,
    reg,
    @aarch64_target.SP_ZR_REG,
    offset,
    load=true,
  )
}

///|
fn a64_emit_store_arg_to_values_vec(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallArgumentLocation,
  values_offset : Int32,
  caller_stack_base_offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  match location {
    CallRegister(preg) => a64_emit_store_slot(code, ty, preg.id, values_offset)
    CallStack(offset) => {
      let scratch = @aarch64_target.IP0_REG
      a64_emit_load_slot(code, ty, scratch, caller_stack_base_offset + offset)
      a64_emit_store_slot(code, ty, scratch, values_offset)
    }
  }
}

///|
fn a64_emit_load_result_from_values_vec(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallResultLocation,
  values_offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  match location {
    CallResultRegister(preg) =>
      a64_emit_load_slot(code, ty, preg.id, values_offset)
    CallResultArea(offset, _) => {
      let scratch = @aarch64_target.IP0_REG
      a64_emit_load_slot(code, ty, scratch, values_offset)
      a64_emit_memory_slot(code, ty, scratch, A64_SAVED_RESULT_AREA_REG, offset)
    }
  }
}

///|
fn a64_emit_store_result_to_values_vec(
  code : @aarch64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallResultLocation,
  values_offset : Int32,
) -> Unit raise HostcallImportTrampolineError {
  match location {
    CallResultRegister(preg) =>
      a64_emit_memory_slot(
        code,
        ty,
        preg.id,
        A64_SAVED_VALUES_REG,
        values_offset,
      )
    CallResultArea(offset, _) => {
      let scratch = @aarch64_target.IP0_REG
      a64_emit_load_slot(code, ty, scratch, offset)
      a64_emit_memory_slot(
        code,
        ty,
        scratch,
        A64_SAVED_VALUES_REG,
        values_offset,
      )
    }
  }
}

///|
fn build_aarch64_hostcall_import_trampoline(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  host_func_addr : Int32,
) -> Array[Byte] raise HostcallImportTrampolineError {
  let code = @aarch64_target.MachineCodeBuffer::new()
  let plan = wasm_internal_bridge_plan(param_types, result_types, AArch64)
  let param_locations = plan.arguments[1:]
  let result_locations = plan.results
  let layout = plan_hostcall_import_trampoline_layout(param_types, result_types)
  // Preserve x23 while using it to keep the incoming x8 result-area pointer
  // alive across the platform C call. LR occupies the final eight bytes.
  let frame_size = align_to(layout.values_vec_bytes + 16, 16)
  if frame_size > 0 {
    a64_emit_adjust_imm(
      code,
      @aarch64_target.SP_ZR_REG,
      @aarch64_target.SP_ZR_REG,
      frame_size,
      subtract=true,
    )
    a64_emit_store_slot(code, I64, A64_SAVED_RESULT_AREA_REG, frame_size - 16)
    a64_emit_store_slot(code, I64, @aarch64_target.LR_REG, frame_size - 8)
  }
  a64_emit_adjust_imm(
    code,
    A64_SAVED_RESULT_AREA_REG,
    A64_INDIRECT_RESULT_REG,
    0,
  )
  let mut offset = 0
  for i, ty in param_types {
    a64_emit_store_arg_to_values_vec(
      code,
      ty,
      param_locations[i],
      offset,
      frame_size,
    )
    offset = offset + hostcall_value_byte_count(ty)
  }
  a64_emit_load_imm64_fixed(code, 1, host_func_addr.to_int64())
  a64_emit_adjust_imm(code, 2, @aarch64_target.SP_ZR_REG, 0)
  a64_emit_load_imm64_fixed(code, 3, layout.arg_slots.to_int64())
  a64_emit_load_imm64_fixed(code, 4, layout.result_slots.to_int64())
  a64_emit_load_imm64_fixed(
    code,
    @aarch64_target.IP0_REG,
    c_jit_get_hostcall_ptr(),
  )
  a64_emit_blr(code, @aarch64_target.IP0_REG)
  let mut result_offset = offset
  for i, ty in result_types {
    a64_emit_load_result_from_values_vec(
      code,
      ty,
      result_locations[i],
      result_offset,
    )
    result_offset = result_offset + hostcall_value_byte_count(ty)
  }
  if frame_size > 0 {
    a64_emit_load_slot(code, I64, A64_SAVED_RESULT_AREA_REG, frame_size - 16)
    a64_emit_load_slot(code, I64, @aarch64_target.LR_REG, frame_size - 8)
    a64_emit_adjust_imm(
      code,
      @aarch64_target.SP_ZR_REG,
      @aarch64_target.SP_ZR_REG,
      frame_size + plan.stack_size,
    )
  }
  a64_emit_ret(code)
  code.code()
}

///|
fn x64_emit_store_slot(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  offset : Int32,
) -> Unit {
  x64_emit_store_slot_base(code, ty, reg, 4, offset)
}

///|
fn x64_emit_store_slot_base(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  base : Int32,
  offset : Int32,
) -> Unit {
  match ty {
    V128 => code.x86_emit_movdqu_m128_xmm(base, offset, reg)
    F32 | F64 => code.x86_emit_movsd_m64_xmm(base, offset, reg)
    _ => code.x86_emit_mov_m64_r64(base, offset, reg)
  }
}

///|
fn x64_emit_load_slot(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  offset : Int32,
) -> Unit {
  x64_emit_load_slot_base(code, ty, reg, 4, offset)
}

///|
fn x64_emit_load_slot_base(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  reg : Int32,
  base : Int32,
  offset : Int32,
) -> Unit {
  match ty {
    V128 => code.x86_emit_movdqu_xmm_m128(reg, base, offset)
    F32 | F64 => code.x86_emit_movsd_xmm_m64(reg, base, offset)
    _ => code.x86_emit_mov_r64_m64(reg, base, offset)
  }
}

///|
fn x64_emit_store_arg_to_values_vec(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallArgumentLocation,
  values_offset : Int32,
  caller_stack_base_offset : Int32,
) -> Unit {
  match location {
    CallRegister(preg) => x64_emit_store_slot(code, ty, preg.id, values_offset)
    CallStack(offset) => {
      let scratch = if is_hostcall_int_class(ty) { 10 } else { 15 }
      x64_emit_load_slot(code, ty, scratch, caller_stack_base_offset + offset)
      x64_emit_store_slot(code, ty, scratch, values_offset)
    }
  }
}

///|
fn x64_emit_load_result_from_values_vec(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallResultLocation,
  values_offset : Int32,
) -> Unit {
  match location {
    CallResultRegister(preg) =>
      x64_emit_load_slot(code, ty, preg.id, values_offset)
    CallResultArea(offset, _) => {
      // r10 already holds the eighth integer result. r11 is call scratch.
      let scratch = if is_hostcall_int_class(ty) { 11 } else { 15 }
      x64_emit_load_slot(code, ty, scratch, values_offset)
      x64_emit_store_slot_base(code, ty, scratch, 12, offset)
    }
  }
}

///|
fn x64_emit_store_result_to_values_vec(
  code : @x64_target.MachineCodeBuffer,
  ty : @types.ValueType,
  location : @vcode.CallResultLocation,
  values_offset : Int32,
) -> Unit {
  match location {
    CallResultRegister(preg) =>
      x64_emit_store_slot_base(code, ty, preg.id, 14, values_offset)
    CallResultArea(offset, _) => {
      let scratch = if is_hostcall_int_class(ty) { 10 } else { 15 }
      x64_emit_load_slot(code, ty, scratch, offset)
      x64_emit_store_slot_base(code, ty, scratch, 14, values_offset)
    }
  }
}

///|
fn x64_hostcall_stack_adjust(values_vec_bytes : Int32) -> Int32 {
  // SysV x64 enters a function with rsp % 16 == 8. Keep the adjustment at
  // 8 modulo 16 so rsp is 16-byte aligned before calling the C bridge.
  align_to(values_vec_bytes, 16) + 8
}

///|
fn build_x64_hostcall_import_trampoline(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  host_func_addr : Int32,
) -> Array[Byte] raise HostcallImportTrampolineError {
  let code = @x64_target.MachineCodeBuffer::new()
  let plan = wasm_internal_bridge_plan(param_types, result_types, X64)
  let param_locations = plan.arguments[1:]
  let result_locations = plan.results
  let layout = plan_hostcall_import_trampoline_layout(param_types, result_types)
  let frame_size = x64_hostcall_stack_adjust(layout.values_vec_bytes)
  code.x86_emit_sub_rsp_imm32(frame_size)
  let mut offset = 0
  for i, ty in param_types {
    x64_emit_store_arg_to_values_vec(
      code,
      ty,
      param_locations[i],
      offset,
      frame_size + 8,
    )
    offset = offset + hostcall_value_byte_count(ty)
  }
  code.x86_emit_mov_imm64(6, host_func_addr.to_int64())
  code.x86_emit_gpr(Mov, R64, 2, 4)
  code.x86_emit_mov_imm64(1, layout.arg_slots.to_int64())
  code.x86_emit_mov_imm64(8, layout.result_slots.to_int64())
  code.x86_emit_mov_imm64(11, c_jit_get_hostcall_ptr())
  code.x86_emit_call_r64(11)
  let mut result_offset = offset
  for i, ty in result_types {
    x64_emit_load_result_from_values_vec(
      code,
      ty,
      result_locations[i],
      result_offset,
    )
    result_offset = result_offset + hostcall_value_byte_count(ty)
  }
  code.x86_emit_add_rsp_imm32(frame_size)
  code.x86_emit_ret_pop(plan.stack_size)
  code.code()
}

///|
pub fn build_hostcall_import_bytes(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  host_func_addr : Int32,
  target : NativeTarget,
) -> Array[Byte] raise HostcallImportTrampolineError {
  match target {
    AArch64 =>
      build_aarch64_hostcall_import_trampoline(
        param_types, result_types, host_func_addr,
      )
    X64 =>
      build_x64_hostcall_import_trampoline(
        param_types, result_types, host_func_addr,
      )
  }
}

///|
fn build_aarch64_entry_trampoline(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
) -> Array[Byte] raise HostcallImportTrampolineError {
  let code = @aarch64_target.MachineCodeBuffer::new()
  let plan = wasm_internal_bridge_plan(param_types, result_types, AArch64)
  let param_locations = plan.arguments[1:]
  let result_locations = plan.results
  let outgoing_stack_size = plan.stack_size
  let return_area_size = plan.result_area_size
  let return_area_offset = outgoing_stack_size
  let save_area_offset = return_area_offset + return_area_size
  let frame_size = align_to(save_area_offset + 32, 16)
  a64_emit_adjust_imm(
    code,
    @aarch64_target.SP_ZR_REG,
    @aarch64_target.SP_ZR_REG,
    frame_size,
    subtract=true,
  )
  a64_emit_store_slot(code, I64, A64_SAVED_VALUES_REG, save_area_offset)
  a64_emit_store_slot(code, I64, A64_SAVED_CALLEE_REG, save_area_offset + 8)
  a64_emit_store_slot(
    code,
    I64,
    A64_SAVED_RESULT_AREA_REG,
    save_area_offset + 16,
  )
  a64_emit_store_slot(code, I64, @aarch64_target.LR_REG, save_area_offset + 24)
  a64_emit_adjust_imm(code, A64_SAVED_VALUES_REG, 1, 0)
  a64_emit_adjust_imm(code, A64_SAVED_CALLEE_REG, 2, 0)
  if return_area_size > 0 {
    a64_emit_adjust_imm(
      code,
      A64_SAVED_RESULT_AREA_REG,
      @aarch64_target.SP_ZR_REG,
      return_area_offset,
    )
    a64_emit_adjust_imm(
      code,
      A64_INDIRECT_RESULT_REG,
      A64_SAVED_RESULT_AREA_REG,
      0,
    )
  }
  let mut value_offset = 0
  for i, ty in param_types {
    match param_locations[i] {
      CallRegister(preg) =>
        a64_emit_memory_slot(
          code,
          ty,
          preg.id,
          A64_SAVED_VALUES_REG,
          value_offset,
          load=true,
        )
      CallStack(offset) => {
        let scratch = @aarch64_target.IP0_REG
        a64_emit_memory_slot(
          code,
          ty,
          scratch,
          A64_SAVED_VALUES_REG,
          value_offset,
          load=true,
        )
        a64_emit_store_slot(code, ty, scratch, offset)
      }
    }
    value_offset = value_offset + hostcall_value_byte_count(ty)
  }
  a64_emit_blr(code, A64_SAVED_CALLEE_REG)
  // The callee popped the arguments, leaving SP at the result area.
  let mut result_offset = value_offset
  for i, ty in result_types {
    a64_emit_store_result_to_values_vec(
      code,
      ty,
      result_locations[i],
      result_offset,
    )
    result_offset = result_offset + hostcall_value_byte_count(ty)
  }
  a64_emit_load_imm64_fixed(code, 0, 0L)
  a64_emit_load_slot(code, I64, A64_SAVED_VALUES_REG, return_area_size)
  a64_emit_load_slot(code, I64, A64_SAVED_CALLEE_REG, return_area_size + 8)
  a64_emit_load_slot(
    code,
    I64,
    A64_SAVED_RESULT_AREA_REG,
    return_area_size + 16,
  )
  a64_emit_load_slot(code, I64, @aarch64_target.LR_REG, return_area_size + 24)
  a64_emit_adjust_imm(
    code,
    @aarch64_target.SP_ZR_REG,
    @aarch64_target.SP_ZR_REG,
    frame_size - outgoing_stack_size,
  )
  a64_emit_ret(code)
  code.code()
}

///|
fn build_x64_entry_trampoline(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
) -> Array[Byte] raise HostcallImportTrampolineError {
  let code = @x64_target.MachineCodeBuffer::new()
  let plan = wasm_internal_bridge_plan(param_types, result_types, X64)
  let param_locations = plan.arguments[1:]
  let result_locations = plan.results
  let outgoing_stack_size = plan.stack_size
  let return_area_size = plan.result_area_size
  let return_area_offset = outgoing_stack_size
  let stack_adjust = outgoing_stack_size + return_area_size
  code.x86_emit_push_r64(12)
  code.x86_emit_push_r64(13)
  code.x86_emit_push_r64(14)
  code.x86_emit_sub_rsp_imm32(stack_adjust)
  code.x86_emit_gpr(Mov, R64, 14, 6)
  code.x86_emit_gpr(Mov, R64, 13, 2)
  if return_area_size > 0 {
    code.x86_emit_lea_disp(R64, 12, 4, return_area_offset)
  }
  let mut value_offset = 0
  for i, ty in param_types {
    match param_locations[i] {
      CallRegister(preg) =>
        match ty {
          V128 => code.x86_emit_movdqu_xmm_m128(preg.id, 14, value_offset)
          F32 | F64 => code.x86_emit_movsd_xmm_m64(preg.id, 14, value_offset)
          _ => code.x86_emit_mov_r64_m64(preg.id, 14, value_offset)
        }
      CallStack(offset) => {
        let scratch = if is_hostcall_int_class(ty) { 10 } else { 15 }
        match ty {
          V128 => {
            code.x86_emit_movdqu_xmm_m128(scratch, 14, value_offset)
            x64_emit_store_slot_base(code, ty, scratch, 4, offset)
          }
          F32 | F64 => {
            code.x86_emit_movsd_xmm_m64(scratch, 14, value_offset)
            x64_emit_store_slot_base(code, ty, scratch, 4, offset)
          }
          _ => {
            code.x86_emit_mov_r64_m64(scratch, 14, value_offset)
            x64_emit_store_slot_base(code, ty, scratch, 4, offset)
          }
        }
      }
    }
    value_offset = value_offset + hostcall_value_byte_count(ty)
  }
  code.x86_emit_call_r64(13)
  // The callee popped the arguments, leaving RSP at the result area.
  let mut result_offset = value_offset
  for i, ty in result_types {
    x64_emit_store_result_to_values_vec(
      code,
      ty,
      result_locations[i],
      result_offset,
    )
    result_offset = result_offset + hostcall_value_byte_count(ty)
  }
  code.x86_emit_mov_imm64(0, 0L)
  code.x86_emit_add_rsp_imm32(return_area_size)
  code.x86_emit_pop_r64(14)
  code.x86_emit_pop_r64(13)
  code.x86_emit_pop_r64(12)
  code.x86_emit_ret()
  code.code()
}

///|
pub fn build_entry_trampoline_bytes(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  target : NativeTarget,
) -> Array[Byte] raise HostcallImportTrampolineError {
  match target {
    AArch64 => build_aarch64_entry_trampoline(param_types, result_types)
    X64 => build_x64_entry_trampoline(param_types, result_types)
  }
}

///|
fn import_dispatch_code(
  arch : @code_object.Architecture,
  table : Int32,
  function : Int32,
) -> Array[Byte] raise JitInstallError {
  guard function >= 0 && function <= 0x7fff_ffff / 8 && table >= 0 else {
    raise RelocationFailed(
      function_index=function,
      message="invalid import slot",
    )
  }
  match arch {
    X64 => {
      let code = @x64_target.MachineCodeBuffer::new()
      code.x86_emit_mov_r64_m64(11, 7, table)
      code.x86_emit_mov_r64_m64(11, 11, function * 8)
      code.x86_emit_jmp_r64(11)
      code.code()
    }
    AArch64 => {
      let code = @aarch64_target.MachineCodeBuffer::new()
      let ip0 = @aarch64_target.IP0_REG
      let ip1 = @aarch64_target.IP1_REG
      try {
        a64_emit_memory_slot(code, I64, ip0, 0, table, load=true)
        if function <= 4095 {
          a64_emit_memory_slot(code, I64, ip0, ip0, function * 8, load=true)
        } else {
          a64_emit_load_imm64_fixed(code, ip1, function.to_int64())
          code.emit_word(@aarch64_target.encode_load_scaled_x(ip0, ip0, ip1))
        }
      } catch {
        error =>
          raise RelocationFailed(
            function_index=function,
            message=error.to_string(),
          )
      }
      code.emit_word(@aarch64_target.encode_register_branch(ip0))
      code.code()
    }
  }
}
