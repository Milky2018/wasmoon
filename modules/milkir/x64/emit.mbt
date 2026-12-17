///|
const X64_DIVISION_BY_ZERO_BRK : UInt32 = @encoding.X64_DIVISION_BY_ZERO_BRK

///|
const X64_INTEGER_OVERFLOW_BRK : UInt32 = @encoding.X64_INTEGER_OVERFLOW_BRK

///|
const X64_INVALID_CONVERSION_BRK : UInt32 = @encoding.X64_INVALID_CONVERSION_BRK

///|
priv struct X64RelativeFixup {
  displacement_offset : Int32
  next_instruction_offset : Int32
  target_block : Int32
  bits : Int32
}

///|
priv struct ConstPoolFixup {
  disp_offset : Int32
  index : Int32
}

///|
priv struct CodeBuffer {
  encoder : @encoding.CodeBuffer
  code : Array[Byte]
  inline_data : Array[@code_object.InlineData]
  x64_fixups : Array[X64RelativeFixup]
  relocations : Array[@code_object.Relocation]
  features : X64Features
  mut emitted_features : X64Features
  use_constant_pool : Bool
  pool_128 : Array[(UInt64, UInt64)]
  pool_128_index : Map[(UInt64, UInt64), Int32]
  pool_fixups : Array[ConstPoolFixup]
  block_offsets : Array[Int32]
  block_layout_index : Array[Int32]
  layout_max_prefix : Array[Int64]
  mut current_layout_index : Int32
  mut current_after_terminator_max : Int32
  mut call_saves : Map[Int32, UInt64]?
  mut transient_call_size : Int32
}

///|
#derive(Debug)
pub suberror X64EmitError {
  InvalidFrame(cause~ : X64FrameError)
  InvalidCodeObject(cause~ : @code_object.CodeObjectVerifyError)
  InvalidParallelMove(cause~ : @vcode.MoveResolveError)
  InvalidCallTransfer(cause~ : @vcode.CallTransferError)
  UnresolvedStackMove
  MissingStackObjectArea
  MissingResultArea
  MissingEmergencyMoveArea
  UnexpectedStackOperand(instruction~ : @vcode.Instruction, operand~ : Int32)
  FrameOffsetOutOfRange(offset~ : Int32)
  InvalidScalarMemoryAccess
  InvalidFloatInstruction
  InvalidVectorInstruction
  ScratchRegisterUnavailable
  InvalidConversionInstruction
  BranchTargetMissing(block~ : @vcode.Block)
  BranchOutOfRange(offset~ : Int32, bits~ : Int32)
  UnsupportedCpuFeature(feature~ : String)
}

///|
pub impl Show for X64EmitError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn CodeBuffer::CodeBuffer(
  features~ : X64Features = X64Features::baseline(),
  use_constant_pool~ : Bool = false,
  block_offsets~ : Array[Int32] = [],
  block_layout_index~ : Array[Int32] = [],
  layout_max_prefix~ : Array[Int64] = [],
) -> CodeBuffer {
  let code : Array[Byte] = []
  {
    code,
    encoder: CodeBuffer(code),
    inline_data: [],
    x64_fixups: [],
    relocations: [],
    features,
    emitted_features: X64Features::baseline(),
    use_constant_pool,
    pool_128: [],
    pool_128_index: Map([]),
    pool_fixups: [],
    block_offsets,
    block_layout_index,
    layout_max_prefix,
    current_layout_index: -1,
    current_after_terminator_max: 0,
    call_saves: None,
    transient_call_size: 0,
  }
}

///|
fn CodeBuffer::intern_pool_128(
  self : CodeBuffer,
  low : UInt64,
  high : UInt64,
) -> Int32 {
  let key = (low, high)
  match self.pool_128_index.get(key) {
    Some(index) => index
    None => {
      let index = self.pool_128.length()
      self.pool_128.push(key)
      self.pool_128_index[key] = index
      index
    }
  }
}

///|
fn CodeBuffer::emit_trap(self : CodeBuffer, payload : Int32) -> Unit {
  self.inline_data.push({ offset: self.position() + 1, length: 2, width: 2, })
  self.encoder.x86_emit_trap_imm16(payload)
}

///|
fn CodeBuffer::emit_u64_le_data(self : CodeBuffer, value : UInt64) -> Unit {
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    self.code.push(((value >> shift) & 0xFFUL).to_byte())
  }
}

///|
fn CodeBuffer::flush_constant_pool(
  self : CodeBuffer,
) -> Unit raise X64EmitError {
  if self.pool_fixups.is_empty() {
    return
  }
  while (self.position() & 7) != 0 {
    self.emit_byte(0xCC)
  }
  self.inline_data.push({
    offset: self.position(),
    length: self.pool_128.length() * 16,
    width: 8,
  })
  let offsets_128 : Array[Int32] = Array::make(self.pool_128.length(), 0)
  for index, entry in self.pool_128 {
    offsets_128[index] = self.position()
    self.emit_u64_le_data(entry.0)
    self.emit_u64_le_data(entry.1)
  }
  for fixup in self.pool_fixups {
    let target = offsets_128[fixup.index]
    patch_relative_branch(
      self,
      fixup.disp_offset,
      target,
      32,
      next_instruction_offset=fixup.disp_offset + 4,
    )
  }
}

///|
fn emit_pool_v128_load(
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  low : UInt64,
  high : UInt64,
  allow_vex~ : Bool = true,
) -> Unit {
  let index = buffer.intern_pool_128(low, high)
  let disp_offset = if allow_vex && buffer.features.avx {
    buffer.record_avx()
    buffer.encoder.x86_emit_vmovdqu_xmm_rip(destination.id)
  } else {
    buffer.encoder.x86_emit_movdqu_xmm_rip(destination.id)
  }
  buffer.pool_fixups.push({ disp_offset, index, })
}

///|
fn CodeBuffer::record_popcnt(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, popcnt: true, }
}

///|
fn CodeBuffer::record_lzcnt(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, lzcnt: true, }
}

///|
fn CodeBuffer::record_bmi1(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, bmi1: true, }
}

///|
fn CodeBuffer::record_bmi2(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, bmi2: true, }
}

///|
fn CodeBuffer::record_avx(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, avx: true, }
}

///|
fn CodeBuffer::record_fma(self : CodeBuffer) -> Unit {
  self.emitted_features = { ..self.emitted_features, avx: true, fma: true, }
}

///|
fn CodeBuffer::emit_byte(self : CodeBuffer, byte : Int32) -> Unit {
  self.code.push((byte & 0xFF).to_byte())
}

///|
fn CodeBuffer::current_pos(self : CodeBuffer) -> Int32 {
  self.position()
}

///|
fn CodeBuffer::add_x86_fixup(
  self : CodeBuffer,
  target_block : Int32,
  displacement_offset : Int32,
  next_instruction_offset : Int32,
  bits : Int32,
) -> Unit {
  self.x64_fixups.push({
    displacement_offset,
    next_instruction_offset,
    target_block,
    bits,
  })
}

///|
fn CodeBuffer::add_x86_rel32_fixup(
  self : CodeBuffer,
  target_block : Int32,
  displacement_offset : Int32,
  next_instruction_offset : Int32,
) -> Unit {
  self.add_x86_fixup(
    target_block, displacement_offset, next_instruction_offset, 32,
  )
}

///|
fn CodeBuffer::position(self : CodeBuffer) -> Int32 {
  self.code.length()
}

///|
fn CodeBuffer::patch_word(
  self : CodeBuffer,
  offset : Int32,
  word : UInt32,
) -> Unit {
  self.code[offset] = (word & 0xFFU).to_byte()
  self.code[offset + 1] = ((word >> 8) & 0xFFU).to_byte()
  self.code[offset + 2] = ((word >> 16) & 0xFFU).to_byte()
  self.code[offset + 3] = ((word >> 24) & 0xFFU).to_byte()
}

///|
fn emit_move(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  to : @vcode.PhysicalReg,
  from : @vcode.PhysicalReg,
) -> Unit {
  if to == from {
    return
  }
  match ty {
    I32 => buffer.encoder.x86_emit_gpr(Mov, R32, to.id, from.id)
    I64 | Ptr64 | GcRef64 =>
      buffer.encoder.x86_emit_gpr(Mov, R64, to.id, from.id)
    F32 | F64 | V128 => buffer.encoder.x86_emit_xmm(Movaps, to.id, from.id)
  }
}

///|
fn emit_constant(
  buffer : CodeBuffer,
  width : GprWidth,
  destination : @vcode.PhysicalReg,
  bits : UInt64,
) -> Unit {
  let value = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
  if value == 0UL {
    buffer.encoder.x86_emit_gpr(Xor, R32, destination.id, destination.id)
  } else if value <= 0xFFFFFFFFUL {
    buffer.encoder.x86_emit_mov_r32_imm32(destination.id, value.to_int())
  } else {
    let signed = value.reinterpret_as_int64()
    if signed >= -0x80000000L && signed <= 0x7FFFFFFFL {
      buffer.encoder.x86_emit_mov_r64_imm32_sext(
        destination.id,
        signed.to_int(),
      )
    } else {
      buffer.encoder.x86_emit_mov_imm64(destination.id, signed)
    }
  }
}

///|
fn emit_stack_access(
  buffer : CodeBuffer,
  load : Bool,
  ty : @native.ValueType,
  reg : @vcode.PhysicalReg,
  offset : Int32,
) -> Unit raise X64EmitError {
  if offset < 0 || offset > 0x7FFFFFFF {
    raise FrameOffsetOutOfRange(offset~)
  }
  match (load, ty) {
    (true, I32) => buffer.encoder.x86_emit_mov_r32_m32(reg.id, 4, offset)
    (false, I32) => buffer.encoder.x86_emit_mov_m32_r32(4, offset, reg.id)
    (true, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_r64_m64(reg.id, 4, offset)
    (false, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_m64_r64(4, offset, reg.id)
    (true, F32) => buffer.encoder.x86_emit_movss_xmm_m32(reg.id, 4, offset)
    (false, F32) => buffer.encoder.x86_emit_movss_m32_xmm(4, offset, reg.id)
    (true, F64) => buffer.encoder.x86_emit_movsd_xmm_m64(reg.id, 4, offset)
    (false, F64) => buffer.encoder.x86_emit_movsd_m64_xmm(4, offset, reg.id)
    (true, V128) => buffer.encoder.x86_emit_movdqu_xmm_m128(reg.id, 4, offset)
    (false, V128) => buffer.encoder.x86_emit_movdqu_m128_xmm(4, offset, reg.id)
  }
}

///|
fn emit_result_area_access(
  buffer : CodeBuffer,
  load : Bool,
  ty : @native.ValueType,
  address~ : @vcode.PhysicalReg,
  value~ : @vcode.PhysicalReg,
  offset : Int32,
) -> Unit raise X64EmitError {
  if offset < 0 || offset > 0x7FFFFFFF {
    raise FrameOffsetOutOfRange(offset~)
  }
  match (load, ty) {
    (true, I32) =>
      buffer.encoder.x86_emit_mov_r32_m32(value.id, address.id, offset)
    (false, I32) =>
      buffer.encoder.x86_emit_mov_m32_r32(address.id, offset, value.id)
    (true, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_r64_m64(value.id, address.id, offset)
    (false, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_m64_r64(address.id, offset, value.id)
    (true, F32) =>
      buffer.encoder.x86_emit_movss_xmm_m32(value.id, address.id, offset)
    (false, F32) =>
      buffer.encoder.x86_emit_movss_m32_xmm(address.id, offset, value.id)
    (true, F64) =>
      buffer.encoder.x86_emit_movsd_xmm_m64(value.id, address.id, offset)
    (false, F64) =>
      buffer.encoder.x86_emit_movsd_m64_xmm(address.id, offset, value.id)
    (true, V128) =>
      buffer.encoder.x86_emit_movdqu_xmm_m128(value.id, address.id, offset)
    (false, V128) =>
      buffer.encoder.x86_emit_movdqu_m128_xmm(address.id, offset, value.id)
  }
}

///|
fn scalar_memory_address(
  buffer : CodeBuffer,
  address : @vcode.PhysicalReg,
  width : @native.AccessWidth,
  offset : UInt64,
) -> (@vcode.PhysicalReg, Int32) {
  ignore(width)
  let displacement = offset.reinterpret_as_int64()
  if displacement >= -0x80000000L && displacement <= 0x7FFFFFFFL {
    return (address, displacement.to_int())
  }
  let immediate = @vcode.PhysicalReg(10, Int)
  let scratch = @vcode.PhysicalReg(11, Int)
  emit_constant(buffer, W64, immediate, offset)
  buffer.encoder.x86_emit_gpr(Mov, R64, scratch.id, address.id)
  buffer.encoder.x86_emit_gpr(Add, R64, scratch.id, immediate.id)
  (scratch, 0)
}

///|
fn emit_scalar_load(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  extension : @native.LoadExtension,
  result_type : @native.ValueType,
  address : @vcode.PhysicalReg,
  offset : Int32,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match (width, extension, result_type) {
    (W8, Signed, I32 | I64) =>
      buffer.encoder.x86_emit_movsx_r64_m8(destination.id, address.id, offset)
    (W8, Unsigned, I32 | I64) =>
      buffer.encoder.x86_emit_movzx_r32_m8(destination.id, address.id, offset)
    (W16, Signed, I32 | I64) =>
      buffer.encoder.x86_emit_movsx_r64_m16(destination.id, address.id, offset)
    (W16, Unsigned, I32 | I64) =>
      buffer.encoder.x86_emit_movzx_r32_m16(destination.id, address.id, offset)
    (W32, None, I32) | (W32, Unsigned, I64) =>
      buffer.encoder.x86_emit_mov_r32_m32(destination.id, address.id, offset)
    (W32, Signed, I64) =>
      buffer.encoder.x86_emit_movsxd_r64_m32(destination.id, address.id, offset)
    (W64, None, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_r64_m64(destination.id, address.id, offset)
    (W32, None, F32) =>
      buffer.encoder.x86_emit_movss_xmm_m32(destination.id, address.id, offset)
    (W64, None, F64) =>
      buffer.encoder.x86_emit_movsd_xmm_m64(destination.id, address.id, offset)
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn emit_scalar_store(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  value_type : @native.ValueType,
  address : @vcode.PhysicalReg,
  offset : Int32,
  source : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match (width, value_type) {
    (W8, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m8_r8(address.id, offset, source.id)
    (W16, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m16_r16(address.id, offset, source.id)
    (W32, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m32_r32(address.id, offset, source.id)
    (W64, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_m64_r64(address.id, offset, source.id)
    (W32, F32) =>
      buffer.encoder.x86_emit_movss_m32_xmm(address.id, offset, source.id)
    (W64, F64) =>
      buffer.encoder.x86_emit_movsd_m64_xmm(address.id, offset, source.id)
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn emit_scalar_load_indexed(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  extension : @native.LoadExtension,
  result_type : @native.ValueType,
  base : @vcode.PhysicalReg,
  index : @vcode.PhysicalReg,
  shift : Int32,
  offset : Int32,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match (width, extension, result_type) {
    (W8, Signed, I32 | I64) =>
      buffer.encoder.x86_emit_movsx_r64_m8_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W8, Unsigned, I32 | I64) =>
      buffer.encoder.x86_emit_movzx_r32_m8_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W16, Signed, I32 | I64) =>
      buffer.encoder.x86_emit_movsx_r64_m16_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W16, Unsigned, I32 | I64) =>
      buffer.encoder.x86_emit_movzx_r32_m16_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W32, None, I32) | (W32, Unsigned, I64) =>
      buffer.encoder.x86_emit_mov_r32_m32_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W32, Signed, I64) =>
      buffer.encoder.x86_emit_movsxd_r64_m32_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W64, None, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_r64_m64_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W32, None, F32) =>
      buffer.encoder.x86_emit_movss_xmm_m32_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    (W64, None, F64) =>
      buffer.encoder.x86_emit_movsd_xmm_m64_indexed(
        destination.id,
        base.id,
        index.id,
        shift,
        offset,
      )
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn emit_scalar_store_indexed(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  value_type : @native.ValueType,
  base : @vcode.PhysicalReg,
  index : @vcode.PhysicalReg,
  shift : Int32,
  offset : Int32,
  source : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match (width, value_type) {
    (W8, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m8_r8_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    (W16, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m16_r16_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    (W32, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m32_r32_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    (W64, I64 | Ptr64 | GcRef64) =>
      buffer.encoder.x86_emit_mov_m64_r64_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    (W32, F32) =>
      buffer.encoder.x86_emit_movss_m32_xmm_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    (W64, F64) =>
      buffer.encoder.x86_emit_movsd_m64_xmm_indexed(
        base.id,
        index.id,
        shift,
        offset,
        source.id,
      )
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn emit_scalar_store_immediate(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  value_type : @native.ValueType,
  address : @vcode.PhysicalReg,
  offset : Int32,
  bits : UInt64,
) -> Unit raise X64EmitError {
  match (width, value_type) {
    (W8, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m8_imm8(
        address.id,
        offset,
        (bits & 0xFFUL).to_int(),
      )
    (W16, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m16_imm16(
        address.id,
        offset,
        (bits & 0xFFFFUL).to_int(),
      )
    (W32, I32 | I64 | F32) =>
      buffer.encoder.x86_emit_mov_m32_imm32(
        address.id,
        offset,
        (bits & 0xFFFFFFFFUL).to_int(),
      )
    (W64, I64 | Ptr64 | GcRef64 | F64) if fits_signed_32(bits) =>
      buffer.encoder.x86_emit_mov_m64_imm32_sext(
        address.id,
        offset,
        bits.reinterpret_as_int64().to_int(),
      )
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn emit_scalar_store_indexed_immediate(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  value_type : @native.ValueType,
  base : @vcode.PhysicalReg,
  index : @vcode.PhysicalReg,
  shift : Int32,
  offset : Int32,
  bits : UInt64,
) -> Unit raise X64EmitError {
  match (width, value_type) {
    (W8, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m8_imm8_indexed(
        base.id,
        index.id,
        shift,
        offset,
        (bits & 0xFFUL).to_int(),
      )
    (W16, I32 | I64) =>
      buffer.encoder.x86_emit_mov_m16_imm16_indexed(
        base.id,
        index.id,
        shift,
        offset,
        (bits & 0xFFFFUL).to_int(),
      )
    (W32, I32 | I64 | F32) =>
      buffer.encoder.x86_emit_mov_m32_imm32_indexed(
        base.id,
        index.id,
        shift,
        offset,
        (bits & 0xFFFFFFFFUL).to_int(),
      )
    (W64, I64 | Ptr64 | GcRef64 | F64) if fits_signed_32(bits) =>
      buffer.encoder.x86_emit_mov_m64_imm32_sext_indexed(
        base.id,
        index.id,
        shift,
        offset,
        bits.reinterpret_as_int64().to_int(),
      )
    _ => raise InvalidScalarMemoryAccess
  }
}

///|
fn atomic_operation_width(width : @native.AccessWidth) -> GprWidth {
  if width == W64 {
    W64
  } else {
    W32
  }
}

///|
fn emit_atomic_rmw(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  operation : @lowering.AtomicRmwOp,
  address : @vcode.PhysicalReg,
  value : @vcode.PhysicalReg,
  result : @vcode.PhysicalReg,
) -> Int32 raise X64EmitError {
  if width == W128 {
    raise InvalidScalarMemoryAccess
  }
  let operation_width = atomic_operation_width(width)
  match operation {
    Add | Sub | Exchange => {
      let working = if result == value && (operation != Sub || value != address) {
        value
      } else {
        let scratch = @vcode.PhysicalReg(10, Int)
        emit_move(
          buffer,
          if operation_width == W64 {
            I64
          } else {
            I32
          },
          scratch,
          value,
        )
        scratch
      }
      if operation == Sub {
        if operation_width == W64 {
          buffer.encoder.x86_emit_gpr_unary(Neg, R64, working.id)
        } else {
          buffer.encoder.x86_emit_gpr_unary(Neg, R32, working.id)
        }
      }
      let offset = buffer.position()
      if operation == Exchange {
        buffer.encoder.x86_emit_xchg_memory(
          x64_access_width(width),
          address.id,
          working.id,
        )
      } else {
        buffer.encoder.x86_emit_lock_xadd(
          x64_access_width(width),
          address.id,
          working.id,
        )
      }
      emit_move(
        buffer,
        if operation_width == W64 {
          I64
        } else {
          I32
        },
        result,
        working,
      )
      offset
    }
    And | Or | Xor => {
      let desired = @vcode.PhysicalReg(2, Int)
      let offset = buffer.position()
      match width {
        W8 => buffer.encoder.x86_emit_movzx_r32_m8(result.id, address.id, 0)
        W16 => buffer.encoder.x86_emit_movzx_r32_m16(result.id, address.id, 0)
        W32 => buffer.encoder.x86_emit_mov_r32_m32(result.id, address.id, 0)
        W64 => buffer.encoder.x86_emit_mov_r64_m64(result.id, address.id, 0)
        W128 => raise InvalidScalarMemoryAccess
      }
      let loop_offset = buffer.position()
      emit_move(
        buffer,
        if operation_width == W64 {
          I64
        } else {
          I32
        },
        desired,
        result,
      )
      match (operation_width, operation) {
        (W32, And) =>
          buffer.encoder.x86_emit_gpr(And, R32, desired.id, value.id)
        (W64, And) =>
          buffer.encoder.x86_emit_gpr(And, R64, desired.id, value.id)
        (W32, Or) => buffer.encoder.x86_emit_gpr(Or, R32, desired.id, value.id)
        (W64, Or) => buffer.encoder.x86_emit_gpr(Or, R64, desired.id, value.id)
        (W32, Xor) =>
          buffer.encoder.x86_emit_gpr(Xor, R32, desired.id, value.id)
        (W64, Xor) =>
          buffer.encoder.x86_emit_gpr(Xor, R64, desired.id, value.id)
        _ => abort("matched atomic bitwise operation")
      }
      buffer.encoder.x86_emit_lock_cmpxchg(
        x64_access_width(width),
        address.id,
        desired.id,
      )
      let retry = buffer.emit_local_jcc_rel8(RawNe)
      buffer.patch_local_rel8(retry, loop_offset)
      offset
    }
  }
}

///|
fn emit_atomic_result(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  result : @vcode.PhysicalReg,
) -> Unit {
  match width {
    W8 => buffer.encoder.x86_emit_movzx_r32_r8(result.id, result.id)
    W16 => buffer.encoder.x86_emit_movzx_r32_r16(result.id, result.id)
    // A successful CMPXCHG does not necessarily write EAX. Emit the
    // zero-extension even when the input and output use the same register.
    W32 => buffer.encoder.x86_emit_gpr(Mov, R32, result.id, result.id)
    W64 | W128 => ()
  }
}

///|
fn emit_atomic_compare_exchange(
  buffer : CodeBuffer,
  width : @native.AccessWidth,
  address : @vcode.PhysicalReg,
  expected : @vcode.PhysicalReg,
  replacement : @vcode.PhysicalReg,
  result : @vcode.PhysicalReg,
) -> Int32 raise X64EmitError {
  if width == W128 {
    raise InvalidScalarMemoryAccess
  }
  ignore(expected)
  ignore(result)
  let offset = buffer.position()
  buffer.encoder.x86_emit_lock_cmpxchg(
    x64_access_width(width),
    address.id,
    replacement.id,
  )
  offset
}

///|
fn emit_sp_adjust(
  buffer : CodeBuffer,
  subtract : Bool,
  amount : Int32,
  unwind? : Array[@code_object.UnwindDirective],
) -> Unit raise X64EmitError {
  if amount == 0 {
    return
  }
  if amount < 0 {
    raise FrameOffsetOutOfRange(offset=amount)
  }
  if amount > 0x7FFFFFFF {
    raise FrameOffsetOutOfRange(offset=amount)
  }
  if subtract {
    let mut remaining = amount
    while remaining >= 4096 {
      buffer.encoder.x86_emit_sub_rsp_imm32(4096)
      if unwind is Some(directives) {
        directives.push(
          UnwindDirective(buffer.position(), StackAlloc(size=4096)),
        )
      }
      buffer.encoder.x86_emit_mov_r64_m64(10, 4, 0)
      remaining -= 4096
    }
    if remaining > 0 {
      buffer.encoder.x86_emit_sub_rsp_imm(remaining)
      if unwind is Some(directives) {
        directives.push(
          UnwindDirective(buffer.position(), StackAlloc(size=remaining)),
        )
      }
    }
  } else {
    buffer.encoder.x86_emit_add_rsp_imm(amount)
  }
}

///|
fn emit_stack_address(
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  offset : Int32,
) -> Unit {
  if offset == 0 {
    buffer.encoder.x86_emit_gpr(Mov, R64, destination.id, 4)
  } else {
    buffer.encoder.x86_emit_lea_disp(R64, destination.id, 4, offset)
  }
}

///|
fn raw_condition(condition : X64Condition) -> RawCondition {
  match condition {
    Eq => RawEq
    Ne => RawNe
    Hs => RawHs
    Lo => RawLo
    Hi => RawHi
    Ls => RawLs
    Ge => RawGe
    Lt => RawLt
    Gt => RawGt
    Le => RawLe
  }
}

///|
fn inverse_condition(condition : X64Condition) -> X64Condition {
  match condition {
    Eq => Ne
    Ne => Eq
    Hs => Lo
    Lo => Hs
    Hi => Ls
    Ls => Hi
    Ge => Lt
    Lt => Ge
    Gt => Le
    Le => Gt
  }
}

///|
fn CodeBuffer::emit_local_jcc(
  self : CodeBuffer,
  condition : RawCondition,
) -> Int32 {
  self.emit_byte(0x0F)
  self.emit_byte(x86_cond_to_jcc_opcode(condition))
  let displacement = self.position()
  emit_u32_le(self.encoder, 0)
  displacement
}

///|
fn CodeBuffer::patch_local_rel32(
  self : CodeBuffer,
  displacement_offset : Int32,
  target : Int32,
) -> Unit {
  let displacement = target - (displacement_offset + 4)
  let bits = displacement.reinterpret_as_uint()
  for byte in 0..<4 {
    self.code[displacement_offset + byte] = ((bits >> (byte * 8)) & 0xFFU).to_byte()
  }
}

///|
fn CodeBuffer::emit_local_jmp(self : CodeBuffer) -> Int32 {
  self.emit_byte(0xE9)
  let displacement = self.position()
  emit_u32_le(self.encoder, 0)
  displacement
}

///|
fn CodeBuffer::emit_local_jcc_rel8(
  self : CodeBuffer,
  condition : RawCondition,
) -> Int32 {
  self.emit_byte(x86_cond_to_jcc_opcode(condition) - 0x10)
  let displacement = self.position()
  self.emit_byte(0)
  displacement
}

///|
fn CodeBuffer::emit_local_jmp_rel8(self : CodeBuffer) -> Int32 {
  self.emit_byte(0xEB)
  let displacement = self.position()
  self.emit_byte(0)
  displacement
}

///|
fn CodeBuffer::patch_local_rel8(
  self : CodeBuffer,
  displacement_offset : Int32,
  target : Int32,
) -> Unit {
  let displacement = target - (displacement_offset + 1)
  if displacement < -128 || displacement > 127 {
    abort("intra-instruction local short branch exceeded rel8 range")
  }
  self.code[displacement_offset] = (displacement & 0xFF).to_byte()
}

///|
fn emit_reverse_bits(
  width : GprWidth,
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  let value = @vcode.PhysicalReg(10, Int)
  let temporary = @vcode.PhysicalReg(11, Int)
  emit_move(buffer, integer_type(width), value, source)
  let stages : Array[(Int32, UInt64)] = if width == W32 {
    [
      (1, 0x55555555UL),
      (2, 0x33333333UL),
      (4, 0x0F0F0F0FUL),
      (8, 0x00FF00FFUL),
      (16, 0x0000FFFFUL),
    ]
  } else {
    [
      (1, 0x5555555555555555UL),
      (2, 0x3333333333333333UL),
      (4, 0x0F0F0F0F0F0F0F0FUL),
      (8, 0x00FF00FF00FF00FFUL),
      (16, 0x0000FFFF0000FFFFUL),
      (32, 0x00000000FFFFFFFFUL),
    ]
  }
  for (shift, mask) in stages {
    emit_move(buffer, integer_type(width), temporary, value)
    if width == W32 {
      buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R32, temporary.id, shift)
      emit_constant(buffer, W32, destination, mask)
      buffer.encoder.x86_emit_gpr(And, R32, temporary.id, destination.id)
      buffer.encoder.x86_emit_gpr(And, R32, value.id, destination.id)
      buffer.encoder.x86_emit_gpr_shift_imm8(Shl, R32, value.id, shift)
      buffer.encoder.x86_emit_gpr(Or, R32, value.id, temporary.id)
    } else {
      buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, temporary.id, shift)
      emit_constant(buffer, W64, destination, mask)
      buffer.encoder.x86_emit_gpr(And, R64, temporary.id, destination.id)
      buffer.encoder.x86_emit_gpr(And, R64, value.id, destination.id)
      buffer.encoder.x86_emit_gpr_shift_imm8(Shl, R64, value.id, shift)
      buffer.encoder.x86_emit_gpr(Or, R64, value.id, temporary.id)
    }
  }
  emit_move(buffer, integer_type(width), destination, value)
}

///|
fn emit_population_count(
  buffer : CodeBuffer,
  width : GprWidth,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  if buffer.features.popcnt {
    buffer.record_popcnt()
    if width == W32 {
      buffer.encoder.x86_emit_popcnt_r32(destination.id, source.id)
    } else {
      buffer.encoder.x86_emit_popcnt_r64(destination.id, source.id)
    }
    return
  }
  let value = @vcode.PhysicalReg(10, Int)
  let temporary = @vcode.PhysicalReg(11, Int)
  emit_move(buffer, integer_type(width), value, source)
  emit_move(buffer, integer_type(width), temporary, value)
  if width == W32 {
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R32, temporary.id, 1)
    emit_constant(buffer, W32, destination, 0x55555555UL)
    buffer.encoder.x86_emit_gpr(And, R32, temporary.id, destination.id)
    buffer.encoder.x86_emit_gpr(Sub, R32, value.id, temporary.id)
    emit_move(buffer, I32, temporary, value)
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R32, temporary.id, 2)
    emit_constant(buffer, W32, destination, 0x33333333UL)
    buffer.encoder.x86_emit_gpr(And, R32, value.id, destination.id)
    buffer.encoder.x86_emit_gpr(And, R32, temporary.id, destination.id)
    buffer.encoder.x86_emit_gpr(Add, R32, value.id, temporary.id)
    emit_move(buffer, I32, temporary, value)
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R32, temporary.id, 4)
    buffer.encoder.x86_emit_gpr(Add, R32, value.id, temporary.id)
    emit_constant(buffer, W32, destination, 0x0F0F0F0FUL)
    buffer.encoder.x86_emit_gpr(And, R32, value.id, destination.id)
    for shift in [8, 16] {
      emit_move(buffer, I32, temporary, value)
      buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R32, temporary.id, shift)
      buffer.encoder.x86_emit_gpr(Add, R32, value.id, temporary.id)
    }
    emit_constant(buffer, W32, destination, 0x3FUL)
    buffer.encoder.x86_emit_gpr(And, R32, value.id, destination.id)
    buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, value.id)
  } else {
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, temporary.id, 1)
    emit_constant(buffer, W64, destination, 0x5555555555555555UL)
    buffer.encoder.x86_emit_gpr(And, R64, temporary.id, destination.id)
    buffer.encoder.x86_emit_gpr(Sub, R64, value.id, temporary.id)
    emit_move(buffer, I64, temporary, value)
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, temporary.id, 2)
    emit_constant(buffer, W64, destination, 0x3333333333333333UL)
    buffer.encoder.x86_emit_gpr(And, R64, value.id, destination.id)
    buffer.encoder.x86_emit_gpr(And, R64, temporary.id, destination.id)
    buffer.encoder.x86_emit_gpr(Add, R64, value.id, temporary.id)
    emit_move(buffer, I64, temporary, value)
    buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, temporary.id, 4)
    buffer.encoder.x86_emit_gpr(Add, R64, value.id, temporary.id)
    emit_constant(buffer, W64, destination, 0x0F0F0F0F0F0F0F0FUL)
    buffer.encoder.x86_emit_gpr(And, R64, value.id, destination.id)
    for shift in [8, 16, 32] {
      emit_move(buffer, I64, temporary, value)
      buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, temporary.id, shift)
      buffer.encoder.x86_emit_gpr(Add, R64, value.id, temporary.id)
    }
    emit_constant(buffer, W64, destination, 0x7FUL)
    buffer.encoder.x86_emit_gpr(And, R64, value.id, destination.id)
    buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, value.id)
  }
}

///|
fn emit_int_unary(
  width : GprWidth,
  buffer : CodeBuffer,
  operation : X64IntUnary,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  match operation {
    Mvn => {
      emit_move(buffer, integer_type(width), destination, source)
      if width == W32 {
        buffer.encoder.x86_emit_gpr_unary(Not, R32, destination.id)
      } else {
        buffer.encoder.x86_emit_gpr_unary(Not, R64, destination.id)
      }
    }
    Neg => {
      emit_move(buffer, integer_type(width), destination, source)
      if width == W32 {
        buffer.encoder.x86_emit_gpr_unary(Neg, R32, destination.id)
      } else {
        buffer.encoder.x86_emit_gpr_unary(Neg, R64, destination.id)
      }
    }
    Clz => {
      if buffer.features.lzcnt {
        buffer.record_lzcnt()
        if width == W32 {
          buffer.encoder.x86_emit_lzcnt_r32(destination.id, source.id)
        } else {
          buffer.encoder.x86_emit_lzcnt_r64(destination.id, source.id)
        }
        return
      }
      let fallback = @vcode.PhysicalReg(10, Int)
      let maximum = @vcode.PhysicalReg(11, Int)
      emit_constant(buffer, width, fallback, 0xFFFFFFFFFFFFFFFFUL)
      if width == W32 {
        buffer.encoder.x86_emit_bsr_r32_r32(destination.id, source.id)
        buffer.encoder.x86_emit_cmovcc_rr32(RawEq, destination.id, fallback.id)
        emit_constant(buffer, W32, maximum, 31UL)
        buffer.encoder.x86_emit_gpr(Sub, R32, maximum.id, destination.id)
        buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, maximum.id)
      } else {
        buffer.encoder.x86_emit_bsr_r64_r64(destination.id, source.id)
        buffer.encoder.x86_emit_cmovcc_rr(RawEq, destination.id, fallback.id)
        emit_constant(buffer, W64, maximum, 63UL)
        buffer.encoder.x86_emit_gpr(Sub, R64, maximum.id, destination.id)
        buffer.encoder.x86_emit_gpr(Mov, R64, destination.id, maximum.id)
      }
    }
    Rbit => emit_reverse_bits(width, buffer, destination, source)
    Rev => {
      emit_move(buffer, integer_type(width), destination, source)
      if width == W32 {
        buffer.encoder.x86_emit_bswap(R32, destination.id)
      } else {
        buffer.encoder.x86_emit_bswap(R64, destination.id)
      }
    }
  }
}

///|
fn emit_count_trailing_zeros(
  width : GprWidth,
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  if buffer.features.bmi1 {
    buffer.record_bmi1()
    if width == W32 {
      buffer.encoder.x86_emit_tzcnt_r32(destination.id, source.id)
    } else {
      buffer.encoder.x86_emit_tzcnt_r64(destination.id, source.id)
    }
    return
  }
  let fallback = @vcode.PhysicalReg(10, Int)
  if width == W32 {
    emit_constant(buffer, W32, fallback, 32UL)
    buffer.encoder.x86_emit_bsf_r32_r32(destination.id, source.id)
    buffer.encoder.x86_emit_cmovcc_rr32(RawEq, destination.id, fallback.id)
  } else {
    emit_constant(buffer, W64, fallback, 64UL)
    buffer.encoder.x86_emit_bsf_r64_r64(destination.id, source.id)
    buffer.encoder.x86_emit_cmovcc_rr(RawEq, destination.id, fallback.id)
  }
}

///|
fn emit_int_binary(
  buffer : CodeBuffer,
  width : GprWidth,
  operation : X64IntBinary,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> Unit {
  if operation == Sdiv || operation == Udiv {
    if width == W32 {
      if operation == Sdiv {
        buffer.encoder.x86_emit_cdq()
        buffer.encoder.x86_emit_idiv_r32(right.id)
      } else {
        buffer.encoder.x86_emit_gpr(Xor, R32, 2, 2)
        buffer.encoder.x86_emit_div_r32(right.id)
      }
    } else if operation == Sdiv {
      buffer.encoder.x86_emit_cqo()
      buffer.encoder.x86_emit_idiv_r64(right.id)
    } else {
      buffer.encoder.x86_emit_gpr(Xor, R64, 2, 2)
      buffer.encoder.x86_emit_div_r64(right.id)
    }
    return
  }
  let encoding_width : @encoding.GprEncodingWidth = if width == W32 {
    R32
  } else {
    R64
  }
  if operation == AndNot {
    if buffer.features.bmi1 {
      buffer.record_bmi1()
      buffer.encoder.x86_emit_andn(
        encoding_width,
        destination.id,
        right.id,
        left.id,
      )
    } else {
      let scratch = @vcode.PhysicalReg(10, Int)
      emit_move(buffer, integer_type(width), scratch, right)
      buffer.encoder.x86_emit_gpr_unary(Not, encoding_width, scratch.id)
      let working = if destination == scratch {
        @vcode.PhysicalReg(11, Int)
      } else {
        destination
      }
      emit_move(buffer, integer_type(width), working, left)
      buffer.encoder.x86_emit_gpr(And, encoding_width, working.id, scratch.id)
      emit_move(buffer, integer_type(width), destination, working)
    }
    return
  }
  if operation is (Lsl | Asr | Lsr | Ror | Rol) {
    if buffer.features.bmi2 && operation is (Lsl | Asr | Lsr) {
      buffer.record_bmi2()
      let bmi2_op : @encoding.Bmi2ShiftOp = match operation {
        Lsl => Shlx
        Asr => Sarx
        _ => Shrx
      }
      buffer.encoder.x86_emit_shiftx(
        bmi2_op,
        encoding_width,
        destination.id,
        left.id,
        right.id,
      )
      return
    }
    let working = if destination.id == 1 ||
      (destination == right && destination != left) {
      @vcode.PhysicalReg(10, Int)
    } else {
      destination
    }
    emit_move(buffer, integer_type(width), working, left)
    emit_move(buffer, integer_type(width), PhysicalReg(1, Int), right)
    let shift : @encoding.GprShiftOp = match operation {
      Lsl => Shl
      Asr => Sar
      Lsr => Shr
      Ror => Ror
      Rol => Rol
      _ => abort("non-shift operation in x64 shift emission")
    }
    buffer.encoder.x86_emit_gpr_shift_cl(shift, encoding_width, working.id)
    emit_move(buffer, integer_type(width), destination, working)
    return
  }
  if operation == Add && destination != left && destination != right {
    if right.id != 4 {
      buffer.encoder.x86_emit_lea_indexed(
        encoding_width,
        destination.id,
        left.id,
        right.id,
        0,
        0,
      )
      return
    } else if left.id != 4 {
      buffer.encoder.x86_emit_lea_indexed(
        encoding_width,
        destination.id,
        right.id,
        left.id,
        0,
        0,
      )
      return
    }
  }
  let instruction : @encoding.GprRegisterOp = match operation {
    Add => Add
    Sub => Sub
    Mul => Imul
    And => And
    Orr => Or
    Eor => Xor
    AndNot | Lsl | Asr | Lsr | Ror | Rol | Sdiv | Udiv =>
      abort("non-binary-register operation in x64 arithmetic emission")
  }
  if destination == right &&
    destination != left &&
    operation is (Add | Mul | And | Orr | Eor) {
    buffer.encoder.x86_emit_gpr(
      instruction,
      encoding_width,
      destination.id,
      left.id,
    )
    return
  }
  let working = if destination == right && destination != left {
    @vcode.PhysicalReg(10, Int)
  } else {
    destination
  }
  emit_move(buffer, integer_type(width), working, left)
  buffer.encoder.x86_emit_gpr(instruction, encoding_width, working.id, right.id)
  emit_move(buffer, integer_type(width), destination, working)
}

///|
fn emit_int_shift_immediate(
  buffer : CodeBuffer,
  width : GprWidth,
  operation : X64IntBinary,
  amount : Int32,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  let encoding_width : @encoding.GprEncodingWidth = if width == W32 {
    R32
  } else {
    R64
  }
  if buffer.features.bmi2 &&
    amount > 0 &&
    destination != source &&
    operation is (Ror | Rol) {
    let bit_width = if width == W32 { 32 } else { 64 }
    let mask = bit_width - 1
    let ror_amount = if operation == Ror {
      amount & mask
    } else {
      (bit_width - (amount & mask)) & mask
    }
    buffer.record_bmi2()
    buffer.encoder.x86_emit_rorx_imm8(
      encoding_width,
      destination.id,
      source.id,
      ror_amount,
    )
    return
  }
  emit_move(buffer, integer_type(width), destination, source)
  if amount == 0 {
    return
  }
  let shift : @encoding.GprShiftOp = match operation {
    Lsl => Shl
    Asr => Sar
    Lsr => Shr
    Ror => Ror
    Rol => Rol
    _ => abort("non-shift operation in x64 immediate shift emission")
  }
  buffer.encoder.x86_emit_gpr_shift_imm8(
    shift,
    encoding_width,
    destination.id,
    amount,
  )
}

///|
fn emit_int_add_shifted_left(
  buffer : CodeBuffer,
  width : GprWidth,
  amount : Int32,
  disp : Int32,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> Unit {
  let encoding_width : @encoding.GprEncodingWidth = if width == W32 {
    R32
  } else {
    R64
  }
  buffer.encoder.x86_emit_lea_indexed(
    encoding_width,
    destination.id,
    left.id,
    right.id,
    amount,
    disp,
  )
}

///|
fn emit_int_binary_immediate(
  buffer : CodeBuffer,
  width : GprWidth,
  operation : X64IntBinary,
  bits : UInt64,
  destination : @vcode.PhysicalReg,
  source : @vcode.PhysicalReg,
) -> Unit {
  if width == W64 && operation == And && bits == 0xFFFFFFFFUL {
    buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, source.id)
    return
  }
  if operation == And && bits == 0xFFUL {
    buffer.encoder.x86_emit_movzx_r32_r8(destination.id, source.id)
    return
  }
  if operation == And && bits == 0xFFFFUL {
    buffer.encoder.x86_emit_movzx_r32_r16(destination.id, source.id)
    return
  }
  let encoding_width : @encoding.GprEncodingWidth = if width == W32 {
    R32
  } else {
    R64
  }
  let imm = bits.to_int()
  if operation == Mul {
    let shift = match bits {
      3UL => Some(1)
      5UL => Some(2)
      9UL => Some(3)
      _ => None
    }
    if shift is Some(scale) && source.id != 4 {
      buffer.encoder.x86_emit_lea_indexed(
        encoding_width,
        destination.id,
        source.id,
        source.id,
        scale,
        0,
      )
      return
    }
    buffer.encoder.x86_emit_imul_imm(
      encoding_width,
      destination.id,
      source.id,
      imm,
    )
    return
  }
  if (operation == Add || operation == Sub) && bits == 0UL {
    if width == W32 {
      buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, source.id)
    } else {
      emit_move(buffer, I64, destination, source)
    }
    return
  }
  if destination != source {
    if operation == Add {
      buffer.encoder.x86_emit_lea_disp(
        encoding_width,
        destination.id,
        source.id,
        imm,
      )
      return
    }
    if operation == Sub && imm != -0x80000000 {
      buffer.encoder.x86_emit_lea_disp(
        encoding_width,
        destination.id,
        source.id,
        -imm,
      )
      return
    }
  }
  emit_move(buffer, integer_type(width), destination, source)
  let immediate_op : @encoding.GprImmediateOp = match operation {
    Add => Add
    Sub => Sub
    And => And
    Orr => Or
    Eor => Xor
    _ => abort("unsupported immediate integer operation in x64 emission")
  }
  buffer.encoder.x86_emit_gpr_imm(
    immediate_op,
    encoding_width,
    destination.id,
    imm,
  )
}

///|
fn emit_int_compare_immediate(
  buffer : CodeBuffer,
  width : GprWidth,
  bits : UInt64,
  operand : @vcode.PhysicalReg,
) -> Unit {
  let encoding_width : @encoding.GprEncodingWidth = if width == W32 {
    R32
  } else {
    R64
  }
  if bits == 0UL {
    buffer.encoder.x86_emit_gpr(Test, encoding_width, operand.id, operand.id)
  } else {
    buffer.encoder.x86_emit_gpr_imm(
      Cmp,
      encoding_width,
      operand.id,
      bits.to_int(),
    )
  }
}

///|
fn emit_int_with_overflow(
  buffer : CodeBuffer,
  width : GprWidth,
  operation : @lowering.IntOverflowOp,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  result : @vcode.PhysicalReg,
  overflow : @vcode.PhysicalReg,
) -> Unit {
  match operation {
    Add(signedness) => {
      let working = if result == right && result != left {
        @vcode.PhysicalReg(10, Int)
      } else {
        result
      }
      emit_move(buffer, integer_type(width), working, left)
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Add, R32, working.id, right.id)
      } else {
        buffer.encoder.x86_emit_gpr(Add, R64, working.id, right.id)
      }
      buffer.encoder.x86_emit_setcc_r8(
        if signedness == Signed {
          RawVs
        } else {
          RawLo
        },
        overflow.id,
      )
      buffer.encoder.x86_emit_movzx_r32_r8(overflow.id, overflow.id)
      emit_move(buffer, integer_type(width), result, working)
    }
    Sub(signedness) => {
      let working = if result == right && result != left {
        @vcode.PhysicalReg(10, Int)
      } else {
        result
      }
      emit_move(buffer, integer_type(width), working, left)
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Sub, R32, working.id, right.id)
      } else {
        buffer.encoder.x86_emit_gpr(Sub, R64, working.id, right.id)
      }
      buffer.encoder.x86_emit_setcc_r8(
        if signedness == Signed {
          RawVs
        } else {
          RawLo
        },
        overflow.id,
      )
      buffer.encoder.x86_emit_movzx_r32_r8(overflow.id, overflow.id)
      emit_move(buffer, integer_type(width), result, working)
    }
    Mul(signedness) => {
      ignore(left)
      if width == W32 {
        if signedness == Signed {
          buffer.encoder.x86_emit_imul1_r32(right.id)
        } else {
          buffer.encoder.x86_emit_mul_r32(right.id)
        }
      } else if signedness == Signed {
        buffer.encoder.x86_emit_imul1_r64(right.id)
      } else {
        buffer.encoder.x86_emit_mul_r64(right.id)
      }
      buffer.encoder.x86_emit_setcc_r8(RawVs, overflow.id)
      buffer.encoder.x86_emit_movzx_r32_r8(overflow.id, overflow.id)
      ignore(result)
    }
  }
}

///|
fn emit_vector_constant(
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  low : UInt64,
  high : UInt64,
) -> Unit {
  if low == 0UL && high == 0UL {
    buffer.encoder.x86_emit_xmm(Xorps, destination.id, destination.id)
    return
  }
  if low == 0xFFFFFFFFFFFFFFFFUL && high == 0xFFFFFFFFFFFFFFFFUL {
    buffer.encoder.x86_emit_pcmpeq_xmm_xmm(S32, destination.id, destination.id)
    return
  }
  let scratch = @vcode.PhysicalReg(10, Int)
  if low == high {
    if (low & 0xFFFFFFFFUL) == low >> 32 {
      emit_constant(buffer, W32, scratch, low & 0xFFFFFFFFUL)
      buffer.encoder.x86_emit_movd_xmm_r32(destination.id, scratch.id)
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
      return
    }
    if buffer.use_constant_pool {
      emit_pool_v128_load(buffer, destination, low, high)
      return
    }
    emit_constant(buffer, W64, scratch, low)
    buffer.encoder.x86_emit_movq_xmm_r64(destination.id, scratch.id)
    buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
      destination.id,
      destination.id,
      0x44,
    )
    return
  }
  if buffer.use_constant_pool && high != 0UL {
    emit_pool_v128_load(buffer, destination, low, high)
    return
  }
  emit_constant(buffer, W64, scratch, low)
  buffer.encoder.x86_emit_movq_xmm_r64(destination.id, scratch.id)
  if high != 0UL {
    emit_constant(buffer, W64, scratch, high)
    buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(destination.id, scratch.id, 1)
  }
}

///|
fn emit_xmm_select(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  condition : @vcode.PhysicalReg,
  when_true : @vcode.PhysicalReg,
  when_false : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if !buffer.features.avx {
    match ty {
      F32 => {
        buffer.encoder.x86_emit_gpr(Test, R32, condition.id, condition.id)
        buffer.encoder.x86_emit_movd_r32_xmm(10, when_true.id)
        buffer.encoder.x86_emit_movd_r32_xmm(11, when_false.id)
        buffer.encoder.x86_emit_cmovcc_rr32(RawNe, 11, 10)
        buffer.encoder.x86_emit_movd_xmm_r32(destination.id, 11)
      }
      F64 => {
        buffer.encoder.x86_emit_gpr(Test, R32, condition.id, condition.id)
        buffer.encoder.x86_emit_movq_r64_xmm(10, when_true.id)
        buffer.encoder.x86_emit_movq_r64_xmm(11, when_false.id)
        buffer.encoder.x86_emit_cmovcc_rr(RawNe, 11, 10)
        buffer.encoder.x86_emit_movq_xmm_r64(destination.id, 11)
      }
      V128 => {
        buffer.encoder.x86_emit_gpr(Test, R32, condition.id, condition.id)
        let false_branch = buffer.emit_local_jcc_rel8(RawEq)
        emit_move(buffer, V128, destination, when_true)
        let done = buffer.emit_local_jmp_rel8()
        buffer.patch_local_rel8(false_branch, buffer.position())
        emit_move(buffer, V128, destination, when_false)
        buffer.patch_local_rel8(done, buffer.position())
      }
      _ => raise InvalidFloatInstruction
    }
    return
  }
  if when_true == when_false {
    emit_move(buffer, ty, destination, when_true)
    return
  }
  // `cmp cond_32, 1` sets CF=1 iff cond_32 == 0; `sbb r10, r10` turns CF into
  // an all-ones mask for `when_false` (cond == 0) and zero for `when_true`.
  buffer.record_avx()
  buffer.encoder.x86_emit_gpr_imm(Cmp, R32, condition.id, 1)
  match ty {
    F32 => {
      buffer.encoder.x86_emit_gpr(Sbb, R32, 10, 10)
      buffer.encoder.x86_emit_movd_xmm_r32(14, 10)
      buffer.encoder.x86_emit_vblendvps_xmm(
        destination.id,
        when_true.id,
        when_false.id,
        14,
      )
    }
    F64 => {
      buffer.encoder.x86_emit_gpr(Sbb, R64, 10, 10)
      buffer.encoder.x86_emit_movq_xmm_r64(14, 10)
      buffer.encoder.x86_emit_vblendvpd_xmm(
        destination.id,
        when_true.id,
        when_false.id,
        14,
      )
    }
    V128 => {
      buffer.encoder.x86_emit_gpr(Sbb, R32, 10, 10)
      buffer.encoder.x86_emit_movd_xmm_r32(14, 10)
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(14, 14, 0)
      buffer.encoder.x86_emit_vpblendvb_xmm(
        destination.id,
        when_true.id,
        when_false.id,
        14,
      )
    }
    _ => raise InvalidFloatInstruction
  }
}

///|
fn emit_vector_select(
  buffer : CodeBuffer,
  condition : @vcode.PhysicalReg,
  when_true : @vcode.PhysicalReg,
  when_false : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  emit_xmm_select(buffer, V128, condition, when_true, when_false, destination)
}

///|
fn emit_spectre_guard(
  buffer : CodeBuffer,
  condition : @vcode.PhysicalReg,
  true_address : @vcode.PhysicalReg,
  false_address : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  buffer.encoder.x86_emit_gpr(Test, R32, condition.id, condition.id)
  if destination == true_address {
    buffer.encoder.x86_emit_cmovcc_rr(RawEq, destination.id, false_address.id)
  } else {
    emit_move(buffer, Ptr64, destination, false_address)
    buffer.encoder.x86_emit_cmovcc_rr(RawNe, destination.id, true_address.id)
  }
}

///|
fn emit_vector_splat(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  match lane {
    I8x16 => {
      buffer.encoder.x86_emit_movd_xmm_r32(destination.id, source.id)
      buffer.encoder.x86_emit_xmm(Punpcklbw, destination.id, destination.id)
      buffer.encoder.x86_emit_pshuflw_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
    }
    I16x8 => {
      buffer.encoder.x86_emit_movd_xmm_r32(destination.id, source.id)
      buffer.encoder.x86_emit_pshuflw_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
    }
    I32x4 => {
      buffer.encoder.x86_emit_movd_xmm_r32(destination.id, source.id)
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
    }
    I64x2 => {
      buffer.encoder.x86_emit_movq_xmm_r64(destination.id, source.id)
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0x44,
      )
    }
    F32x4 => {
      emit_move(buffer, F32, destination, source)
      buffer.encoder.x86_emit_shufps_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
    }
    F64x2 => {
      emit_move(buffer, F64, destination, source)
      buffer.encoder.x86_emit_shufpd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0,
      )
    }
  }
}

///|
fn emit_vector_extract_lane(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  index : Int32,
  extension : @native.Signedness?,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  match lane {
    I8x16 => {
      buffer.encoder.x86_emit_pextrb_r32_xmm_imm8(
        destination.id,
        source.id,
        index,
      )
      if extension is Some(Signed) {
        buffer.encoder.x86_emit_movsx_r32_r8(destination.id, destination.id)
      }
    }
    I16x8 => {
      buffer.encoder.x86_emit_pextrw_r32_xmm_imm8(
        destination.id,
        source.id,
        index,
      )
      if extension is Some(Signed) {
        buffer.encoder.x86_emit_movsx_r32_r16(destination.id, destination.id)
      }
    }
    I32x4 =>
      buffer.encoder.x86_emit_pextrd_r32_xmm_imm8(
        destination.id,
        source.id,
        index,
      )
    I64x2 =>
      buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(
        destination.id,
        source.id,
        index,
      )
    F32x4 => {
      emit_move(buffer, V128, destination, source)
      if index != 0 {
        buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
          destination.id,
          destination.id,
          (index & 3) * 0x55,
        )
      }
    }
    F64x2 => {
      emit_move(buffer, V128, destination, source)
      if index == 1 {
        buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
          destination.id,
          destination.id,
          0xEE,
        )
      }
    }
  }
}

///|
fn emit_vector_replace_lane(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  index : Int32,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  match lane {
    I8x16 =>
      buffer.encoder.x86_emit_pinsrb_xmm_r32_imm8(
        destination.id,
        source.id,
        index,
      )
    I16x8 =>
      buffer.encoder.x86_emit_pinsrw_xmm_r32_imm8(
        destination.id,
        source.id,
        index,
      )
    I32x4 =>
      buffer.encoder.x86_emit_pinsrd_xmm_r32_imm8(
        destination.id,
        source.id,
        index,
      )
    I64x2 =>
      buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(
        destination.id,
        source.id,
        index,
      )
    F32x4 =>
      buffer.encoder.x86_emit_insertps_xmm_xmm_imm8(
        destination.id,
        source.id,
        (index & 3) << 4,
      )
    F64x2 =>
      if index == 0 {
        buffer.encoder.x86_emit_xmm(Movsd, destination.id, source.id)
      } else {
        buffer.encoder.x86_emit_xmm(Movlhps, destination.id, source.id)
      }
  }
}

///|
fn emit_vector_table_lookup(
  buffer : CodeBuffer,
  table : @vcode.PhysicalReg,
  indices : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  let mask = @vcode.PhysicalReg(15, FpVector)
  let constant = @vcode.PhysicalReg(14, FpVector)
  if buffer.features.avx {
    buffer.record_avx()
    emit_vector_constant(
      buffer, constant, 0x7070707070707070UL, 0x7070707070707070UL,
    )
    buffer.encoder.x86_emit_vex_xmm(Paddusb, mask.id, indices.id, constant.id)
    buffer.encoder.x86_emit_vex_xmm(Pshufb, destination.id, table.id, mask.id)
    return
  }
  emit_move(buffer, V128, mask, indices)
  emit_move(buffer, V128, destination, table)
  emit_vector_constant(
    buffer, constant, 0x7070707070707070UL, 0x7070707070707070UL,
  )
  buffer.encoder.x86_emit_xmm(Paddusb, mask.id, constant.id)
  buffer.encoder.x86_emit_xmm(Pshufb, destination.id, mask.id)
}

///|
fn emit_vector_shuffle(
  buffer : CodeBuffer,
  mask : FixedArray[Int32],
  first : @vcode.PhysicalReg,
  second : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let all_first = mask.all(lane => lane < 16)
  let all_second = mask.all(lane => lane >= 16)
  let single_source = if all_first || first == second {
    Some(first)
  } else if all_second {
    Some(second)
  } else {
    None
  }
  if single_source is Some(source) {
    let mut is_dword_shuffle = true
    let mut imm8 = 0
    for group in 0..<4 {
      let b0 = mask[group * 4] & 15
      let b1 = mask[group * 4 + 1] & 15
      let b2 = mask[group * 4 + 2] & 15
      let b3 = mask[group * 4 + 3] & 15
      if (b0 & 3) != 0 || b1 != b0 + 1 || b2 != b0 + 2 || b3 != b0 + 3 {
        is_dword_shuffle = false
        break
      }
      imm8 = imm8 | (b0 >> 2 << (group * 2))
    }
    if is_dword_shuffle {
      if imm8 == 0xE4 {
        emit_move(buffer, V128, destination, source)
      } else {
        buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
          destination.id,
          source.id,
          imm8,
        )
      }
      return
    }
  }
  // Contiguous 16-byte window across (second || first) or (first || second).
  let start_forward = mask[0]
  if start_forward >= 1 && start_forward <= 15 {
    let mut contiguous = true
    for index in 1..<16 {
      if mask[index] != start_forward + index {
        contiguous = false
        break
      }
    }
    if contiguous {
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_palignr_xmm_imm8(
          destination.id,
          second.id,
          first.id,
          start_forward,
        )
      } else {
        let low_source = prepare_xmm_two_operand(
          buffer, destination, second, first,
        )
        buffer.encoder.x86_emit_palignr_xmm_xmm_imm8(
          destination.id,
          low_source.id,
          start_forward,
        )
      }
      return
    }
  }
  let start_reverse = (mask[0] + 16) & 31
  if start_reverse >= 1 && start_reverse <= 15 {
    let mut contiguous = true
    for index in 1..<16 {
      if ((mask[index] + 16) & 31) != start_reverse + index {
        contiguous = false
        break
      }
    }
    if contiguous {
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_palignr_xmm_imm8(
          destination.id,
          first.id,
          second.id,
          start_reverse,
        )
      } else {
        let low_source = prepare_xmm_two_operand(
          buffer, destination, first, second,
        )
        buffer.encoder.x86_emit_palignr_xmm_xmm_imm8(
          destination.id,
          low_source.id,
          start_reverse,
        )
      }
      return
    }
  }
  if single_source is Some(source) {
    let mut low = 0UL
    let mut high = 0UL
    for index in 0..<16 {
      let lane = (mask[index] & 15).to_uint64()
      let shift = index % 8 * 8
      if index < 8 {
        low = low | (lane << shift)
      } else {
        high = high | (lane << shift)
      }
    }
    let mask_reg = @vcode.PhysicalReg(15, FpVector)
    emit_vector_constant(buffer, mask_reg, low, high)
    if buffer.features.avx {
      buffer.record_avx()
      buffer.encoder.x86_emit_vex_xmm(
        Pshufb,
        destination.id,
        source.id,
        mask_reg.id,
      )
    } else {
      emit_move(buffer, V128, destination, source)
      buffer.encoder.x86_emit_xmm(Pshufb, destination.id, mask_reg.id)
    }
    return
  }
  let mut first_low = 0UL
  let mut first_high = 0UL
  let mut second_low = 0UL
  let mut second_high = 0UL
  for index in 0..<16 {
    let lane = mask[index]
    let shift = index % 8 * 8
    let first_index = if lane < 16 { lane } else { 0x80 }
    let second_index = if lane >= 16 { lane - 16 } else { 0x80 }
    if index < 8 {
      first_low = first_low | (first_index.to_uint64() << shift)
      second_low = second_low | (second_index.to_uint64() << shift)
    } else {
      first_high = first_high | (first_index.to_uint64() << shift)
      second_high = second_high | (second_index.to_uint64() << shift)
    }
  }
  let first_copy = @vcode.PhysicalReg(14, FpVector)
  let second_copy = @vcode.PhysicalReg(15, FpVector)
  // Copy `second` into XMM15 before writing XMM14 so a spilled `second` in XMM14 is preserved.
  emit_move(buffer, V128, second_copy, second)
  emit_move(buffer, V128, first_copy, first)
  emit_vector_constant(buffer, destination, first_low, first_high)
  buffer.encoder.x86_emit_xmm(Pshufb, first_copy.id, destination.id)
  emit_vector_constant(buffer, destination, second_low, second_high)
  buffer.encoder.x86_emit_xmm(Pshufb, second_copy.id, destination.id)
  emit_move(buffer, V128, destination, first_copy)
  buffer.encoder.x86_emit_xmm(Por, destination.id, second_copy.id)
}

///|
fn raw_integer_lane(
  lane : @lowering.VectorLane,
) -> RawLaneSize raise X64EmitError {
  match lane {
    I8x16 => B8
    I16x8 => H16
    I32x4 => S32
    I64x2 => D64
    F32x4 | F64x2 => raise InvalidVectorInstruction
  }
}

///|
fn emit_vector_int_unary(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : X64VectorIntUnary,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let raw_lane = raw_integer_lane(lane)
  match operation {
    Absolute =>
      match lane {
        I8x16 => buffer.encoder.x86_emit_xmm(Pabsb, destination.id, source.id)
        I16x8 => buffer.encoder.x86_emit_xmm(Pabsw, destination.id, source.id)
        I32x4 => buffer.encoder.x86_emit_xmm(Pabsd, destination.id, source.id)
        I64x2 => {
          let sign = @vcode.PhysicalReg(14, FpVector)
          emit_move(buffer, V128, destination, source)
          emit_move(buffer, V128, sign, source)
          buffer.encoder.x86_emit_psrad_xmm_imm8(sign.id, 31)
          buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(sign.id, sign.id, 0xF5)
          buffer.encoder.x86_emit_xmm(Pxor, destination.id, sign.id)
          buffer.encoder.x86_emit_psub_xmm_xmm(D64, destination.id, sign.id)
        }
        _ => raise InvalidVectorInstruction
      }
    Negate => {
      let source_reg = if destination == source {
        let scratch = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, V128, scratch, source)
        scratch
      } else {
        source
      }
      buffer.encoder.x86_emit_xmm(Pxor, destination.id, destination.id)
      buffer.encoder.x86_emit_psub_xmm_xmm(
        raw_lane,
        destination.id,
        source_reg.id,
      )
    }
    PopulationCount => {
      if lane != I8x16 {
        raise InvalidVectorInstruction
      }
      let source_copy = @vcode.PhysicalReg(14, FpVector)
      let table = @vcode.PhysicalReg(15, FpVector)
      emit_move(buffer, V128, source_copy, source)
      emit_vector_constant(
        buffer, destination, 0x0F0F0F0F0F0F0F0FUL, 0x0F0F0F0F0F0F0F0FUL,
      )
      buffer.encoder.x86_emit_xmm(Pand, destination.id, source_copy.id)
      emit_vector_constant(
        buffer, table, 0x0302020102010100UL, 0x0403030203020201UL,
      )
      buffer.encoder.x86_emit_xmm(Pshufb, table.id, destination.id)
      emit_move(buffer, V128, destination, source_copy)
      buffer.encoder.x86_emit_psrlw_xmm_imm8(destination.id, 4)
      emit_vector_constant(
        buffer, source_copy, 0x0F0F0F0F0F0F0F0FUL, 0x0F0F0F0F0F0F0F0FUL,
      )
      buffer.encoder.x86_emit_xmm(Pand, destination.id, source_copy.id)
      emit_vector_constant(
        buffer, source_copy, 0x0302020102010100UL, 0x0403030203020201UL,
      )
      buffer.encoder.x86_emit_xmm(Pshufb, source_copy.id, destination.id)
      buffer.encoder.x86_emit_padd_xmm_xmm(B8, table.id, source_copy.id)
      emit_move(buffer, V128, destination, table)
    }
    ExtendAddPairwise(signedness) =>
      match lane {
        I16x8 => {
          let ones = @vcode.PhysicalReg(14, FpVector)
          let input = if signedness == Signed && destination == source {
            let preserved = @vcode.PhysicalReg(15, FpVector)
            emit_move(buffer, V128, preserved, source)
            preserved
          } else {
            source
          }
          emit_vector_constant(
            buffer, ones, 0x0101010101010101UL, 0x0101010101010101UL,
          )
          if signedness == Signed {
            emit_move(buffer, V128, destination, ones)
            buffer.encoder.x86_emit_xmm(Pmaddubsw, destination.id, input.id)
          } else {
            emit_move(buffer, V128, destination, source)
            buffer.encoder.x86_emit_xmm(Pmaddubsw, destination.id, ones.id)
          }
        }
        I32x4 => {
          let ones = @vcode.PhysicalReg(14, FpVector)
          emit_move(buffer, V128, destination, source)
          if signedness == Unsigned {
            emit_vector_constant(
              buffer, ones, 0x8000800080008000UL, 0x8000800080008000UL,
            )
            buffer.encoder.x86_emit_xmm(Pxor, destination.id, ones.id)
          }
          emit_vector_constant(
            buffer, ones, 0x0001000100010001UL, 0x0001000100010001UL,
          )
          buffer.encoder.x86_emit_xmm(Pmaddwd, destination.id, ones.id)
          if signedness == Unsigned {
            emit_vector_constant(
              buffer, ones, 0x0001000000010000UL, 0x0001000000010000UL,
            )
            buffer.encoder.x86_emit_padd_xmm_xmm(S32, destination.id, ones.id)
          }
        }
        I64x2 => {
          let even = @vcode.PhysicalReg(14, FpVector)
          let odd = @vcode.PhysicalReg(15, FpVector)
          buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(even.id, source.id, 0x88)
          buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(odd.id, source.id, 0xDD)
          if signedness == Signed {
            buffer.encoder.x86_emit_xmm(Pmovsxdq, even.id, even.id)
            buffer.encoder.x86_emit_xmm(Pmovsxdq, odd.id, odd.id)
          } else {
            buffer.encoder.x86_emit_xmm(Pmovzxdq, even.id, even.id)
            buffer.encoder.x86_emit_xmm(Pmovzxdq, odd.id, odd.id)
          }
          buffer.encoder.x86_emit_padd_xmm_xmm(D64, even.id, odd.id)
          emit_move(buffer, V128, destination, even)
        }
        _ => raise InvalidVectorInstruction
      }
  }
}

///|
fn emit_vector_int_binary(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : X64VectorIntBinary,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let raw_lane = raw_integer_lane(lane)
  match operation {
    Add | Sub =>
      if buffer.features.avx {
        buffer.record_avx()
        if operation == Add {
          buffer.encoder.x86_emit_vex_padd_xmm(
            raw_lane,
            destination.id,
            left.id,
            right.id,
          )
        } else {
          buffer.encoder.x86_emit_vex_psub_xmm(
            raw_lane,
            destination.id,
            left.id,
            right.id,
          )
        }
      } else if operation == Add {
        let source = prepare_xmm_commutative_two_operand(
          buffer, destination, left, right,
        )
        buffer.encoder.x86_emit_padd_xmm_xmm(
          raw_lane,
          destination.id,
          source.id,
        )
      } else {
        let source = prepare_xmm_two_operand(buffer, destination, left, right)
        buffer.encoder.x86_emit_psub_xmm_xmm(
          raw_lane,
          destination.id,
          source.id,
        )
      }
    Mul =>
      if lane == I8x16 {
        let odd = @vcode.PhysicalReg(14, FpVector)
        let scratch = @vcode.PhysicalReg(15, FpVector)
        emit_move(buffer, V128, odd, left)
        buffer.encoder.x86_emit_psrlw_xmm_imm8(odd.id, 8)
        emit_move(buffer, V128, scratch, right)
        buffer.encoder.x86_emit_psrlw_xmm_imm8(scratch.id, 8)
        buffer.encoder.x86_emit_xmm(Pmullw, odd.id, scratch.id)
        buffer.encoder.x86_emit_psllw_xmm_imm8(odd.id, 8)
        emit_xmm_commutative_binary(buffer, Pmullw, destination, left, right)
        emit_vector_constant(
          buffer, scratch, 0x00FF00FF00FF00FFUL, 0x00FF00FF00FF00FFUL,
        )
        buffer.encoder.x86_emit_xmm(Pand, destination.id, scratch.id)
        buffer.encoder.x86_emit_xmm(Por, destination.id, odd.id)
      } else if lane == I16x8 || lane == I32x4 {
        let op : @encoding.VexXmmBinaryOp = if lane == I16x8 {
          Pmullw
        } else {
          Pmulld
        }
        emit_xmm_commutative_binary(buffer, op, destination, left, right)
      } else if lane == I64x2 {
        let left_source = if destination == left {
          let preserved = @vcode.PhysicalReg(14, FpVector)
          emit_move(buffer, V128, preserved, left)
          preserved
        } else {
          left
        }
        let right_source = if destination == right {
          if right == left {
            left_source
          } else {
            let preserved = @vcode.PhysicalReg(15, FpVector)
            emit_move(buffer, V128, preserved, right)
            preserved
          }
        } else {
          right
        }
        for index in 0..<2 {
          buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(10, left_source.id, index)
          buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(
            11,
            right_source.id,
            index,
          )
          buffer.encoder.x86_emit_gpr(Imul, R64, 10, 11)
          if index == 0 {
            buffer.encoder.x86_emit_movq_xmm_r64(destination.id, 10)
          } else {
            buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(destination.id, 10, 1)
          }
        }
      } else {
        raise InvalidVectorInstruction
      }
    AverageUnsigned =>
      if lane == I8x16 {
        emit_xmm_commutative_binary(buffer, Pavgb, destination, left, right)
      } else if lane == I16x8 {
        emit_xmm_commutative_binary(buffer, Pavgw, destination, left, right)
      } else {
        raise InvalidVectorInstruction
      }
    Min(signedness) | Max(signedness) =>
      if lane == I64x2 {
        let left_source = if destination == left {
          let preserved = @vcode.PhysicalReg(14, FpVector)
          emit_move(buffer, V128, preserved, left)
          preserved
        } else {
          left
        }
        let right_source = if destination == right {
          if right == left {
            left_source
          } else {
            let preserved = @vcode.PhysicalReg(15, FpVector)
            emit_move(buffer, V128, preserved, right)
            preserved
          }
        } else {
          right
        }
        let choose_right : RawCondition = match (operation, signedness) {
          (Min(_), Signed) => RawGt
          (Min(_), Unsigned) => RawHi
          (Max(_), Signed) => RawLt
          (Max(_), Unsigned) => RawLo
          _ => RawAl
        }
        for index in 0..<2 {
          buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(10, left_source.id, index)
          buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(
            11,
            right_source.id,
            index,
          )
          buffer.encoder.x86_emit_gpr(Cmp, R64, 10, 11)
          buffer.encoder.x86_emit_cmovcc_rr(choose_right, 10, 11)
          if index == 0 {
            buffer.encoder.x86_emit_movq_xmm_r64(destination.id, 10)
          } else {
            buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(destination.id, 10, 1)
          }
        }
      } else {
        let op : @encoding.VexXmmBinaryOp = match
          (operation, signedness, lane) {
          (Min(_), Signed, I8x16) => Pminsb
          (Min(_), Signed, I16x8) => Pminsw
          (Min(_), Signed, I32x4) => Pminsd
          (Min(_), Unsigned, I8x16) => Pminub
          (Min(_), Unsigned, I16x8) => Pminuw
          (Min(_), Unsigned, I32x4) => Pminud
          (Max(_), Signed, I8x16) => Pmaxsb
          (Max(_), Signed, I16x8) => Pmaxsw
          (Max(_), Signed, I32x4) => Pmaxsd
          (Max(_), Unsigned, I8x16) => Pmaxub
          (Max(_), Unsigned, I16x8) => Pmaxuw
          (Max(_), Unsigned, I32x4) => Pmaxud
          _ => raise InvalidVectorInstruction
        }
        emit_xmm_commutative_binary(buffer, op, destination, left, right)
      }
    SaturatingAdd(signedness) | SaturatingSub(signedness) => {
      let op : @encoding.VexXmmBinaryOp = match (operation, signedness, lane) {
        (SaturatingAdd(_), Signed, I8x16) => Paddsb
        (SaturatingAdd(_), Signed, I16x8) => Paddsw
        (SaturatingAdd(_), Unsigned, I8x16) => Paddusb
        (SaturatingAdd(_), Unsigned, I16x8) => Paddusw
        (SaturatingSub(_), Signed, I8x16) => Psubsb
        (SaturatingSub(_), Signed, I16x8) => Psubsw
        (SaturatingSub(_), Unsigned, I8x16) => Psubusb
        (SaturatingSub(_), Unsigned, I16x8) => Psubusw
        _ => raise InvalidVectorInstruction
      }
      if operation is SaturatingAdd(_) {
        emit_xmm_commutative_binary(buffer, op, destination, left, right)
      } else {
        emit_xmm_binary(buffer, op, destination, left, right)
      }
    }
    ExtendMultiply(half, signedness) => {
      let first = @vcode.PhysicalReg(14, FpVector)
      let second = @vcode.PhysicalReg(15, FpVector)
      emit_vector_extension(buffer, lane, half == High, signedness, left, first)
      emit_vector_extension(
        buffer,
        lane,
        half == High,
        signedness,
        right,
        second,
      )
      emit_vector_int_binary(buffer, lane, Mul, first, second, destination)
    }
    Dot16To32Signed =>
      emit_xmm_commutative_binary(buffer, Pmaddwd, destination, left, right)
    Q15MultiplyRoundedSaturating => {
      emit_xmm_commutative_binary(buffer, Pmulhrsw, destination, left, right)
      let minimum = @vcode.PhysicalReg(14, FpVector)
      let mask = @vcode.PhysicalReg(15, FpVector)
      emit_vector_constant(
        buffer, minimum, 0x8000800080008000UL, 0x8000800080008000UL,
      )
      emit_move(buffer, V128, mask, destination)
      buffer.encoder.x86_emit_pcmpeq_xmm_xmm(H16, mask.id, minimum.id)
      buffer.encoder.x86_emit_xmm(Pxor, destination.id, mask.id)
    }
  }
}

///|
fn emit_vector_extension(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  high : Bool,
  signedness : @native.Signedness,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let input = if high {
    emit_move(buffer, V128, destination, source)
    if lane == I64x2 {
      buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
        destination.id,
        destination.id,
        0xEE,
      )
    } else {
      buffer.encoder.x86_emit_palignr_xmm_xmm_imm8(
        destination.id,
        destination.id,
        8,
      )
    }
    destination
  } else {
    source
  }
  match (lane, signedness) {
    (I16x8, Signed) =>
      buffer.encoder.x86_emit_xmm(Pmovsxbw, destination.id, input.id)
    (I16x8, Unsigned) =>
      buffer.encoder.x86_emit_xmm(Pmovzxbw, destination.id, input.id)
    (I32x4, Signed) =>
      buffer.encoder.x86_emit_xmm(Pmovsxwd, destination.id, input.id)
    (I32x4, Unsigned) =>
      buffer.encoder.x86_emit_xmm(Pmovzxwd, destination.id, input.id)
    (I64x2, Signed) =>
      buffer.encoder.x86_emit_xmm(Pmovsxdq, destination.id, input.id)
    (I64x2, Unsigned) =>
      buffer.encoder.x86_emit_xmm(Pmovzxdq, destination.id, input.id)
    _ => raise InvalidVectorInstruction
  }
}

///|
fn emit_vector_narrow(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  signedness : @native.Signedness,
  low : @vcode.PhysicalReg,
  high : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let op : @encoding.VexXmmBinaryOp = match (lane, signedness) {
    (I8x16, Signed) => Packsswb
    (I8x16, Unsigned) => Packuswb
    (I16x8, Signed) => Packssdw
    (I16x8, Unsigned) => Packusdw
    _ => raise InvalidVectorInstruction
  }
  emit_xmm_binary(buffer, op, destination, low, high)
}

///|
fn emit_vector_conversion(
  buffer : CodeBuffer,
  conversion : X64VectorConversion,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let first = @vcode.PhysicalReg(14, FpVector)
  let second = @vcode.PhysicalReg(15, FpVector)
  match conversion {
    FloatToInt(F32x4, signedness) =>
      if signedness == Signed {
        emit_move(buffer, V128, first, source)
        buffer.encoder.x86_emit_cmpps_xmm_xmm_imm8(first.id, first.id, 0)
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_xmm(Andps, destination.id, first.id)
        buffer.encoder.x86_emit_xmm(Pxor, first.id, destination.id)
        buffer.encoder.x86_emit_xmm(Cvttps2dq, destination.id, destination.id)
        buffer.encoder.x86_emit_xmm(Pand, first.id, destination.id)
        buffer.encoder.x86_emit_psrad_xmm_imm8(first.id, 31)
        buffer.encoder.x86_emit_xmm(Pxor, destination.id, first.id)
      } else {
        buffer.encoder.x86_emit_xmm(Pxor, second.id, second.id)
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_xmm(Maxps, destination.id, second.id)
        buffer.encoder.x86_emit_xmm(Pcmpeqd, second.id, second.id)
        buffer.encoder.x86_emit_psrld_xmm_imm8(second.id, 1)
        buffer.encoder.x86_emit_xmm(Cvtdq2ps, second.id, second.id)
        emit_move(buffer, V128, first, destination)
        buffer.encoder.x86_emit_xmm(Cvttps2dq, destination.id, destination.id)
        buffer.encoder.x86_emit_xmm(Subps, first.id, second.id)
        buffer.encoder.x86_emit_cmpps_xmm_xmm_imm8(second.id, first.id, 2)
        buffer.encoder.x86_emit_xmm(Cvttps2dq, first.id, first.id)
        buffer.encoder.x86_emit_xmm(Pxor, first.id, second.id)
        buffer.encoder.x86_emit_xmm(Pxor, second.id, second.id)
        buffer.encoder.x86_emit_xmm(Pmaxsd, first.id, second.id)
        buffer.encoder.x86_emit_padd_xmm_xmm(S32, destination.id, first.id)
      }
    FloatToInt(F64x2, signedness) =>
      if signedness == Signed {
        emit_move(buffer, V128, first, source)
        buffer.encoder.x86_emit_cmppd_xmm_xmm_imm8(first.id, first.id, 0)
        emit_vector_constant(
          buffer, second, 0x41DFFFFFFFC00000UL, 0x41DFFFFFFFC00000UL,
        )
        buffer.encoder.x86_emit_xmm(Andpd, first.id, second.id)
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_xmm(Minpd, destination.id, first.id)
        buffer.encoder.x86_emit_xmm(Cvttpd2dq, destination.id, destination.id)
      } else {
        buffer.encoder.x86_emit_xmm(Xorpd, second.id, second.id)
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_xmm(Maxpd, destination.id, second.id)
        emit_vector_constant(
          buffer, first, 0x41EFFFFFFFE00000UL, 0x41EFFFFFFFE00000UL,
        )
        buffer.encoder.x86_emit_xmm(Minpd, destination.id, first.id)
        buffer.encoder.x86_emit_roundpd_xmm_xmm_imm8(
          destination.id,
          destination.id,
          3,
        )
        emit_vector_constant(
          buffer, first, 0x4330000000000000UL, 0x4330000000000000UL,
        )
        buffer.encoder.x86_emit_xmm(Addpd, destination.id, first.id)
        buffer.encoder.x86_emit_shufps_xmm_xmm_imm8(
          destination.id,
          second.id,
          0x88,
        )
      }
    IntToFloat(F32x4, signedness) =>
      if signedness == Signed {
        buffer.encoder.x86_emit_xmm(Cvtdq2ps, destination.id, source.id)
      } else {
        emit_move(buffer, V128, first, source)
        buffer.encoder.x86_emit_pslld_xmm_imm8(first.id, 16)
        buffer.encoder.x86_emit_psrld_xmm_imm8(first.id, 16)
        emit_move(buffer, V128, second, source)
        buffer.encoder.x86_emit_psub_xmm_xmm(S32, second.id, first.id)
        buffer.encoder.x86_emit_xmm(Cvtdq2ps, first.id, first.id)
        buffer.encoder.x86_emit_psrld_xmm_imm8(second.id, 1)
        buffer.encoder.x86_emit_xmm(Cvtdq2ps, second.id, second.id)
        buffer.encoder.x86_emit_xmm(Addps, second.id, second.id)
        emit_move(buffer, V128, destination, second)
        buffer.encoder.x86_emit_xmm(Addps, destination.id, first.id)
      }
    IntToFloat(F64x2, signedness) =>
      if signedness == Signed {
        buffer.encoder.x86_emit_xmm(Cvtdq2pd, destination.id, source.id)
      } else {
        emit_vector_constant(buffer, first, 0x4330000043300000UL, 0UL)
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_xmm(Unpcklps, destination.id, first.id)
        emit_vector_constant(
          buffer, first, 0x4330000000000000UL, 0x4330000000000000UL,
        )
        buffer.encoder.x86_emit_xmm(Subpd, destination.id, first.id)
      }
    PromoteLowF32x4 =>
      buffer.encoder.x86_emit_xmm(Cvtps2pd, destination.id, source.id)
    DemoteZeroF64x2 => {
      let input = if destination == source {
        emit_move(buffer, V128, first, source)
        first
      } else {
        source
      }
      buffer.encoder.x86_emit_xmm(Xorps, destination.id, destination.id)
      buffer.encoder.x86_emit_xmm(Cvtpd2ps, destination.id, input.id)
    }
    ExtendLow(_, _) | ExtendHigh(_, _) | Narrow(_, _) =>
      raise InvalidVectorInstruction
    FloatToInt(I8x16 | I16x8 | I32x4 | I64x2, _)
    | IntToFloat(I8x16 | I16x8 | I32x4 | I64x2, _) =>
      raise InvalidVectorInstruction
  }
}

///|
fn emit_vector_predicate(
  buffer : CodeBuffer,
  predicate : X64VectorPredicate,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match predicate {
    BitMask(lane) => emit_vector_bitmask(buffer, lane, source, destination)
    AnyTrue => {
      buffer.encoder.x86_emit_gpr(Xor, R32, destination.id, destination.id)
      buffer.encoder.x86_emit_xmm(Ptest, source.id, source.id)
      buffer.encoder.x86_emit_setcc_r8(RawNe, destination.id)
    }
    AllTrue(lane) => {
      let raw_lane = raw_integer_lane(lane)
      let zero = @vcode.PhysicalReg(15, FpVector)
      buffer.encoder.x86_emit_xmm(Pxor, zero.id, zero.id)
      buffer.encoder.x86_emit_pcmpeq_xmm_xmm(raw_lane, zero.id, source.id)
      buffer.encoder.x86_emit_gpr(Xor, R32, destination.id, destination.id)
      buffer.encoder.x86_emit_xmm(Ptest, zero.id, zero.id)
      buffer.encoder.x86_emit_setcc_r8(RawEq, destination.id)
    }
  }
}

///|
fn emit_vector_bitmask(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match lane {
    I8x16 => buffer.encoder.x86_emit_pmovmskb_r32_xmm(destination.id, source.id)
    I32x4 => buffer.encoder.x86_emit_movmskps_r32_xmm(destination.id, source.id)
    I64x2 => buffer.encoder.x86_emit_movmskpd_r32_xmm(destination.id, source.id)
    I16x8 =>
      // Signed saturation from i16 to i8 preserves negativity for every 16-bit
      // value; packing with zero clears the high 8 byte sign bits automatically.
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_xmm(Pxor, 15, 15)
        buffer.encoder.x86_emit_vex_xmm(Packsswb, 15, source.id, 15)
        buffer.encoder.x86_emit_pmovmskb_r32_xmm(destination.id, 15)
      } else {
        emit_move(buffer, V128, PhysicalReg(15, FpVector), source)
        buffer.encoder.x86_emit_xmm(Pxor, 14, 14)
        buffer.encoder.x86_emit_xmm(Packsswb, 15, 14)
        buffer.encoder.x86_emit_pmovmskb_r32_xmm(destination.id, 15)
      }
    F32x4 | F64x2 => raise InvalidVectorInstruction
  }
}

///|
fn emit_vector_int_shift(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : @lowering.VectorIntShiftOp,
  source : @vcode.PhysicalReg,
  amount : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let raw_lane = raw_integer_lane(lane)
  let mask = match lane {
    I8x16 => 7
    I16x8 => 15
    I32x4 => 31
    I64x2 => 63
    _ => raise InvalidVectorInstruction
  }
  buffer.encoder.x86_emit_gpr(Mov, R32, 10, amount.id)
  buffer.encoder.x86_emit_and_r_imm8_sxb64(10, mask)
  buffer.encoder.x86_emit_movd_xmm_r32(15, 10)
  emit_move(buffer, V128, destination, source)
  match operation {
    Left =>
      if lane == I8x16 {
        let low = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, V128, low, source)
        buffer.encoder.x86_emit_xmm(Pxor, 15, 15)
        buffer.encoder.x86_emit_xmm(Punpcklbw, low.id, 15)
        buffer.encoder.x86_emit_xmm(Punpckhbw, destination.id, 15)
        buffer.encoder.x86_emit_movd_xmm_r32(15, 10)
        buffer.encoder.x86_emit_psll_xmm_xmm(H16, low.id, 15)
        buffer.encoder.x86_emit_psll_xmm_xmm(H16, destination.id, 15)
        emit_vector_constant(
          buffer,
          PhysicalReg(15, FpVector),
          0x00FF00FF00FF00FFUL,
          0x00FF00FF00FF00FFUL,
        )
        buffer.encoder.x86_emit_xmm(Pand, low.id, 15)
        buffer.encoder.x86_emit_xmm(Pand, destination.id, 15)
        buffer.encoder.x86_emit_xmm(Packuswb, low.id, destination.id)
        emit_move(buffer, V128, destination, low)
      } else {
        buffer.encoder.x86_emit_psll_xmm_xmm(raw_lane, destination.id, 15)
      }
    Right(Unsigned) =>
      if lane == I8x16 {
        let low = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, V128, low, source)
        buffer.encoder.x86_emit_xmm(Pxor, 15, 15)
        buffer.encoder.x86_emit_xmm(Punpcklbw, low.id, 15)
        buffer.encoder.x86_emit_xmm(Punpckhbw, destination.id, 15)
        buffer.encoder.x86_emit_movd_xmm_r32(15, 10)
        buffer.encoder.x86_emit_psrl_xmm_xmm(H16, low.id, 15)
        buffer.encoder.x86_emit_psrl_xmm_xmm(H16, destination.id, 15)
        buffer.encoder.x86_emit_xmm(Packuswb, low.id, destination.id)
        emit_move(buffer, V128, destination, low)
      } else {
        buffer.encoder.x86_emit_psrl_xmm_xmm(raw_lane, destination.id, 15)
      }
    Right(Signed) =>
      match lane {
        I8x16 => {
          let low = @vcode.PhysicalReg(14, FpVector)
          emit_move(buffer, V128, low, source)
          buffer.encoder.x86_emit_xmm(Punpcklbw, low.id, low.id)
          buffer.encoder.x86_emit_xmm(Punpckhbw, destination.id, destination.id)
          buffer.encoder.x86_emit_add_r_imm8(10, 8)
          buffer.encoder.x86_emit_movd_xmm_r32(15, 10)
          buffer.encoder.x86_emit_psra_xmm_xmm(H16, low.id, 15)
          buffer.encoder.x86_emit_psra_xmm_xmm(H16, destination.id, 15)
          buffer.encoder.x86_emit_xmm(Packsswb, low.id, destination.id)
          emit_move(buffer, V128, destination, low)
        }
        I16x8 | I32x4 =>
          buffer.encoder.x86_emit_psra_xmm_xmm(raw_lane, destination.id, 15)
        I64x2 => {
          let sign = @vcode.PhysicalReg(14, FpVector)
          emit_vector_constant(
            buffer, sign, 0x8000000000000000UL, 0x8000000000000000UL,
          )
          buffer.encoder.x86_emit_psrl_xmm_xmm(D64, sign.id, 15)
          buffer.encoder.x86_emit_psrl_xmm_xmm(D64, destination.id, 15)
          buffer.encoder.x86_emit_xmm(Pxor, destination.id, sign.id)
          buffer.encoder.x86_emit_psub_xmm_xmm(D64, destination.id, sign.id)
        }
        _ => raise InvalidVectorInstruction
      }
  }
}

///|
fn emit_vector_int_shift_immediate(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : @lowering.VectorIntShiftOp,
  amount : Int32,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let raw_lane = raw_integer_lane(lane)
  if amount == 0 {
    emit_move(buffer, V128, destination, source)
    return
  }
  match (lane, operation) {
    (I16x8, Left) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psll_xmm_imm8(
          H16,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psllw_xmm_imm8(destination.id, amount)
      }
    (I32x4, Left) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psll_xmm_imm8(
          S32,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_pslld_xmm_imm8(destination.id, amount)
      }
    (I64x2, Left) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psll_xmm_imm8(
          D64,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psllq_xmm_imm8(destination.id, amount)
      }
    (I16x8, Right(Unsigned)) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
          H16,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrlw_xmm_imm8(destination.id, amount)
      }
    (I32x4, Right(Unsigned)) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
          S32,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrld_xmm_imm8(destination.id, amount)
      }
    (I64x2, Right(Unsigned)) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
          D64,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrlq_xmm_imm8(destination.id, amount)
      }
    (I16x8, Right(Signed)) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psra_xmm_imm8(
          H16,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psraw_xmm_imm8(destination.id, amount)
      }
    (I32x4, Right(Signed)) =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psra_xmm_imm8(
          S32,
          destination.id,
          source.id,
          amount,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrad_xmm_imm8(destination.id, amount)
      }
    (I64x2, Right(Signed)) =>
      if amount == 63 {
        buffer.encoder.x86_emit_pshufd_xmm_xmm_imm8(
          destination.id,
          source.id,
          0xF5,
        )
        buffer.encoder.x86_emit_psrad_xmm_imm8(destination.id, 31)
      } else {
        let bias = 1UL << (63 - amount)
        let sign = @vcode.PhysicalReg(15, FpVector)
        if buffer.features.avx {
          buffer.record_avx()
          buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
            D64,
            destination.id,
            source.id,
            amount,
          )
          emit_vector_constant(buffer, sign, bias, bias)
          buffer.encoder.x86_emit_vex_xmm(
            Pxor,
            destination.id,
            destination.id,
            sign.id,
          )
          buffer.encoder.x86_emit_vex_psub_xmm(
            D64,
            destination.id,
            destination.id,
            sign.id,
          )
        } else {
          emit_move(buffer, V128, destination, source)
          buffer.encoder.x86_emit_psrlq_xmm_imm8(destination.id, amount)
          emit_vector_constant(buffer, sign, bias, bias)
          buffer.encoder.x86_emit_xmm(Pxor, destination.id, sign.id)
          buffer.encoder.x86_emit_psub_xmm_xmm(D64, destination.id, sign.id)
        }
      }
    (I8x16, Left) =>
      if amount == 1 {
        if buffer.features.avx {
          buffer.record_avx()
          buffer.encoder.x86_emit_vex_padd_xmm(
            B8,
            destination.id,
            source.id,
            source.id,
          )
        } else {
          emit_move(buffer, V128, destination, source)
          buffer.encoder.x86_emit_padd_xmm_xmm(
            B8,
            destination.id,
            destination.id,
          )
        }
      } else {
        let mask_byte = ((0xFF << amount) & 0xFF).to_uint64()
        let mask64 = mask_byte * 0x0101010101010101UL
        let mask_reg = @vcode.PhysicalReg(15, FpVector)
        if buffer.features.avx {
          buffer.record_avx()
          buffer.encoder.x86_emit_vex_psll_xmm_imm8(
            H16,
            destination.id,
            source.id,
            amount,
          )
          emit_vector_constant(buffer, mask_reg, mask64, mask64)
          buffer.encoder.x86_emit_vex_xmm(
            Pand,
            destination.id,
            destination.id,
            mask_reg.id,
          )
        } else {
          emit_move(buffer, V128, destination, source)
          buffer.encoder.x86_emit_psllw_xmm_imm8(destination.id, amount)
          emit_vector_constant(buffer, mask_reg, mask64, mask64)
          buffer.encoder.x86_emit_xmm(Pand, destination.id, mask_reg.id)
        }
      }
    (I8x16, Right(Unsigned)) => {
      let mask_byte = (0xFF >> amount).to_uint64()
      let mask64 = mask_byte * 0x0101010101010101UL
      let mask_reg = @vcode.PhysicalReg(15, FpVector)
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
          H16,
          destination.id,
          source.id,
          amount,
        )
        emit_vector_constant(buffer, mask_reg, mask64, mask64)
        buffer.encoder.x86_emit_vex_xmm(
          Pand,
          destination.id,
          destination.id,
          mask_reg.id,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrlw_xmm_imm8(destination.id, amount)
        emit_vector_constant(buffer, mask_reg, mask64, mask64)
        buffer.encoder.x86_emit_xmm(Pand, destination.id, mask_reg.id)
      }
    }
    (I8x16, Right(Signed)) => {
      let mask_byte = (0xFF >> amount).to_uint64()
      let mask64 = mask_byte * 0x0101010101010101UL
      let bias_byte = (1 << (7 - amount)).to_uint64()
      let bias64 = bias_byte * 0x0101010101010101UL
      let scratch = @vcode.PhysicalReg(15, FpVector)
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_psrl_xmm_imm8(
          H16,
          destination.id,
          source.id,
          amount,
        )
        emit_vector_constant(buffer, scratch, mask64, mask64)
        buffer.encoder.x86_emit_vex_xmm(
          Pand,
          destination.id,
          destination.id,
          scratch.id,
        )
        emit_vector_constant(buffer, scratch, bias64, bias64)
        buffer.encoder.x86_emit_vex_xmm(
          Pxor,
          destination.id,
          destination.id,
          scratch.id,
        )
        buffer.encoder.x86_emit_vex_psub_xmm(
          B8,
          destination.id,
          destination.id,
          scratch.id,
        )
      } else {
        emit_move(buffer, V128, destination, source)
        buffer.encoder.x86_emit_psrlw_xmm_imm8(destination.id, amount)
        emit_vector_constant(buffer, scratch, mask64, mask64)
        buffer.encoder.x86_emit_xmm(Pand, destination.id, scratch.id)
        emit_vector_constant(buffer, scratch, bias64, bias64)
        buffer.encoder.x86_emit_xmm(Pxor, destination.id, scratch.id)
        buffer.encoder.x86_emit_psub_xmm_xmm(B8, destination.id, scratch.id)
      }
    }
    _ => {
      ignore(raw_lane)
      raise InvalidVectorInstruction
    }
  }
}

///|
fn emit_vector_int_compare(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  comparison : @lowering.VectorIntComparison,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let raw_lane = raw_integer_lane(lane)
  if comparison == Equal || comparison == NotEqual {
    if buffer.features.avx {
      buffer.record_avx()
      buffer.encoder.x86_emit_vex_pcmpeq_xmm(
        raw_lane,
        destination.id,
        left.id,
        right.id,
      )
    } else {
      let source = prepare_xmm_commutative_two_operand(
        buffer, destination, left, right,
      )
      buffer.encoder.x86_emit_pcmpeq_xmm_xmm(
        raw_lane,
        destination.id,
        source.id,
      )
    }
    if comparison == NotEqual {
      let ones = @vcode.PhysicalReg(15, FpVector)
      buffer.encoder.x86_emit_xmm(Pcmpeqd, ones.id, ones.id)
      buffer.encoder.x86_emit_xmm(Pxor, destination.id, ones.id)
    }
    return
  }
  if lane == I64x2 {
    let left_source = if destination == left {
      let preserved = @vcode.PhysicalReg(14, FpVector)
      emit_move(buffer, V128, preserved, left)
      preserved
    } else {
      left
    }
    let right_source = if destination == right {
      if right == left {
        left_source
      } else {
        let preserved = @vcode.PhysicalReg(15, FpVector)
        emit_move(buffer, V128, preserved, right)
        preserved
      }
    } else {
      right
    }
    let condition : RawCondition = match comparison {
      Equal => RawEq
      NotEqual => RawNe
      LessThan(Signed) => RawLt
      LessThan(Unsigned) => RawLo
      LessOrEqual(Signed) => RawLe
      LessOrEqual(Unsigned) => RawLs
      GreaterThan(Signed) => RawGt
      GreaterThan(Unsigned) => RawHi
      GreaterOrEqual(Signed) => RawGe
      GreaterOrEqual(Unsigned) => RawHs
    }
    for index in 0..<2 {
      buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(10, left_source.id, index)
      buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(11, right_source.id, index)
      buffer.encoder.x86_emit_gpr(Cmp, R64, 10, 11)
      buffer.encoder.x86_emit_setcc_r8(condition, 10)
      buffer.encoder.x86_emit_movzx_r32_r8(10, 10)
      buffer.encoder.x86_emit_gpr_unary(Neg, R64, 10)
      if index == 0 {
        buffer.encoder.x86_emit_movq_xmm_r64(destination.id, 10)
      } else {
        buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(destination.id, 10, 1)
      }
    }
    return
  }
  let (first, second, signedness, invert) = match comparison {
    GreaterThan(signedness) => (left, right, signedness, false)
    LessThan(signedness) => (right, left, signedness, false)
    GreaterOrEqual(signedness) => (right, left, signedness, true)
    LessOrEqual(signedness) => (left, right, signedness, true)
    _ => raise InvalidVectorInstruction
  }
  if signedness == Signed {
    let source = prepare_xmm_two_operand(buffer, destination, first, second)
    buffer.encoder.x86_emit_pcmpgt_xmm_xmm(raw_lane, destination.id, source.id)
  } else {
    let mask = @vcode.PhysicalReg(14, FpVector)
    let second_copy = @vcode.PhysicalReg(15, FpVector)
    let pattern = match lane {
      I8x16 => 0x8080808080808080UL
      I16x8 => 0x8000800080008000UL
      I32x4 => 0x8000000080000000UL
      _ => 0UL
    }
    emit_vector_constant(buffer, mask, pattern, pattern)
    emit_move(buffer, V128, second_copy, second)
    emit_move(buffer, V128, destination, first)
    buffer.encoder.x86_emit_xmm(Pxor, destination.id, mask.id)
    buffer.encoder.x86_emit_xmm(Pxor, second_copy.id, mask.id)
    buffer.encoder.x86_emit_pcmpgt_xmm_xmm(
      raw_lane,
      destination.id,
      second_copy.id,
    )
  }
  if invert {
    let ones = @vcode.PhysicalReg(14, FpVector)
    buffer.encoder.x86_emit_xmm(Pcmpeqd, ones.id, ones.id)
    buffer.encoder.x86_emit_xmm(Pxor, destination.id, ones.id)
  }
}

///|
fn emit_vector_float_unary(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : @lowering.VectorFloatUnaryOp,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let f32 = lane == F32x4
  if !f32 && lane != F64x2 {
    raise InvalidVectorInstruction
  }
  match operation {
    Absolute | Negate => {
      emit_move(buffer, V128, destination, source)
      let mask = @vcode.PhysicalReg(14, FpVector)
      buffer.encoder.x86_emit_xmm(Pcmpeqd, mask.id, mask.id)
      if operation == Absolute {
        if f32 {
          buffer.encoder.x86_emit_psrld_xmm_imm8(mask.id, 1)
        } else {
          buffer.encoder.x86_emit_psrlq_xmm_imm8(mask.id, 1)
        }
        buffer.encoder.x86_emit_xmm(Pand, destination.id, mask.id)
      } else {
        if f32 {
          buffer.encoder.x86_emit_pslld_xmm_imm8(mask.id, 31)
        } else {
          buffer.encoder.x86_emit_psllq_xmm_imm8(mask.id, 63)
        }
        buffer.encoder.x86_emit_xmm(Pxor, destination.id, mask.id)
      }
    }
    SquareRoot =>
      if f32 {
        buffer.encoder.x86_emit_xmm(Sqrtps, destination.id, source.id)
      } else {
        buffer.encoder.x86_emit_xmm(Sqrtpd, destination.id, source.id)
      }
    Ceil | Floor | Truncate | Nearest => {
      let mode = match operation {
        Nearest => 0
        Floor => 1
        Ceil => 2
        Truncate => 3
        _ => 0
      }
      if f32 {
        buffer.encoder.x86_emit_roundps_xmm_xmm_imm8(
          destination.id,
          source.id,
          mode,
        )
      } else {
        buffer.encoder.x86_emit_roundpd_xmm_xmm_imm8(
          destination.id,
          source.id,
          mode,
        )
      }
    }
  }
}

///|
fn emit_vector_float_binary(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : @lowering.VectorFloatBinaryOp,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let f32 = lane == F32x4
  if !f32 && lane != F64x2 {
    raise InvalidVectorInstruction
  }
  if operation == Min || operation == Max {
    let first = @vcode.PhysicalReg(14, FpVector)
    let second = @vcode.PhysicalReg(15, FpVector)
    emit_move(buffer, V128, first, left)
    emit_move(buffer, V128, second, right)
    if operation == Min {
      if f32 {
        buffer.encoder.x86_emit_xmm(Minps, first.id, right.id)
        buffer.encoder.x86_emit_xmm(Minps, second.id, left.id)
      } else {
        buffer.encoder.x86_emit_xmm(Minpd, first.id, right.id)
        buffer.encoder.x86_emit_xmm(Minpd, second.id, left.id)
      }
      buffer.encoder.x86_emit_xmm(Por, first.id, second.id)
      if f32 {
        buffer.encoder.x86_emit_cmpps_xmm_xmm_imm8(second.id, first.id, 3)
      } else {
        buffer.encoder.x86_emit_cmppd_xmm_xmm_imm8(second.id, first.id, 3)
      }
      buffer.encoder.x86_emit_xmm(Por, first.id, second.id)
      if f32 {
        buffer.encoder.x86_emit_psrld_xmm_imm8(second.id, 10)
      } else {
        buffer.encoder.x86_emit_psrlq_xmm_imm8(second.id, 13)
      }
      buffer.encoder.x86_emit_xmm(Pandn, second.id, first.id)
      emit_move(buffer, V128, destination, second)
    } else {
      if f32 {
        buffer.encoder.x86_emit_xmm(Maxps, first.id, right.id)
        buffer.encoder.x86_emit_xmm(Maxps, second.id, left.id)
      } else {
        buffer.encoder.x86_emit_xmm(Maxpd, first.id, right.id)
        buffer.encoder.x86_emit_xmm(Maxpd, second.id, left.id)
      }
      buffer.encoder.x86_emit_xmm(Pxor, second.id, first.id)
      buffer.encoder.x86_emit_xmm(Por, first.id, second.id)
      if f32 {
        buffer.encoder.x86_emit_xmm(Subps, first.id, second.id)
      } else {
        buffer.encoder.x86_emit_xmm(Subpd, first.id, second.id)
      }
      emit_move(buffer, V128, second, first)
      if f32 {
        buffer.encoder.x86_emit_cmpps_xmm_xmm_imm8(second.id, second.id, 3)
        buffer.encoder.x86_emit_psrld_xmm_imm8(second.id, 10)
      } else {
        buffer.encoder.x86_emit_cmppd_xmm_xmm_imm8(second.id, second.id, 3)
        buffer.encoder.x86_emit_psrlq_xmm_imm8(second.id, 13)
      }
      buffer.encoder.x86_emit_xmm(Pandn, second.id, first.id)
      emit_move(buffer, V128, destination, second)
    }
    return
  }
  if operation == PseudoMin || operation == PseudoMax {
    let op : @encoding.VexXmmBinaryOp = match (f32, operation == PseudoMin) {
      (true, true) => Minps
      (true, false) => Maxps
      (false, true) => Minpd
      (false, false) => Maxpd
    }
    emit_xmm_binary(buffer, op, destination, right, left)
    return
  }
  let op : @encoding.VexXmmBinaryOp = match (f32, operation) {
    (true, Add) => Addps
    (false, Add) => Addpd
    (true, Sub) => Subps
    (false, Sub) => Subpd
    (true, Mul) => Mulps
    (false, Mul) => Mulpd
    (true, Div) => Divps
    (false, Div) => Divpd
    _ => raise InvalidVectorInstruction
  }
  emit_xmm_binary(buffer, op, destination, left, right)
}

///|
fn emit_vector_float_compare(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  comparison : @lowering.VectorFloatComparison,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let f32 = lane == F32x4
  if !f32 && lane != F64x2 {
    raise InvalidVectorInstruction
  }
  let (first, second, predicate) = match comparison {
    Equal => (left, right, 0)
    NotEqual => (left, right, 4)
    LessThan => (left, right, 1)
    LessOrEqual => (left, right, 2)
    GreaterThan => (right, left, 1)
    GreaterOrEqual => (right, left, 2)
  }
  let source = prepare_xmm_two_operand(buffer, destination, first, second)
  if f32 {
    buffer.encoder.x86_emit_cmpps_xmm_xmm_imm8(
      destination.id,
      source.id,
      predicate,
    )
  } else {
    buffer.encoder.x86_emit_cmppd_xmm_xmm_imm8(
      destination.id,
      source.id,
      predicate,
    )
  }
}

///|
fn emit_vector_float_ternary(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  operation : @lowering.FloatTernaryOp,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  addend : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let f64 = if lane == F64x2 {
    true
  } else if lane == F32x4 {
    false
  } else {
    raise InvalidVectorInstruction
  }
  if !(buffer.features.fma && buffer.features.avx) {
    raise UnsupportedCpuFeature(feature="fma")
  }
  let right_reg = if destination == right {
    let scratch = @vcode.PhysicalReg(14, FpVector)
    emit_move(buffer, V128, scratch, right)
    scratch
  } else {
    right
  }
  let addend_reg = if destination == addend {
    let scratch = @vcode.PhysicalReg(15, FpVector)
    emit_move(buffer, V128, scratch, addend)
    scratch
  } else {
    addend
  }
  emit_move(buffer, V128, destination, left)
  buffer.record_fma()
  buffer.x86_emit_fma213(
    scalar=false,
    f64~,
    operation,
    destination.id,
    right_reg.id,
    addend_reg.id,
  )
}

///|
fn emit_vector_relaxed_dot8_to16(
  buffer : CodeBuffer,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  emit_xmm_binary(buffer, Pmaddubsw, destination, right, left)
}

///|
fn emit_vector_relaxed_laneselect(
  buffer : CodeBuffer,
  lane : @lowering.VectorLane,
  when_true : @vcode.PhysicalReg,
  when_false : @vcode.PhysicalReg,
  mask : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if !buffer.features.avx {
    emit_vector_bitwise(
      buffer,
      BitSelect,
      when_true,
      when_false,
      mask,
      destination,
    )
    return
  }
  buffer.record_avx()
  // x86 variable blends select src1 when the mask MSB is 0 and src2 when 1,
  // whereas Wasm laneselect picks `when_true` when the mask MSB is 1.
  match lane {
    I8x16 | I16x8 =>
      buffer.encoder.x86_emit_vpblendvb_xmm(
        destination.id,
        when_false.id,
        when_true.id,
        mask.id,
      )
    I32x4 =>
      buffer.encoder.x86_emit_vblendvps_xmm(
        destination.id,
        when_false.id,
        when_true.id,
        mask.id,
      )
    I64x2 =>
      buffer.encoder.x86_emit_vblendvpd_xmm(
        destination.id,
        when_false.id,
        when_true.id,
        mask.id,
      )
    F32x4 | F64x2 => raise InvalidVectorInstruction
  }
}

///|
fn emit_vector_bitwise(
  buffer : CodeBuffer,
  operation : @lowering.VectorBitwiseOp,
  first : @vcode.PhysicalReg,
  second : @vcode.PhysicalReg,
  mask : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit {
  match operation {
    Not => {
      emit_move(buffer, V128, destination, first)
      let ones = @vcode.PhysicalReg(15, FpVector)
      buffer.encoder.x86_emit_xmm(Pcmpeqd, ones.id, ones.id)
      buffer.encoder.x86_emit_xmm(Pxor, destination.id, ones.id)
    }
    And | Or | Xor => {
      let op : @encoding.VexXmmBinaryOp = match operation {
        And => Pand
        Or => Por
        _ => Pxor
      }
      emit_xmm_commutative_binary(buffer, op, destination, first, second)
    }
    AndNot =>
      if buffer.features.avx {
        buffer.record_avx()
        buffer.encoder.x86_emit_vex_xmm(
          Pandn,
          destination.id,
          second.id,
          first.id,
        )
      } else {
        let scratch = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, V128, scratch, second)
        buffer.encoder.x86_emit_xmm(Pandn, scratch.id, first.id)
        emit_move(buffer, V128, destination, scratch)
      }
    BitSelect =>
      if buffer.features.avx {
        buffer.record_avx()
        let temp = @vcode.PhysicalReg(15, FpVector)
        buffer.encoder.x86_emit_vex_xmm(Pand, temp.id, first.id, mask.id)
        buffer.encoder.x86_emit_vex_xmm(
          Pandn,
          destination.id,
          mask.id,
          second.id,
        )
        buffer.encoder.x86_emit_vex_xmm(
          Por,
          destination.id,
          destination.id,
          temp.id,
        )
      } else {
        let second_copy = @vcode.PhysicalReg(15, FpVector)
        let mask_copy = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, V128, second_copy, second)
        emit_move(buffer, V128, mask_copy, mask)
        emit_move(buffer, V128, destination, first)
        buffer.encoder.x86_emit_xmm(Pxor, destination.id, second_copy.id)
        buffer.encoder.x86_emit_xmm(Pand, destination.id, mask_copy.id)
        buffer.encoder.x86_emit_xmm(Pxor, destination.id, second_copy.id)
      }
  }
}

///|
fn emit_xmm_commutative_binary(
  buffer : CodeBuffer,
  operation : @encoding.VexXmmBinaryOp,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> Unit {
  if buffer.features.avx {
    buffer.record_avx()
    buffer.encoder.x86_emit_vex_xmm(
      operation,
      destination.id,
      left.id,
      right.id,
    )
  } else {
    let source = prepare_xmm_commutative_two_operand(
      buffer, destination, left, right,
    )
    buffer.encoder.x86_emit_xmm(
      operation.to_legacy(),
      destination.id,
      source.id,
    )
  }
}

///|
fn prepare_xmm_commutative_two_operand(
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> @vcode.PhysicalReg {
  if destination == left {
    return right
  }
  if destination == right {
    return left
  }
  buffer.encoder.x86_emit_xmm(Movaps, destination.id, left.id)
  right
}

///|
fn emit_xmm_binary(
  buffer : CodeBuffer,
  operation : @encoding.VexXmmBinaryOp,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if buffer.features.avx {
    buffer.record_avx()
    buffer.encoder.x86_emit_vex_xmm(
      operation,
      destination.id,
      left.id,
      right.id,
    )
  } else {
    let source = prepare_xmm_two_operand(buffer, destination, left, right)
    buffer.encoder.x86_emit_xmm(
      operation.to_legacy(),
      destination.id,
      source.id,
    )
  }
}

///|
fn prepare_xmm_two_operand(
  buffer : CodeBuffer,
  destination : @vcode.PhysicalReg,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> @vcode.PhysicalReg raise X64EmitError {
  if destination == left {
    return right
  }
  if destination == right {
    let scratch = if left.id != 14 && right.id != 14 {
      @vcode.PhysicalReg(14, FpVector)
    } else if left.id != 15 && right.id != 15 {
      PhysicalReg(15, FpVector)
    } else {
      raise ScratchRegisterUnavailable
    }
    buffer.encoder.x86_emit_xmm(Movaps, scratch.id, right.id)
    buffer.encoder.x86_emit_xmm(Movaps, destination.id, left.id)
    return scratch
  }
  buffer.encoder.x86_emit_xmm(Movaps, destination.id, left.id)
  right
}

///|
fn materialize_scalar_mask(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  bits : UInt64,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if !(ty is (F32 | F64)) {
    raise InvalidFloatInstruction
  }
  let normalized = if ty == F32 { bits & 0xFFFFFFFFUL } else { bits }
  if normalized == 0UL {
    buffer.encoder.x86_emit_xmm(Xorps, destination.id, destination.id)
    return
  }
  if buffer.use_constant_pool {
    emit_pool_v128_load(buffer, destination, normalized, 0UL, allow_vex=false)
    return
  }
  let scratch = @vcode.PhysicalReg(10, Int)
  if ty == F32 {
    emit_constant(buffer, W32, scratch, normalized)
    buffer.encoder.x86_emit_movd_xmm_r32(destination.id, scratch.id)
  } else {
    emit_constant(buffer, W64, scratch, normalized)
    buffer.encoder.x86_emit_movq_xmm_r64(destination.id, scratch.id)
  }
}

///|
fn emit_float_unary(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  operation : X64FloatUnary,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match operation {
    SquareRoot =>
      if ty == F32 {
        buffer.encoder.x86_emit_xmm(Sqrtss, destination.id, source.id)
      } else if ty == F64 {
        buffer.encoder.x86_emit_xmm(Sqrtsd, destination.id, source.id)
      } else {
        raise InvalidFloatInstruction
      }
    Ceil | Floor | Truncate | Nearest => {
      let mode = match operation {
        Nearest => 0
        Floor => 1
        Ceil => 2
        Truncate => 3
        _ => 0
      }
      if ty == F32 {
        buffer.encoder.x86_emit_roundss_xmm_xmm_imm8(
          destination.id,
          source.id,
          mode,
        )
      } else if ty == F64 {
        buffer.encoder.x86_emit_roundsd_xmm_xmm_imm8(
          destination.id,
          source.id,
          mode,
        )
      } else {
        raise InvalidFloatInstruction
      }
    }
    Negate | Absolute => {
      emit_move(buffer, ty, destination, source)
      let mask = @vcode.PhysicalReg(
        if destination.id == 14 {
          15
        } else {
          14
        },
        FpVector,
      )
      let bits = match (ty, operation) {
        (F32, Negate) => 0x80000000UL
        (F64, Negate) => 0x8000000000000000UL
        (F32, Absolute) => 0x7FFFFFFFUL
        (F64, Absolute) => 0x7FFFFFFFFFFFFFFFUL
        _ => raise InvalidFloatInstruction
      }
      materialize_scalar_mask(buffer, ty, bits, mask)
      match (ty, operation) {
        (F32, Negate) =>
          buffer.encoder.x86_emit_xmm(Xorps, destination.id, mask.id)
        (F64, Negate) =>
          buffer.encoder.x86_emit_xmm(Xorpd, destination.id, mask.id)
        (F32, Absolute) =>
          buffer.encoder.x86_emit_xmm(Andps, destination.id, mask.id)
        (F64, Absolute) =>
          buffer.encoder.x86_emit_xmm(Andpd, destination.id, mask.id)
        _ => raise InvalidFloatInstruction
      }
    }
  }
}

///|
fn emit_scalar_min_max(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  minimum : Bool,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let scratch = @vcode.PhysicalReg(
    if destination.id == 14 {
      15
    } else {
      14
    },
    FpVector,
  )
  let left_reg = if destination == right {
    left
  } else if destination == left {
    buffer.encoder.x86_emit_xmm(Movaps, scratch.id, left.id)
    buffer.encoder.x86_emit_xmm(Movaps, destination.id, right.id)
    scratch
  } else {
    buffer.encoder.x86_emit_xmm(Movaps, destination.id, right.id)
    left
  }
  if ty == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, destination.id, left_reg.id)
  } else if ty == F64 {
    buffer.encoder.x86_emit_xmm(Ucomisd, destination.id, left_reg.id)
  } else {
    raise InvalidFloatInstruction
  }
  let do_native = buffer.emit_local_jcc_rel8(RawNe)
  let propagate_nan = buffer.emit_local_jcc_rel8(RawPs)
  match (ty, minimum) {
    (F32, true) =>
      buffer.encoder.x86_emit_xmm(Orps, destination.id, left_reg.id)
    (F32, false) =>
      buffer.encoder.x86_emit_xmm(Andps, destination.id, left_reg.id)
    (F64, true) =>
      buffer.encoder.x86_emit_xmm(Orpd, destination.id, left_reg.id)
    (F64, false) =>
      buffer.encoder.x86_emit_xmm(Andpd, destination.id, left_reg.id)
    _ => raise InvalidFloatInstruction
  }
  let ordered_done = buffer.emit_local_jmp_rel8()
  buffer.patch_local_rel8(propagate_nan, buffer.position())
  if ty == F32 {
    buffer.encoder.x86_emit_xmm(Addss, destination.id, left_reg.id)
  } else {
    buffer.encoder.x86_emit_xmm(Addsd, destination.id, left_reg.id)
  }
  let nan_done = buffer.emit_local_jmp_rel8()
  buffer.patch_local_rel8(do_native, buffer.position())
  match (ty, minimum) {
    (F32, true) =>
      buffer.encoder.x86_emit_xmm(Minss, destination.id, left_reg.id)
    (F32, false) =>
      buffer.encoder.x86_emit_xmm(Maxss, destination.id, left_reg.id)
    (F64, true) =>
      buffer.encoder.x86_emit_xmm(Minsd, destination.id, left_reg.id)
    (F64, false) =>
      buffer.encoder.x86_emit_xmm(Maxsd, destination.id, left_reg.id)
    _ => raise InvalidFloatInstruction
  }
  buffer.patch_local_rel8(ordered_done, buffer.position())
  buffer.patch_local_rel8(nan_done, buffer.position())
}

///|
fn emit_float_binary(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  operation : X64FloatBinary,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if operation == Min || operation == Max {
    emit_scalar_min_max(buffer, ty, operation == Min, left, right, destination)
    return
  }
  let op : @encoding.VexXmmBinaryOp = match (ty, operation) {
    (F32, Add) => Addss
    (F64, Add) => Addsd
    (F32, Sub) => Subss
    (F64, Sub) => Subsd
    (F32, Mul) => Mulss
    (F64, Mul) => Mulsd
    (F32, Div) => Divss
    (F64, Div) => Divsd
    _ => raise InvalidFloatInstruction
  }
  emit_xmm_binary(buffer, op, destination, left, right)
}

///|
fn emit_float_copy_sign(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  magnitude : @vcode.PhysicalReg,
  sign : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if !(ty is (F32 | F64)) {
    raise InvalidFloatInstruction
  }
  if magnitude == sign {
    emit_move(buffer, ty, destination, magnitude)
    return
  }
  let sign_bits = if ty == F32 { 0x80000000UL } else { 0x8000000000000000UL }
  let and_op : @encoding.XmmRegisterOp = if ty == F32 { Andps } else { Andpd }
  let andn_op : @encoding.XmmRegisterOp = if ty == F32 {
    Andnps
  } else {
    Andnpd
  }
  let or_op : @encoding.XmmRegisterOp = if ty == F32 { Orps } else { Orpd }
  let mask = @vcode.PhysicalReg(15, FpVector)
  materialize_scalar_mask(buffer, ty, sign_bits, mask)
  if destination == sign {
    buffer.encoder.x86_emit_xmm(and_op, destination.id, mask.id)
    buffer.encoder.x86_emit_xmm(andn_op, mask.id, magnitude.id)
    buffer.encoder.x86_emit_xmm(or_op, destination.id, mask.id)
    return
  }
  if destination != magnitude {
    emit_move(buffer, V128, destination, mask)
    buffer.encoder.x86_emit_xmm(andn_op, destination.id, magnitude.id)
    buffer.encoder.x86_emit_xmm(and_op, mask.id, sign.id)
    buffer.encoder.x86_emit_xmm(or_op, destination.id, mask.id)
    return
  }
  let sign_part = @vcode.PhysicalReg(14, FpVector)
  if sign == sign_part {
    buffer.encoder.x86_emit_xmm(and_op, sign_part.id, mask.id)
  } else {
    emit_move(buffer, V128, sign_part, mask)
    buffer.encoder.x86_emit_xmm(and_op, sign_part.id, sign.id)
  }
  buffer.encoder.x86_emit_xmm(andn_op, mask.id, destination.id)
  emit_move(buffer, V128, destination, mask)
  buffer.encoder.x86_emit_xmm(or_op, destination.id, sign_part.id)
}

///|
fn emit_float_compare(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  condition : X64FloatCondition,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let swapped = condition == LessThan || condition == LessOrEqual
  let first = if swapped { right } else { left }
  let second = if swapped { left } else { right }
  let result = destination.id
  let scratch = 10
  buffer.encoder.x86_emit_gpr(Xor, R32, result, result)
  if condition is (Equal | NotEqual) {
    buffer.encoder.x86_emit_gpr(Xor, R32, scratch, scratch)
  }
  if ty == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, first.id, second.id)
  } else if ty == F64 {
    buffer.encoder.x86_emit_xmm(Ucomisd, first.id, second.id)
  } else {
    raise InvalidFloatInstruction
  }
  match condition {
    Equal => {
      buffer.encoder.x86_emit_setcc_r8(RawEq, result)
      buffer.encoder.x86_emit_setcc_r8(RawPc, scratch)
      buffer.encoder.x86_emit_gpr(And, R32, result, scratch)
    }
    NotEqual => {
      buffer.encoder.x86_emit_setcc_r8(RawNe, result)
      buffer.encoder.x86_emit_setcc_r8(RawPs, scratch)
      buffer.encoder.x86_emit_gpr(Or, R32, result, scratch)
    }
    LessThan | GreaterThan => buffer.encoder.x86_emit_setcc_r8(RawHi, result)
    LessOrEqual | GreaterOrEqual =>
      buffer.encoder.x86_emit_setcc_r8(RawHs, result)
    Ordered => buffer.encoder.x86_emit_setcc_r8(RawPc, result)
    Unordered => buffer.encoder.x86_emit_setcc_r8(RawPs, result)
  }
}

///|
fn emit_float_trap(
  buffer : CodeBuffer,
  ty : @native.ValueType,
  condition : X64FloatTrapCondition,
  left : @vcode.PhysicalReg,
  right : @vcode.PhysicalReg,
) -> Int32 raise X64EmitError {
  let second = if condition == Unordered { left } else { right }
  if ty == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, left.id, second.id)
  } else if ty == F64 {
    buffer.encoder.x86_emit_xmm(Ucomisd, left.id, second.id)
  } else {
    raise InvalidFloatInstruction
  }
  let trap_condition : RawCondition = match condition {
    Unordered => RawPs
    LessThan => RawLo
    LessOrEqual => RawLs
    GreaterOrEqual => RawHs
  }
  let skip = buffer.emit_local_jcc_rel8(
    match trap_condition {
      RawPs => RawPc
      RawLo => RawHs
      RawLs => RawHi
      RawHs => RawLo
      _ => RawAl
    },
  )
  let trap_offset = buffer.position()
  let payload = if condition == Unordered {
    X64_INVALID_CONVERSION_BRK
  } else {
    X64_INTEGER_OVERFLOW_BRK
  }
  buffer.emit_trap(payload.reinterpret_as_int())
  buffer.patch_local_rel8(skip, buffer.position())
  trap_offset
}

///|
fn emit_unchecked_float_to_int(
  buffer : CodeBuffer,
  float : @native.FloatType,
  integer : @native.IntegerType,
  signedness : @native.Signedness,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  if signedness == Signed {
    match (float, integer) {
      (F32, I32) =>
        buffer.encoder.x86_emit_cvttss2si_r32_xmm(destination.id, source.id)
      (F32, I64) =>
        buffer.encoder.x86_emit_cvttss2si_r64_xmm(destination.id, source.id)
      (F64, I32) =>
        buffer.encoder.x86_emit_cvttsd2si_r32_xmm(destination.id, source.id)
      (F64, I64) =>
        buffer.encoder.x86_emit_cvttsd2si_r64_xmm(destination.id, source.id)
    }
  } else if integer == I32 {
    if float == F32 {
      buffer.encoder.x86_emit_cvttss2si_r64_xmm(destination.id, source.id)
    } else {
      buffer.encoder.x86_emit_cvttsd2si_r64_xmm(destination.id, source.id)
    }
  } else {
    let scalar_type : @native.ValueType = if float == F32 { F32 } else { F64 }
    let threshold = @vcode.PhysicalReg(15, FpVector)
    let adjusted = @vcode.PhysicalReg(14, FpVector)
    materialize_scalar_mask(
      buffer,
      scalar_type,
      if float == F32 {
        0x5F000000UL
      } else {
        0x43E0000000000000UL
      },
      threshold,
    )
    if float == F32 {
      buffer.encoder.x86_emit_xmm(Ucomiss, source.id, threshold.id)
    } else {
      buffer.encoder.x86_emit_xmm(Ucomisd, source.id, threshold.id)
    }
    let below = buffer.emit_local_jcc_rel8(RawLo)
    emit_move(buffer, scalar_type, adjusted, source)
    if float == F32 {
      buffer.encoder.x86_emit_xmm(Subss, adjusted.id, threshold.id)
      buffer.encoder.x86_emit_cvttss2si_r64_xmm(destination.id, adjusted.id)
    } else {
      buffer.encoder.x86_emit_xmm(Subsd, adjusted.id, threshold.id)
      buffer.encoder.x86_emit_cvttsd2si_r64_xmm(destination.id, adjusted.id)
    }
    emit_constant(buffer, W64, PhysicalReg(10, Int), 0x8000000000000000UL)
    buffer.encoder.x86_emit_gpr(Or, R64, destination.id, 10)
    let done = buffer.emit_local_jmp_rel8()
    buffer.patch_local_rel8(below, buffer.position())
    if float == F32 {
      buffer.encoder.x86_emit_cvttss2si_r64_xmm(destination.id, source.id)
    } else {
      buffer.encoder.x86_emit_cvttsd2si_r64_xmm(destination.id, source.id)
    }
    buffer.patch_local_rel8(done, buffer.position())
  }
}

///|
fn emit_saturating_float_to_int(
  buffer : CodeBuffer,
  float : @native.FloatType,
  integer : @native.IntegerType,
  signedness : @native.Signedness,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  let scalar_type : @native.ValueType = if float == F32 { F32 } else { F64 }
  let width : GprWidth = if integer == I32 { W32 } else { W64 }
  let (lower_bits, upper_bits, minimum, maximum) = match
    (float, integer, signedness) {
    (F32, I32, Signed) =>
      (0xCF000000UL, 0x4F000000UL, 0x80000000UL, 0x7FFFFFFFUL)
    (F32, I32, Unsigned) => (0UL, 0x4F800000UL, 0UL, 0xFFFFFFFFUL)
    (F32, I64, Signed) =>
      (0xDF000000UL, 0x5F000000UL, 0x8000000000000000UL, 0x7FFFFFFFFFFFFFFFUL)
    (F32, I64, Unsigned) => (0UL, 0x5F800000UL, 0UL, 0xFFFFFFFFFFFFFFFFUL)
    (F64, I32, Signed) =>
      (0xC1E0000000000000UL, 0x41E0000000000000UL, 0x80000000UL, 0x7FFFFFFFUL)
    (F64, I32, Unsigned) => (0UL, 0x41F0000000000000UL, 0UL, 0xFFFFFFFFUL)
    (F64, I64, Signed) =>
      (
        0xC3E0000000000000UL, 0x43E0000000000000UL, 0x8000000000000000UL, 0x7FFFFFFFFFFFFFFFUL,
      )
    (F64, I64, Unsigned) =>
      (0UL, 0x43F0000000000000UL, 0UL, 0xFFFFFFFFFFFFFFFFUL)
  }
  if float == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, source.id, source.id)
  } else {
    buffer.encoder.x86_emit_xmm(Ucomisd, source.id, source.id)
  }
  let nan = buffer.emit_local_jcc(RawPs)
  let threshold = @vcode.PhysicalReg(15, FpVector)
  materialize_scalar_mask(buffer, scalar_type, lower_bits, threshold)
  if float == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, source.id, threshold.id)
  } else {
    buffer.encoder.x86_emit_xmm(Ucomisd, source.id, threshold.id)
  }
  let below = buffer.emit_local_jcc(
    if signedness == Signed {
      RawLo
    } else {
      RawLs
    },
  )
  materialize_scalar_mask(buffer, scalar_type, upper_bits, threshold)
  if float == F32 {
    buffer.encoder.x86_emit_xmm(Ucomiss, source.id, threshold.id)
  } else {
    buffer.encoder.x86_emit_xmm(Ucomisd, source.id, threshold.id)
  }
  let above = buffer.emit_local_jcc(RawHs)
  emit_unchecked_float_to_int(
    buffer, float, integer, signedness, source, destination,
  )
  let normal_done = buffer.emit_local_jmp()
  let zero_label = buffer.position()
  buffer.patch_local_rel32(nan, zero_label)
  if signedness == Unsigned {
    buffer.patch_local_rel32(below, zero_label)
  }
  emit_constant(buffer, width, destination, 0UL)
  let zero_done = buffer.emit_local_jmp()
  let mut minimum_done : Int32? = None
  if signedness == Signed {
    buffer.patch_local_rel32(below, buffer.position())
    emit_constant(buffer, width, destination, minimum)
    minimum_done = Some(buffer.emit_local_jmp())
  }
  buffer.patch_local_rel32(above, buffer.position())
  emit_constant(buffer, width, destination, maximum)
  let done = buffer.position()
  buffer.patch_local_rel32(normal_done, done)
  buffer.patch_local_rel32(zero_done, done)
  if minimum_done is Some(branch) {
    buffer.patch_local_rel32(branch, done)
  }
}

///|
fn emit_conversion(
  buffer : CodeBuffer,
  conversion : X64Conversion,
  source : @vcode.PhysicalReg,
  destination : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  match conversion {
    WrapI64ToI32 => emit_move(buffer, I32, destination, source)
    ZeroExtendKnownI32 => emit_move(buffer, I32, destination, source)
    ExtendI32ToI64(Unsigned) =>
      buffer.encoder.x86_emit_gpr(Mov, R32, destination.id, source.id)
    ExtendI32ToI64(Signed) =>
      buffer.encoder.x86_emit_movsxd_r64_r32(destination.id, source.id)
    SignExtend(integer, width) =>
      match (integer, width) {
        (I32, W8) =>
          buffer.encoder.x86_emit_movsx_r32_r8(destination.id, source.id)
        (I32, W16) =>
          buffer.encoder.x86_emit_movsx_r32_r16(destination.id, source.id)
        (I64, W8) =>
          buffer.encoder.x86_emit_movsx_r64_r8(destination.id, source.id)
        (I64, W16) =>
          buffer.encoder.x86_emit_movsx_r64_r16(destination.id, source.id)
        (I64, W32) =>
          buffer.encoder.x86_emit_movsxd_r64_r32(destination.id, source.id)
        _ => raise InvalidConversionInstruction
      }
    DemoteF64ToF32 =>
      buffer.encoder.x86_emit_xmm(Cvtsd2ss, destination.id, source.id)
    PromoteF32ToF64 =>
      buffer.encoder.x86_emit_xmm(Cvtss2sd, destination.id, source.id)
    Bitcast(from, to) =>
      match (from, to) {
        (I32, F32) =>
          buffer.encoder.x86_emit_movd_xmm_r32(destination.id, source.id)
        (F32, I32) =>
          buffer.encoder.x86_emit_movd_r32_xmm(destination.id, source.id)
        (I64 | Ptr64, F64) =>
          buffer.encoder.x86_emit_movq_xmm_r64(destination.id, source.id)
        (F64, I64 | Ptr64) =>
          buffer.encoder.x86_emit_movq_r64_xmm(destination.id, source.id)
        _ =>
          if @vcode.reg_class_for_value_type(from) ==
            @vcode.reg_class_for_value_type(to) {
            emit_move(buffer, to, destination, source)
          } else {
            raise InvalidConversionInstruction
          }
      }
    IntToFloat(integer, float, signedness) =>
      match (integer, float, signedness) {
        (I32, F32, Signed) =>
          buffer.encoder.x86_emit_cvtsi2ss_xmm_r32(destination.id, source.id)
        (I32, F64, Signed) =>
          buffer.encoder.x86_emit_cvtsi2sd_xmm_r32(destination.id, source.id)
        (I64, F32, Signed) =>
          buffer.encoder.x86_emit_cvtsi2ss_xmm_r64(destination.id, source.id)
        (I64, F64, Signed) =>
          buffer.encoder.x86_emit_cvtsi2sd_xmm_r64(destination.id, source.id)
        (I32, F32, Unsigned) => {
          let zero_extended = @vcode.PhysicalReg(10, Int)
          buffer.encoder.x86_emit_gpr(Mov, R32, zero_extended.id, source.id)
          buffer.encoder.x86_emit_cvtsi2ss_xmm_r64(
            destination.id,
            zero_extended.id,
          )
        }
        (I32, F64, Unsigned) => {
          let zero_extended = @vcode.PhysicalReg(10, Int)
          buffer.encoder.x86_emit_gpr(Mov, R32, zero_extended.id, source.id)
          buffer.encoder.x86_emit_cvtsi2sd_xmm_r64(
            destination.id,
            zero_extended.id,
          )
        }
        (I64, F32 | F64, Unsigned) => {
          buffer.encoder.x86_emit_gpr(Test, R64, source.id, source.id)
          let nonnegative = buffer.emit_local_jcc_rel8(RawPl)
          let first = @vcode.PhysicalReg(10, Int)
          let second = @vcode.PhysicalReg(11, Int)
          buffer.encoder.x86_emit_gpr(Mov, R64, first.id, source.id)
          buffer.encoder.x86_emit_gpr_shift_imm8(Shr, R64, first.id, 1)
          buffer.encoder.x86_emit_gpr(Mov, R64, second.id, source.id)
          buffer.encoder.x86_emit_and_r_imm8_sxb64(second.id, 1)
          buffer.encoder.x86_emit_gpr(Or, R64, second.id, first.id)
          if float == F32 {
            buffer.encoder.x86_emit_cvtsi2ss_xmm_r64(destination.id, second.id)
            buffer.encoder.x86_emit_xmm(Addss, destination.id, destination.id)
          } else {
            buffer.encoder.x86_emit_cvtsi2sd_xmm_r64(destination.id, second.id)
            buffer.encoder.x86_emit_xmm(Addsd, destination.id, destination.id)
          }
          let done = buffer.emit_local_jmp_rel8()
          buffer.patch_local_rel8(nonnegative, buffer.position())
          if float == F32 {
            buffer.encoder.x86_emit_cvtsi2ss_xmm_r64(destination.id, source.id)
          } else {
            buffer.encoder.x86_emit_cvtsi2sd_xmm_r64(destination.id, source.id)
          }
          buffer.patch_local_rel8(done, buffer.position())
        }
      }
    FloatToInt(float, integer, signedness) =>
      emit_unchecked_float_to_int(
        buffer, float, integer, signedness, source, destination,
      )
    FloatToIntSaturating(float, integer, signedness) =>
      emit_saturating_float_to_int(
        buffer, float, integer, signedness, source, destination,
      )
  }
}

///|
fn emit_register_save_or_restore(
  buffer : CodeBuffer,
  load : Bool,
  reg : @vcode.PhysicalReg,
  offset : Int32,
) -> Unit raise X64EmitError {
  match reg.class {
    Int => emit_stack_access(buffer, load, I64, reg, offset)
    Float | Vector | FpVector =>
      emit_stack_access(buffer, load, V128, reg, offset)
  }
}

///|
fn emit_prologue(
  buffer : CodeBuffer,
  frame : X64Frame,
  unwind : Array[@code_object.UnwindDirective],
) -> Unit raise X64EmitError {
  if frame.has_setup_area {
    buffer.encoder.x86_emit_push_r64(5)
    unwind.push(UnwindDirective(buffer.position(), StackAlloc(size=8)))
    unwind.push(
      UnwindDirective(buffer.position(), SaveRegister(Int, 5, cfa_offset=-16)),
    )
    buffer.encoder.x86_emit_gpr(Mov, R64, 5, 4)
    unwind.push(
      UnwindDirective(buffer.position(), SetFramePointer(Int, 5, cfa_offset=16)),
    )
  }
  emit_sp_adjust(buffer, true, frame.allocation_size(), unwind~)
  for (reg, offset) in frame.saved_registers() {
    emit_register_save_or_restore(buffer, false, reg, offset)
    let bank : @code_object.RegisterBank = match reg.class {
      Int => Int
      Float | Vector | FpVector => FpVector
    }
    unwind.push(
      UnwindDirective(
        buffer.position(),
        SaveRegister(
          bank,
          reg.id,
          cfa_offset=offset - frame.allocation_size() - 16,
        ),
      ),
    )
  }
}

///|
fn emit_epilogue(
  buffer : CodeBuffer,
  frame : X64Frame,
  record_offset : Int32,
) -> Unit raise X64EmitError {
  let saved = frame.saved_registers()
  for reverse_index in 0..<saved.length() {
    let (reg, offset) = saved[saved.length() - reverse_index - 1]
    emit_register_save_or_restore(buffer, true, reg, offset)
  }
  emit_sp_adjust(buffer, false, record_offset)
  if frame.has_setup_area {
    buffer.encoder.x86_emit_pop_r64(5)
  }
}

///|
fn[Inst] emit_edits_at(
  buffer : CodeBuffer,
  function : @vcode.Function[Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  instruction : @vcode.Instruction,
  placement : @vcode.PointPlacement,
) -> Unit raise X64EmitError {
  if allocation.edits_at(instruction, placement).is_empty() {
    return
  }
  let resolved = @vcode.plan_parallel_moves(
    @vcode.allocation_edit_moves(function, allocation, instruction, placement),
    int_transfer_scratch(),
    fp_transfer_scratch(),
  ) catch {
    error => raise InvalidParallelMove(cause=error)
  }
  emit_resolved_moves(buffer, frame, resolved)
}

///|
fn emit_call_arguments(
  buffer : CodeBuffer,
  allocation : @vcode.Allocation,
  frame : X64Frame,
  instruction : @vcode.Instruction,
  inst : X64Inst,
  stack_base~ : Int32 = 0,
) -> Unit raise X64EmitError {
  guard (instruction_call_plan(inst, allocation, instruction, stack_base~) catch {
      error => raise InvalidCallTransfer(cause=error)
    })
    is Some(plan) else {
    return
  }
  @vcode.emit_call_stack_transfers(
    plan,
    buffer,
    frame,
    X64Frame::slot_offset,
    emit_stack_access,
  )
  emit_resolved_moves(buffer, frame, plan.register_moves)
}

///|
/// Move the frame record before stack arguments can overwrite it. The
/// transfer scratch is reserved and has no live value between transfers.
fn prepare_tail_call(
  buffer : CodeBuffer,
  frame : X64Frame,
  stack_size : Int32,
) -> (Int32, Int32) raise X64EmitError {
  let (offset, stack_base) = frame.tail_call_offsets(stack_size)
  if offset != frame.allocation_size() {
    let scratch = fp_transfer_scratch()
    emit_stack_access(buffer, true, V128, scratch, frame.allocation_size())
    emit_stack_access(buffer, false, V128, scratch, offset)
  }
  (offset, stack_base)
}

///|
fn is_incoming_call_result(instruction : X64Inst) -> Bool {
  match instruction {
    IncomingCallResult(_, _) | IncomingCallAreaResult(_, _) => true
    _ => false
  }
}

///|
fn is_function_input(instruction : X64Inst) -> Bool {
  match instruction {
    IncomingReg(_, _) | IncomingStack(_, _) | IncomingResultArea(_) => true
    _ => false
  }
}

///|
fn incoming_call_result(
  instruction : X64Inst,
) -> (@native.ValueType, CallArgumentLocation, Int32)? {
  match instruction {
    IncomingCallResult(ty, source) => Some((ty, CallRegister(source), 0))
    IncomingCallAreaResult(ty, offset) => Some((ty, CallStack(offset), 0))
    _ => None
  }
}

///|
fn function_input(
  instruction : X64Inst,
) -> (@native.ValueType, CallArgumentLocation, Int32)? {
  match instruction {
    IncomingReg(ty, source) => Some((ty, CallRegister(source), 1))
    IncomingStack(ty, offset) => Some((ty, CallStack(offset), 0))
    IncomingResultArea(source) => Some((Ptr64, CallRegister(source), 0))
    _ => None
  }
}

///|
fn value_home(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  instruction : @vcode.Instruction,
  operand_index : Int32,
) -> @vcode.Location {
  let value = function
    .instruction_operand_at(instruction, operand_index)
    .unwrap().value
  allocation.value_location(value).unwrap()
}

///|
fn emit_incoming_values(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  body : ArrayView[@vcode.Instruction],
  current_index : Int32,
  describe : (X64Inst) -> (@native.ValueType, CallArgumentLocation, Int32)?,
  stack_base : Int32?,
  stack_scratch : (@native.ValueType) -> @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  @vcode.emit_incoming_values(
    function,
    allocation,
    body,
    current_index,
    describe,
    buffer,
    frame,
    stack_base,
    X64Frame::slot_offset,
    stack_scratch,
    int_transfer_scratch(),
    fp_transfer_scratch(),
    emit_resolved_moves,
    emit_stack_access,
    error => InvalidParallelMove(cause=error),
    MissingResultArea,
  )
}

///|
fn is_function_output(instruction : X64Inst) -> Bool {
  match instruction {
    OutgoingReg(_, _) | OutgoingAreaResult(_, _) => true
    _ => false
  }
}

///|
fn is_abi_materialization(instruction : X64Inst) -> Bool {
  is_function_input(instruction) ||
  is_incoming_call_result(instruction) ||
  is_function_output(instruction)
}

///|
fn emit_function_outputs(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  body : ArrayView[@vcode.Instruction],
  current_index : Int32,
) -> Unit raise X64EmitError {
  if current_index > 0 &&
    is_function_output(function.instruction(body[current_index - 1]).unwrap()) {
    return
  }
  let register_moves : Array[@vcode.ParallelMove] = []
  let area_results : Array[(@vcode.Instruction, @native.ValueType, Int32)] = []
  let mut index = current_index
  while index < body.length() {
    let output_instruction = body[index]
    match function.instruction(output_instruction).unwrap() {
      OutgoingReg(ty, destination) =>
        register_moves.push(
          ParallelMove(
            ty,
            value_home(function, allocation, output_instruction, 0),
            Register(destination),
          ),
        )
      OutgoingAreaResult(ty, offset) =>
        area_results.push((output_instruction, ty, offset))
      _ => break
    }
    index += 1
  }
  for (output_instruction, ty, offset) in area_results {
    let address = match
      value_home(function, allocation, output_instruction, 0) {
      Register(address) => address
      Stack(slot) => {
        let scratch = @vcode.PhysicalReg(10, Int)
        emit_stack_access(
          buffer,
          true,
          Ptr64,
          scratch,
          frame.slot_offset(slot).unwrap(),
        )
        scratch
      }
    }
    let value = match value_home(function, allocation, output_instruction, 1) {
      Register(value) => value
      Stack(slot) => {
        let scratch_id = if @vcode.reg_class_for_value_type(ty) == Int {
          11
        } else {
          14
        }
        let scratch = @vcode.PhysicalReg(
          scratch_id,
          @vcode.reg_class_for_value_type(ty),
        )
        emit_stack_access(
          buffer,
          true,
          ty,
          scratch,
          frame.slot_offset(slot).unwrap(),
        )
        scratch
      }
    }
    emit_result_area_access(buffer, false, ty, address~, value~, offset)
  }
  let resolved = @vcode.plan_parallel_moves(
    register_moves,
    int_transfer_scratch(),
    fp_transfer_scratch(),
  ) catch {
    error => raise InvalidParallelMove(cause=error)
  }
  emit_resolved_moves(buffer, frame, resolved)
}

///|
/// Share the function and allocation across the pass. The register
/// accessor captures just this value, with no per-instruction environment.
#valtype
priv struct InstructionOperands {
  inputs : (@vcode.Function[X64Inst], @vcode.Allocation)
  instruction_index : Int32
}

///|
fn InstructionOperands::register(
  self : InstructionOperands,
  index : Int32,
) -> @vcode.PhysicalReg raise X64EmitError {
  let (function, allocation) = self.inputs
  let location = allocation
    .allocated_operand_location_at(self.instruction_index, index)
    .unwrap()
  if location.is_register() {
    location.register_unchecked()
  } else {
    let instruction = function.instruction_at(self.instruction_index).unwrap()
    raise UnexpectedStackOperand(instruction~, operand=index)
  }
}

///|
fn emit_instruction(
  buffer : CodeBuffer,
  inputs : (@vcode.Function[X64Inst], @vcode.Allocation),
  frame : X64Frame,
  block : @vcode.Block,
  body : ArrayView[@vcode.Instruction],
  body_index : Int32,
  instruction : @vcode.Instruction,
  next_block : @vcode.Block?,
) -> Int32 raise X64EmitError {
  let (function, allocation) = inputs
  let instruction_index = function.instruction_index(instruction).unwrap()
  let operands : InstructionOperands = { inputs, instruction_index, }
  let reg = index => operands.register(index)
  let mut metadata_offset = buffer.position()
  let inst = function.instruction(instruction).unwrap()
  match inst {
    IncomingReg(_, _) | IncomingStack(_, _) | IncomingResultArea(_) =>
      emit_incoming_values(
        buffer,
        function,
        allocation,
        frame,
        body,
        body_index,
        function_input,
        Some(frame.frame_size() + 8),
        ty => {
          PhysicalReg(
            if @vcode.reg_class_for_value_type(ty) == Int {
              10
            } else {
              14
            },
            @vcode.reg_class_for_value_type(ty),
          )
        },
      )
    IncomingCallResult(_, _) | IncomingCallAreaResult(_, _) =>
      emit_incoming_values(
        buffer,
        function,
        allocation,
        frame,
        body,
        body_index,
        incoming_call_result,
        frame.result_area_offset(),
        ty => {
          if @vcode.reg_class_for_value_type(ty) == Int {
            int_transfer_scratch()
          } else {
            fp_transfer_scratch()
          }
        },
      )
    OutgoingReg(_, _) | OutgoingAreaResult(_, _) =>
      emit_function_outputs(
        buffer, function, allocation, frame, body, body_index,
      )
    KeepAlive(_) => ()
    LoadConstant(width, bits) => emit_constant(buffer, width, reg(0), bits)
    LoadVectorConstant(low, high) =>
      emit_vector_constant(buffer, reg(0), low, high)
    LoadNull(_) => emit_constant(buffer, W64, reg(0), 0UL)
    LoadAddress(address) => {
      let target : @code_object.RelocationTarget = match address {
        Code(symbol) => Code(symbol)
        External(symbol) => External(symbol)
        Data(symbol) => Data(symbol)
      }
      let immediate_offset = buffer.position() + 2
      buffer.encoder.x86_emit_mov_imm64(reg(0).id, 0L)
      buffer.relocations.push(Relocation(immediate_offset, Absolute64, target))
    }
    StackAddress(object) =>
      match frame.stack_object_offset(object) {
        Some(offset) => emit_stack_address(buffer, reg(0), offset)
        None => raise MissingStackObjectArea
      }
    LoadFloatConstant(ty, bits) =>
      materialize_scalar_mask(buffer, ty, bits, reg(0))
    Move(ty) => emit_move(buffer, ty, reg(1), reg(0))
    CarrierMove(_, to) => emit_move(buffer, to, reg(1), reg(0))
    Select(ty) =>
      match ty {
        I32 => {
          buffer.encoder.x86_emit_gpr(Test, R32, reg(0).id, reg(0).id)
          if reg(3) == reg(1) {
            buffer.encoder.x86_emit_cmovcc_rr32(RawEq, reg(3).id, reg(2).id)
          } else {
            emit_move(buffer, I32, reg(3), reg(2))
            buffer.encoder.x86_emit_cmovcc_rr32(RawNe, reg(3).id, reg(1).id)
          }
        }
        I64 | Ptr64 | GcRef64 => {
          buffer.encoder.x86_emit_gpr(Test, R32, reg(0).id, reg(0).id)
          if reg(3) == reg(1) {
            buffer.encoder.x86_emit_cmovcc_rr(RawEq, reg(3).id, reg(2).id)
          } else {
            emit_move(buffer, ty, reg(3), reg(2))
            buffer.encoder.x86_emit_cmovcc_rr(RawNe, reg(3).id, reg(1).id)
          }
        }
        F32 | F64 => emit_xmm_select(buffer, ty, reg(0), reg(1), reg(2), reg(3))
        V128 => raise InvalidFloatInstruction
      }
    SpectreGuard =>
      // CMOV preserves the bounds-condition data dependency without creating
      // a second branch for the processor to mispredict.
      emit_spectre_guard(buffer, reg(0), reg(1), reg(2), reg(3))
    VectorSelect => emit_vector_select(buffer, reg(0), reg(1), reg(2), reg(3))
    VectorSplat(lane) => emit_vector_splat(buffer, lane, reg(0), reg(1))
    VectorExtractLane(lane, index, extension) =>
      emit_vector_extract_lane(buffer, lane, index, extension, reg(0), reg(1))
    VectorReplaceLane(lane, index) => {
      let scalar = if reg(1) == reg(2) && reg(0) != reg(2) {
        // A floating-point input may share the result's SIMD register. Save it
        // before the base-vector copy overwrites that register.
        let saved = @vcode.PhysicalReg(15, FpVector)
        emit_move(buffer, V128, saved, reg(1))
        saved
      } else {
        reg(1)
      }
      emit_move(buffer, V128, reg(2), reg(0))
      emit_vector_replace_lane(buffer, lane, index, scalar, reg(2))
    }
    VectorShuffle(mask) =>
      emit_vector_shuffle(buffer, mask, reg(0), reg(1), reg(2))
    VectorSwizzle => emit_vector_table_lookup(buffer, reg(0), reg(1), reg(2))
    VectorIntUnary(lane, operation) =>
      emit_vector_int_unary(buffer, lane, operation, reg(0), reg(1))
    VectorIntBinary(lane, operation) =>
      emit_vector_int_binary(buffer, lane, operation, reg(0), reg(1), reg(2))
    VectorIntShift(lane, operation) =>
      emit_vector_int_shift(buffer, lane, operation, reg(0), reg(1), reg(2))
    VectorIntShiftImmediate(lane, operation, amount) =>
      emit_vector_int_shift_immediate(
        buffer,
        lane,
        operation,
        amount,
        reg(0),
        reg(1),
      )
    VectorIntCompare(lane, comparison) =>
      emit_vector_int_compare(buffer, lane, comparison, reg(0), reg(1), reg(2))
    VectorConvert(conversion) =>
      match conversion {
        ExtendLow(lane, signedness) =>
          emit_vector_extension(buffer, lane, false, signedness, reg(0), reg(1))
        ExtendHigh(lane, signedness) =>
          emit_vector_extension(buffer, lane, true, signedness, reg(0), reg(1))
        Narrow(lane, signedness) =>
          emit_vector_narrow(buffer, lane, signedness, reg(0), reg(1), reg(2))
        FloatToInt(_, _)
        | IntToFloat(_, _)
        | PromoteLowF32x4
        | DemoteZeroF64x2 =>
          emit_vector_conversion(buffer, conversion, reg(0), reg(1))
      }
    VectorPredicate(predicate) =>
      emit_vector_predicate(buffer, predicate, reg(0), reg(1))
    VectorFloatUnary(lane, operation) =>
      emit_vector_float_unary(buffer, lane, operation, reg(0), reg(1))
    VectorFloatBinary(lane, operation) =>
      emit_vector_float_binary(buffer, lane, operation, reg(0), reg(1), reg(2))
    VectorFloatTernary(lane, operation) =>
      emit_vector_float_ternary(
        buffer,
        lane,
        operation,
        reg(0),
        reg(1),
        reg(2),
        reg(3),
      )
    VectorFloatCompare(lane, comparison) =>
      emit_vector_float_compare(
        buffer,
        lane,
        comparison,
        reg(0),
        reg(1),
        reg(2),
      )
    VectorPairwiseAddI16x8 => {
      let source = prepare_xmm_two_operand(buffer, reg(2), reg(0), reg(1))
      buffer.encoder.x86_emit_xmm(Phaddw, reg(2).id, source.id)
    }
    VectorRelaxedDot8To16 =>
      emit_vector_relaxed_dot8_to16(buffer, reg(0), reg(1), reg(2))
    VectorRelaxedLaneSelect(lane) =>
      emit_vector_relaxed_laneselect(
        buffer,
        lane,
        reg(0),
        reg(1),
        reg(2),
        reg(3),
      )
    VectorRelaxedQ15MulrSigned =>
      emit_xmm_commutative_binary(buffer, Pmulhrsw, reg(2), reg(0), reg(1))
    VectorRelaxedTruncSigned(lane) =>
      match lane {
        F32x4 => buffer.encoder.x86_emit_xmm(Cvttps2dq, reg(1).id, reg(0).id)
        F64x2 => buffer.encoder.x86_emit_xmm(Cvttpd2dq, reg(1).id, reg(0).id)
        _ => raise InvalidVectorInstruction
      }
    VectorBitwise(operation) =>
      match operation {
        Not => emit_vector_bitwise(buffer, Not, reg(0), reg(0), reg(0), reg(1))
        And | Or | Xor | AndNot =>
          emit_vector_bitwise(buffer, operation, reg(0), reg(1), reg(1), reg(2))
        BitSelect =>
          emit_vector_bitwise(buffer, BitSelect, reg(0), reg(1), reg(2), reg(3))
      }
    IntUnary(width, operation) =>
      emit_int_unary(width, buffer, operation, reg(1), reg(0))
    CountTrailingZeros(width) =>
      emit_count_trailing_zeros(width, buffer, reg(1), reg(0))
    IntBinary(width, operation) =>
      emit_int_binary(buffer, width, operation, reg(2), reg(0), reg(1))
    IntShiftImmediate(width, operation, amount) =>
      emit_int_shift_immediate(buffer, width, operation, amount, reg(1), reg(0))
    IntBinaryImmediate(width, operation, bits) =>
      emit_int_binary_immediate(buffer, width, operation, bits, reg(1), reg(0))
    IntAddShiftedLeft(width, amount) =>
      emit_int_add_shifted_left(
        buffer,
        width,
        amount,
        0,
        reg(2),
        reg(0),
        reg(1),
      )
    IntAddShiftedLeftImmediate(width, amount, disp) =>
      emit_int_add_shifted_left(
        buffer,
        width,
        amount,
        disp,
        reg(2),
        reg(0),
        reg(1),
      )
    IntShiftVariableBmi2(width, shift_op) => {
      if !buffer.features.bmi2 {
        raise UnsupportedCpuFeature(feature="bmi2")
      }
      buffer.record_bmi2()
      buffer.encoder.x86_emit_shiftx(
        shift_op,
        if width == W32 {
          R32
        } else {
          R64
        },
        reg(2).id,
        reg(0).id,
        reg(1).id,
      )
    }
    PopulationCount(width) =>
      emit_population_count(buffer, width, reg(1), reg(0))
    IntHighMultiply(width, signedness) | IntWideMultiply(width, signedness) =>
      if width == W64 {
        if signedness == Signed {
          buffer.encoder.x86_emit_imul1_r64(reg(1).id)
        } else {
          buffer.encoder.x86_emit_mul_r64(reg(1).id)
        }
      } else if signedness == Signed {
        buffer.encoder.x86_emit_imul1_r32(reg(1).id)
      } else {
        buffer.encoder.x86_emit_mul_r32(reg(1).id)
      }
    IntWithOverflow(width, operation) =>
      emit_int_with_overflow(
        buffer,
        width,
        operation,
        reg(0),
        reg(1),
        reg(2),
        reg(3),
      )
    IntRemainder(width, signedness) =>
      if signedness == Signed {
        if width == W32 {
          buffer.encoder.x86_emit_cmp_r32_imm32(reg(1).id, -1)
        } else {
          buffer.encoder.x86_emit_cmp_r_imm32(reg(1).id, -1)
        }
        let divide = buffer.emit_local_jcc_rel8(RawNe)
        if width == W32 {
          buffer.encoder.x86_emit_gpr(Xor, R32, reg(2).id, reg(2).id)
        } else {
          buffer.encoder.x86_emit_gpr(Xor, R64, reg(2).id, reg(2).id)
        }
        let done = buffer.emit_local_jmp_rel8()
        buffer.patch_local_rel8(divide, buffer.position())
        emit_int_binary(buffer, width, Sdiv, reg(0), reg(0), reg(1))
        buffer.patch_local_rel8(done, buffer.position())
      } else {
        emit_int_binary(buffer, width, Udiv, reg(0), reg(0), reg(1))
      }
    TrapIfZero(width) => {
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Test, R32, reg(0).id, reg(0).id)
      } else {
        buffer.encoder.x86_emit_gpr(Test, R64, reg(0).id, reg(0).id)
      }
      let nonzero = buffer.emit_local_jcc_rel8(RawNe)
      metadata_offset = buffer.position()
      buffer.emit_trap(X64_DIVISION_BY_ZERO_BRK.reinterpret_as_int())
      buffer.patch_local_rel8(nonzero, buffer.position())
    }
    TrapIfSignedDivOverflow(width) => {
      if width == W32 {
        buffer.encoder.x86_emit_cmp_r32_imm32(reg(1).id, -1)
      } else {
        buffer.encoder.x86_emit_cmp_r_imm32(reg(1).id, -1)
      }
      let divisor_is_safe = buffer.emit_local_jcc_rel8(RawNe)
      let minimum = @vcode.PhysicalReg(10, Int)
      emit_constant(
        buffer,
        width,
        minimum,
        if width == W32 {
          0x80000000UL
        } else {
          0x8000000000000000UL
        },
      )
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Cmp, R32, reg(0).id, minimum.id)
      } else {
        buffer.encoder.x86_emit_gpr(Cmp, R64, reg(0).id, minimum.id)
      }
      let dividend_is_safe = buffer.emit_local_jcc_rel8(RawNe)
      metadata_offset = buffer.position()
      buffer.emit_trap(X64_INTEGER_OVERFLOW_BRK.reinterpret_as_int())
      buffer.patch_local_rel8(divisor_is_safe, buffer.position())
      buffer.patch_local_rel8(dividend_is_safe, buffer.position())
    }
    CompareSelect(input, output, condition)
    | CompareSelectImmediate(input, output, condition, _) => {
      let input_width : GprWidth = if input == I32 { W32 } else { W64 }
      let arm = if function.instruction(instruction)
        is Some(CompareSelectImmediate(_, _, _, bits)) {
        emit_int_compare_immediate(buffer, input_width, bits, reg(0))
        1
      } else {
        buffer.encoder.x86_emit_gpr(
          Cmp,
          if input_width == W32 {
            R32
          } else {
            R64
          },
          reg(0).id,
          reg(1).id,
        )
        2
      }
      let dst = reg(arm + 2)
      let (cc, source) = if dst == reg(arm) {
        (inverse_condition(condition), reg(arm + 1))
      } else {
        emit_move(buffer, output, dst, reg(arm + 1))
        (condition, reg(arm))
      }
      if output == I32 {
        buffer.encoder.x86_emit_cmovcc_rr32(
          raw_condition(cc),
          dst.id,
          source.id,
        )
      } else {
        buffer.encoder.x86_emit_cmovcc_rr(raw_condition(cc), dst.id, source.id)
      }
    }
    TestSelect(input, output, condition)
    | TestSelectImmediate(input, output, condition, _) => {
      let input_width : GprWidth = if input == I32 { W32 } else { W64 }
      let arm = if function.instruction(instruction)
        is Some(TestSelectImmediate(_, _, _, bits)) {
        let test_width : @encoding.GprEncodingWidth = if input_width == W32 ||
          bits <= 0xFFFFFFFFUL {
          R32
        } else {
          R64
        }
        buffer.encoder.x86_emit_test_imm(
          test_width,
          reg(0).id,
          bits.reinterpret_as_int64().to_int(),
        )
        1
      } else {
        buffer.encoder.x86_emit_gpr(
          Test,
          if input_width == W32 {
            R32
          } else {
            R64
          },
          reg(0).id,
          reg(1).id,
        )
        2
      }
      let dst = reg(arm + 2)
      let (cc, source) = if dst == reg(arm) {
        (inverse_condition(condition), reg(arm + 1))
      } else {
        emit_move(buffer, output, dst, reg(arm + 1))
        (condition, reg(arm))
      }
      if output == I32 {
        buffer.encoder.x86_emit_cmovcc_rr32(
          raw_condition(cc),
          dst.id,
          source.id,
        )
      } else {
        buffer.encoder.x86_emit_cmovcc_rr(raw_condition(cc), dst.id, source.id)
      }
    }
    CompareSet(width, condition) => {
      let pre_zero = reg(2) != reg(0) && reg(2) != reg(1)
      if pre_zero {
        buffer.encoder.x86_emit_gpr(Xor, R32, reg(2).id, reg(2).id)
      }
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Cmp, R32, reg(0).id, reg(1).id)
      } else {
        buffer.encoder.x86_emit_gpr(Cmp, R64, reg(0).id, reg(1).id)
      }
      buffer.encoder.x86_emit_setcc_r8(raw_condition(condition), reg(2).id)
      if !pre_zero {
        buffer.encoder.x86_emit_movzx_r32_r8(reg(2).id, reg(2).id)
      }
    }
    CompareSetImmediate(width, condition, bits) => {
      let pre_zero = reg(1) != reg(0)
      if pre_zero {
        buffer.encoder.x86_emit_gpr(Xor, R32, reg(1).id, reg(1).id)
      }
      emit_int_compare_immediate(buffer, width, bits, reg(0))
      buffer.encoder.x86_emit_setcc_r8(raw_condition(condition), reg(1).id)
      if !pre_zero {
        buffer.encoder.x86_emit_movzx_r32_r8(reg(1).id, reg(1).id)
      }
    }
    ReferenceCompareSet(_, condition) => {
      let pre_zero = reg(2) != reg(0) && reg(2) != reg(1)
      if pre_zero {
        buffer.encoder.x86_emit_gpr(Xor, R32, reg(2).id, reg(2).id)
      }
      buffer.encoder.x86_emit_gpr(Cmp, R64, reg(0).id, reg(1).id)
      buffer.encoder.x86_emit_setcc_r8(raw_condition(condition), reg(2).id)
      if !pre_zero {
        buffer.encoder.x86_emit_movzx_r32_r8(reg(2).id, reg(2).id)
      }
    }
    ReferenceCompareSetImmediate(_, condition) => {
      let pre_zero = reg(1) != reg(0)
      if pre_zero {
        buffer.encoder.x86_emit_gpr(Xor, R32, reg(1).id, reg(1).id)
      }
      buffer.encoder.x86_emit_gpr(Test, R64, reg(0).id, reg(0).id)
      buffer.encoder.x86_emit_setcc_r8(raw_condition(condition), reg(1).id)
      if !pre_zero {
        buffer.encoder.x86_emit_movzx_r32_r8(reg(1).id, reg(1).id)
      }
    }
    FloatUnary(ty, operation) =>
      emit_float_unary(buffer, ty, operation, reg(0), reg(1))
    FloatBinary(ty, operation) =>
      if operation == CopySign {
        emit_float_copy_sign(buffer, ty, reg(0), reg(1), reg(2))
      } else {
        emit_float_binary(buffer, ty, operation, reg(0), reg(1), reg(2))
      }
    FloatTernary(ty, operation) => {
      if !(buffer.features.fma && buffer.features.avx) {
        raise UnsupportedCpuFeature(feature="fma")
      }
      let right = if reg(3) == reg(1) {
        let scratch = @vcode.PhysicalReg(14, FpVector)
        emit_move(buffer, ty, scratch, reg(1))
        scratch
      } else {
        reg(1)
      }
      let addend = if reg(3) == reg(2) {
        let scratch = @vcode.PhysicalReg(15, FpVector)
        emit_move(buffer, ty, scratch, reg(2))
        scratch
      } else {
        reg(2)
      }
      emit_move(buffer, ty, reg(3), reg(0))
      buffer.record_fma()
      buffer.x86_emit_fma213(
        scalar=true,
        f64=ty == F64,
        operation,
        reg(3).id,
        right.id,
        addend.id,
      )
    }
    FloatCompareSet(ty, condition) =>
      emit_float_compare(buffer, ty, condition, reg(0), reg(1), reg(2))
    TrapIfFloat(ty, condition) => {
      let left = reg(0)
      let right = if condition == Unordered { left } else { reg(1) }
      metadata_offset = emit_float_trap(buffer, ty, condition, left, right)
    }
    Convert(conversion) => emit_conversion(buffer, conversion, reg(0), reg(1))
    AddAddress => emit_int_binary(buffer, W64, Add, reg(2), reg(0), reg(1))
    ScalarLoad(width, extension, result_type, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        width,
        offset,
      )
      metadata_offset = buffer.position()
      emit_scalar_load(
        buffer,
        width,
        extension,
        result_type,
        address,
        immediate,
        reg(1),
      )
    }
    ScalarLoadIndexed(width, extension, result_type, shift, offset) => {
      metadata_offset = buffer.position()
      emit_scalar_load_indexed(
        buffer,
        width,
        extension,
        result_type,
        reg(0),
        reg(1),
        shift,
        offset.reinterpret_as_int64().to_int(),
        reg(2),
      )
    }
    StoreRepeated64(offset, count, bits) => {
      let address = reg(1)
      let remaining = reg(2)
      let pattern = reg(3)
      if offset <= 0x7FFFFFFFUL {
        emit_move(buffer, Ptr64, address, reg(0))
        if offset != 0UL {
          buffer.encoder.x86_emit_add_r_imm32(address.id, offset.to_int())
        }
      } else {
        emit_constant(buffer, W64, address, offset)
        buffer.encoder.x86_emit_gpr(Add, R64, address.id, reg(0).id)
      }
      emit_constant(buffer, W64, remaining, count.to_uint64())
      emit_constant(buffer, W64, pattern, bits)
      let loop_offset = buffer.position()
      metadata_offset = loop_offset
      buffer.encoder.x86_emit_mov_m64_r64(address.id, 0, pattern.id)
      buffer.encoder.x86_emit_add_r_imm8(address.id, 8)
      buffer.encoder.x86_emit_add_r_imm8(remaining.id, -1)
      let retry = buffer.emit_local_jcc_rel8(RawNe)
      buffer.patch_local_rel8(retry, loop_offset)
    }
    ScalarStore(width, value_type, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        width,
        offset,
      )
      metadata_offset = buffer.position()
      emit_scalar_store(buffer, width, value_type, address, immediate, reg(1))
    }
    ScalarStoreIndexed(width, value_type, shift, offset) => {
      metadata_offset = buffer.position()
      emit_scalar_store_indexed(
        buffer,
        width,
        value_type,
        reg(0),
        reg(1),
        shift,
        offset.reinterpret_as_int64().to_int(),
        reg(2),
      )
    }
    ScalarStoreImmediate(width, value_type, offset, bits) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        width,
        offset,
      )
      metadata_offset = buffer.position()
      emit_scalar_store_immediate(
        buffer, width, value_type, address, immediate, bits,
      )
    }
    ScalarStoreIndexedImmediate(width, value_type, shift, offset, bits) => {
      metadata_offset = buffer.position()
      emit_scalar_store_indexed_immediate(
        buffer,
        width,
        value_type,
        reg(0),
        reg(1),
        shift,
        offset.reinterpret_as_int64().to_int(),
        bits,
      )
    }
    VectorLoad128(offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W128,
        offset,
      )
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_movdqu_xmm_m128(reg(1).id, address.id, immediate)
    }
    VectorLoad128Indexed(shift, offset) => {
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_movdqu_xmm_m128_indexed(
        reg(2).id,
        reg(0).id,
        reg(1).id,
        shift,
        offset.reinterpret_as_int64().to_int(),
      )
    }
    VectorStore128(offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W128,
        offset,
      )
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_movdqu_m128_xmm(address.id, immediate, reg(1).id)
    }
    VectorStore128Indexed(shift, offset) => {
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_movdqu_m128_xmm_indexed(
        reg(0).id,
        reg(1).id,
        shift,
        offset.reinterpret_as_int64().to_int(),
        reg(2).id,
      )
    }
    VectorLoadSplat(lane, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W64,
        offset,
      )
      metadata_offset = buffer.position()
      match lane {
        I8x16 => {
          buffer.encoder.x86_emit_movzx_r32_m8(10, address.id, immediate)
          emit_vector_splat(buffer, lane, PhysicalReg(10, Int), reg(1))
        }
        I16x8 => {
          buffer.encoder.x86_emit_movzx_r32_m16(10, address.id, immediate)
          emit_vector_splat(buffer, lane, PhysicalReg(10, Int), reg(1))
        }
        I32x4 => {
          buffer.encoder.x86_emit_mov_r32_m32(10, address.id, immediate)
          emit_vector_splat(buffer, lane, PhysicalReg(10, Int), reg(1))
        }
        I64x2 => {
          buffer.encoder.x86_emit_mov_r64_m64(10, address.id, immediate)
          emit_vector_splat(buffer, lane, PhysicalReg(10, Int), reg(1))
        }
        F32x4 => {
          buffer.encoder.x86_emit_movss_xmm_m32(
            reg(1).id,
            address.id,
            immediate,
          )
          buffer.encoder.x86_emit_shufps_xmm_xmm_imm8(reg(1).id, reg(1).id, 0)
        }
        F64x2 => {
          buffer.encoder.x86_emit_movsd_xmm_m64(
            reg(1).id,
            address.id,
            immediate,
          )
          buffer.encoder.x86_emit_shufpd_xmm_xmm_imm8(reg(1).id, reg(1).id, 0)
        }
      }
    }
    VectorLoadExtend(lane, signedness, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W64,
        offset,
      )
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_movsd_xmm_m64(reg(1).id, address.id, immediate)
      emit_vector_extension(buffer, lane, false, signedness, reg(1), reg(1))
    }
    VectorLoadZero(width, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        width,
        offset,
      )
      metadata_offset = buffer.position()
      if width == W32 {
        buffer.encoder.x86_emit_movss_xmm_m32(reg(1).id, address.id, immediate)
      } else if width == W64 {
        buffer.encoder.x86_emit_movsd_xmm_m64(reg(1).id, address.id, immediate)
      } else {
        raise InvalidVectorInstruction
      }
    }
    VectorLoadLane(lane, index, offset) => {
      emit_move(buffer, V128, reg(2), reg(1))
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W64,
        offset,
      )
      metadata_offset = buffer.position()
      match lane {
        I8x16 => {
          buffer.encoder.x86_emit_movzx_r32_m8(10, address.id, immediate)
          buffer.encoder.x86_emit_pinsrb_xmm_r32_imm8(reg(2).id, 10, index)
        }
        I16x8 => {
          buffer.encoder.x86_emit_movzx_r32_m16(10, address.id, immediate)
          buffer.encoder.x86_emit_pinsrw_xmm_r32_imm8(reg(2).id, 10, index)
        }
        I32x4 | F32x4 => {
          buffer.encoder.x86_emit_mov_r32_m32(10, address.id, immediate)
          buffer.encoder.x86_emit_pinsrd_xmm_r32_imm8(reg(2).id, 10, index)
        }
        I64x2 | F64x2 => {
          buffer.encoder.x86_emit_mov_r64_m64(10, address.id, immediate)
          buffer.encoder.x86_emit_pinsrq_xmm_r64_imm8(reg(2).id, 10, index)
        }
      }
    }
    VectorStoreLane(lane, index, offset) => {
      let (address, immediate) = scalar_memory_address(
        buffer,
        reg(0),
        W64,
        offset,
      )
      metadata_offset = buffer.position()
      match lane {
        I8x16 => {
          buffer.encoder.x86_emit_pextrb_r32_xmm_imm8(10, reg(1).id, index)
          buffer.encoder.x86_emit_mov_m8_r8(address.id, immediate, 10)
        }
        I16x8 => {
          buffer.encoder.x86_emit_pextrw_r32_xmm_imm8(10, reg(1).id, index)
          buffer.encoder.x86_emit_mov_m16_r16(address.id, immediate, 10)
        }
        I32x4 | F32x4 => {
          buffer.encoder.x86_emit_pextrd_r32_xmm_imm8(10, reg(1).id, index)
          buffer.encoder.x86_emit_mov_m32_r32(address.id, immediate, 10)
        }
        I64x2 | F64x2 => {
          buffer.encoder.x86_emit_pextrq_r64_xmm_imm8(10, reg(1).id, index)
          buffer.encoder.x86_emit_mov_m64_r64(address.id, immediate, 10)
        }
      }
    }
    AtomicLoad(width, ty) => {
      metadata_offset = buffer.position()
      emit_scalar_load(
        buffer,
        width,
        if width == W8 || width == W16 || (width == W32 && ty == I64) {
          Unsigned
        } else {
          None
        },
        ty,
        reg(0),
        0,
        reg(1),
      )
    }
    AtomicStore(width, _) => {
      metadata_offset = buffer.position()
      buffer.encoder.x86_emit_xchg_memory(
        x64_access_width(width),
        reg(0).id,
        reg(1).id,
      )
    }
    AtomicRmw(width, _, operation) => {
      metadata_offset = emit_atomic_rmw(
        buffer,
        width,
        operation,
        reg(0),
        reg(1),
        reg(2),
      )
      emit_atomic_result(buffer, width, reg(2))
    }
    AtomicCompareExchange(width, _) => {
      metadata_offset = emit_atomic_compare_exchange(
        buffer,
        width,
        reg(0),
        reg(1),
        reg(2),
        reg(3),
      )
      emit_atomic_result(buffer, width, reg(3))
    }
    AtomicFence => buffer.encoder.x86_emit_mfence()
    SafepointMarker => {
      metadata_offset = buffer.position()
      buffer.emit_byte(0x90)
    }
    PreserveLiveCall(target) => {
      let saves = match buffer.call_saves {
        Some(saves) => saves
        None => {
          let saves = live_call_registers(function, allocation)
          buffer.call_saves = Some(saves)
          saves
        }
      }
      let mask = saves[instruction_index]
      buffer.transient_call_size = buffer.transient_call_size.max(
        call_save_size(mask),
      )
      metadata_offset = emit_preserving_call(buffer, mask, target, reg(0))
    }
    PlatformCall(target, _) | ReturnsTwicePlatformCall(target, _) => {
      emit_call_arguments(buffer, allocation, frame, instruction, inst)
      metadata_offset = buffer.position()
      buffer.emit_byte(0xE8)
      let displacement = buffer.position()
      emit_u32_le(buffer.encoder, 0)
      buffer.relocations.push(
        Relocation(displacement, X64PcRelative32, External(target)),
      )
    }
    InternalCall(_, _, plan) | InternalCallIndirect(_, plan) => {
      emit_call_arguments(buffer, allocation, frame, instruction, inst)
      if plan.result_area_register() is Some(destination) {
        guard frame.result_area_offset() is Some(offset) else {
          raise MissingResultArea
        }
        emit_stack_address(buffer, destination, offset)
      }
      metadata_offset = buffer.position()
      if inst is InternalCall(target, _, _) {
        buffer.emit_byte(0xE8)
        let displacement = buffer.position()
        emit_u32_le(buffer.encoder, 0)
        buffer.relocations.push(
          Relocation(displacement, X64PcRelative32, Code(target)),
        )
      } else {
        buffer.encoder.x86_emit_call_r64(0)
      }
      if plan.stack_size > 0 {
        // Internal callees pop their arguments. Reclaim the outgoing area.
        buffer.encoder.x86_emit_sub_rsp_imm(plan.stack_size)
      }
    }
    TailCallDirect(_, _, plan) | TailCallIndirect(_, plan) => {
      let (record_offset, stack_base) = prepare_tail_call(
        buffer,
        frame,
        plan.stack_size,
      )
      emit_call_arguments(
        buffer,
        allocation,
        frame,
        instruction,
        inst,
        stack_base~,
      )
      emit_epilogue(buffer, frame, record_offset)
      metadata_offset = buffer.position()
      if inst is TailCallDirect(target, _, _) {
        buffer.emit_byte(0xE9)
        let displacement = buffer.position()
        emit_u32_le(buffer.encoder, 0)
        buffer.relocations.push(
          Relocation(displacement, X64PcRelative32, Code(target)),
        )
      } else {
        buffer.encoder.x86_emit_jmp_r64(0)
      }
    }
    Jump => {
      emit_edge_moves(buffer, function, allocation, frame, block, 0)
      let target = threaded_branch_target(
        function,
        allocation,
        function.instruction_successor_target(instruction, 0).unwrap(),
      )
      if next_block != Some(target) {
        buffer.x86_emit_jmp_rel32(
          function.block_index(target).unwrap(),
          remaining_in_block_max=0,
        )
      }
    }
    BranchNonZero32 => {
      buffer.encoder.x86_emit_gpr(Test, R32, reg(0).id, reg(0).id)
      emit_conditional_edges(
        buffer,
        function,
        allocation,
        frame,
        block,
        instruction,
        Ne,
        next_block,
      )
    }
    BranchCompare(width, condition) => {
      if width == W32 {
        buffer.encoder.x86_emit_gpr(Cmp, R32, reg(0).id, reg(1).id)
      } else {
        buffer.encoder.x86_emit_gpr(Cmp, R64, reg(0).id, reg(1).id)
      }
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    BranchCompareImmediate(width, condition, bits) => {
      emit_int_compare_immediate(buffer, width, bits, reg(0))
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    BranchReferenceCompare(_, condition) => {
      buffer.encoder.x86_emit_gpr(Cmp, R64, reg(0).id, reg(1).id)
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    BranchReferenceNull(_, condition) => {
      buffer.encoder.x86_emit_gpr(Test, R64, reg(0).id, reg(0).id)
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    BranchFloatCompare(ty, condition) =>
      emit_float_conditional_edges(
        buffer,
        function,
        allocation,
        frame,
        block,
        instruction,
        ty,
        condition,
        reg(0),
        reg(1),
        next_block,
      )
    BranchTest(width, condition) => {
      buffer.encoder.x86_emit_gpr(
        Test,
        if width == W32 {
          R32
        } else {
          R64
        },
        reg(0).id,
        reg(1).id,
      )
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    BranchTestImmediate(width, condition, bits) => {
      // When bits <= 0xFFFFFFFFUL, upper 32 mask bits are zero so 32-bit TEST
      // produces the exact same ZF even on W64 operands without sign-extension.
      let test_width : @encoding.GprEncodingWidth = if width == W32 ||
        bits <= 0xFFFFFFFFUL {
        R32
      } else {
        R64
      }
      buffer.encoder.x86_emit_test_imm(
        test_width,
        reg(0).id,
        bits.reinterpret_as_int64().to_int(),
      )
      emit_conditional_edges(
        buffer, function, allocation, frame, block, instruction, condition, next_block,
      )
    }
    Switch(width, cases) =>
      emit_switch_edges(
        buffer,
        function,
        allocation,
        frame,
        block,
        instruction,
        width,
        cases,
        reg(0),
      )
    Trap(reason) => {
      metadata_offset = buffer.position()
      buffer.emit_trap(reason.native_payload().reinterpret_as_int())
    }
    Return => {
      emit_epilogue(buffer, frame, frame.allocation_size())
      metadata_offset = buffer.position()
      if function.protocol() == Internal {
        buffer.encoder.x86_emit_ret_pop(frame.incoming_args_size())
      } else {
        buffer.encoder.x86_emit_ret()
      }
    }
  }
  metadata_offset
}

///|
fn patch_branches(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  block_offsets : Array[Int32],
) -> Unit raise X64EmitError {
  for fixup in buffer.x64_fixups {
    let target = block_offsets[fixup.target_block]
    if target < 0 {
      raise BranchTargetMissing(
        block=function.block_at(fixup.target_block).unwrap(),
      )
    }
    patch_relative_branch(
      buffer,
      fixup.displacement_offset,
      target,
      fixup.bits,
      next_instruction_offset=fixup.next_instruction_offset,
    )
  }
}

///|
fn patch_relative_branch(
  buffer : CodeBuffer,
  offset : Int32,
  target : Int32,
  bits : Int32,
  next_instruction_offset~ : Int32 = offset + 4,
) -> Unit raise X64EmitError {
  let delta = target - next_instruction_offset
  if bits == 8 {
    if delta < -128 || delta > 127 {
      raise BranchOutOfRange(offset=delta, bits~)
    }
    buffer.code[offset] = (delta & 0xFF).to_byte()
    return
  }
  if bits != 32 || delta < -0x80000000 || delta > 0x7FFFFFFF {
    raise BranchOutOfRange(offset=delta, bits~)
  }
  buffer.patch_word(offset, delta.reinterpret_as_uint())
}

///|
fn edit_bytes_upper_bound(
  allocation : @vcode.Allocation,
  instruction : @vcode.Instruction,
  abi_materialization : Bool,
) -> Int64 {
  if abi_materialization {
    return 0L
  }
  let before = allocation.edits_at(instruction, Before).length()
  let after = allocation.edits_at(instruction, After).length()
  (before + after).to_int64() * 40L
}

///|
fn max_single_inst_bytes(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  block : @vcode.Block,
  instruction : @vcode.Instruction,
) -> Int64 {
  match function.instruction(instruction).unwrap() {
    KeepAlive(_) => 0L
    SafepointMarker => 4L
    Trap(_) | AtomicFence => 8L
    Move(_)
    | CarrierMove(_, _)
    | LoadNull(_)
    | LoadConstant(_, _)
    | LoadAddress(_)
    | StackAddress(_)
    | IntUnary(_, Mvn | Neg | Rev)
    | FloatUnary(_, SquareRoot | Ceil | Floor | Truncate | Nearest)
    | VectorRelaxedQ15MulrSigned
    | VectorRelaxedTruncSigned(_)
    | TrapIfZero(_) => 12L
    Select(I32 | I64 | Ptr64 | GcRef64)
    | SpectreGuard
    | TrapIfFloat(_, _)
    | IntHighMultiply(_, _)
    | IntWideMultiply(_, _) => 16L
    LoadFloatConstant(_, _)
    | IntBinary(_, _)
    | IntShiftImmediate(_, _, _)
    | IntBinaryImmediate(_, _, _)
    | IntAddShiftedLeft(_, _)
    | IntAddShiftedLeftImmediate(_, _, _)
    | IntShiftVariableBmi2(_, _)
    | CountTrailingZeros(_)
    | CompareSelect(_, _, _)
    | CompareSelectImmediate(_, _, _, _)
    | TestSelect(_, _, _)
    | TestSelectImmediate(_, _, _, _)
    | FloatBinary(_, Add | Sub | Mul | Div) => 20L
    CompareSet(_, _)
    | CompareSetImmediate(_, _, _)
    | ReferenceCompareSet(_, _)
    | ReferenceCompareSetImmediate(_, _)
    | IntRemainder(_, _)
    | IntWithOverflow(_, _) => 28L
    LoadVectorConstant(low, high) =>
      if low == 0UL && high == 0UL {
        8L
      } else {
        36L
      }
    Select(F32 | F64)
    | VectorSelect
    | FloatUnary(_, Negate | Absolute)
    | FloatTernary(_, _)
    | FloatCompareSet(_, _)
    | ScalarLoad(_, _, _, _)
    | ScalarStore(_, _, _)
    | ScalarLoadIndexed(_, _, _, _, _)
    | ScalarStoreIndexed(_, _, _, _)
    | ScalarStoreImmediate(_, _, _, _)
    | ScalarStoreIndexedImmediate(_, _, _, _, _)
    | VectorLoad128(_)
    | VectorLoad128Indexed(_, _)
    | VectorStore128(_)
    | VectorStore128Indexed(_, _)
    | VectorLoadZero(_, _) => 32L
    IntUnary(_, Clz) | TrapIfSignedDivOverflow(_) => 40L
    FloatBinary(_, CopySign)
    | VectorBitwise(_)
    | VectorRelaxedLaneSelect(_)
    | VectorRelaxedDot8To16
    | VectorPairwiseAddI16x8
    | VectorFloatUnary(_, _)
    | VectorFloatCompare(_, _)
    | VectorFloatTernary(_, _)
    | VectorPredicate(_)
    | VectorExtractLane(_, _, _)
    | VectorReplaceLane(_, _) => 48L
    FloatBinary(_, Min | Max) | VectorIntShiftImmediate(_, _, _) => 64L
    Convert(conversion) =>
      match conversion {
        WrapI64ToI32
        | ZeroExtendKnownI32
        | ExtendI32ToI64(_)
        | SignExtend(_, _)
        | DemoteF64ToF32
        | PromoteF32ToF64
        | Bitcast(_, _) => 12L
        IntToFloat(I64, _, Unsigned) => 64L
        IntToFloat(_, _, _) => 16L
        FloatToInt(_, I64, Unsigned) => 72L
        FloatToInt(_, _, _) => 12L
        FloatToIntSaturating(_, _, _) => 160L
      }
    Return => 64L
    Jump => allocation.edge_edits_at(block, 0).length().to_int64() * 40L + 8L
    BranchNonZero32
    | BranchCompare(_, _)
    | BranchCompareImmediate(_, _, _)
    | BranchReferenceCompare(_, _)
    | BranchReferenceNull(_, _)
    | BranchTest(_, _)
    | BranchTestImmediate(_, _, _) =>
      (allocation.edge_edits_at(block, 0).length() +
      allocation.edge_edits_at(block, 1).length()).to_int64() *
      40L +
      28L
    BranchFloatCompare(_, _) =>
      (allocation.edge_edits_at(block, 0).length() +
      allocation.edge_edits_at(block, 1).length()).to_int64() *
      40L +
      36L
    Switch(_, cases) => 1000L + cases.length().to_int64() * 64L
    _ => 1000L
  }
}

///|
fn emit_canonical_nop(buffer : CodeBuffer, count : Int32) -> Unit {
  match count {
    1 => buffer.emit_byte(0x90)
    2 => {
      buffer.emit_byte(0x66)
      buffer.emit_byte(0x90)
    }
    3 => {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x00)
    }
    4 => {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x40)
      buffer.emit_byte(0x00)
    }
    5 => {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x44)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
    }
    6 => {
      buffer.emit_byte(0x66)
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x44)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
    }
    7 => {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x80)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
    }
    8 => {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(0x1F)
      buffer.emit_byte(0x84)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
      buffer.emit_byte(0x00)
    }
    n if n > 8 && n <= 15 => {
      emit_canonical_nop(buffer, 8)
      emit_canonical_nop(buffer, n - 8)
    }
    _ => ()
  }
}

///|
fn compute_layout_byte_bounds(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  layout : ArrayView[@vcode.Block],
) -> (Array[Int32], Array[Int64], Array[Bool]) raise X64EmitError {
  let block_layout_index = Array::make(function.block_count(), -1)
  for block_index, block in layout {
    block_layout_index[function.block_index(block).unwrap()] = block_index
  }
  let is_loop_header = Array::make(function.block_count(), false)
  for block_index, block in layout {
    let terminator = function.block_terminator(block).unwrap()
    let succ_count = function.instruction_successor_count(terminator)
    for s in 0..<succ_count {
      let raw_target = function
        .instruction_successor_target(terminator, s)
        .unwrap()
      let raw_id = function.block_index(raw_target).unwrap()
      if raw_id >= 0 &&
        block_layout_index[raw_id] >= 0 &&
        block_layout_index[raw_id] <= block_index {
        is_loop_header[raw_id] = true
      }
      let threaded = threaded_branch_target(function, allocation, raw_target)
      let threaded_id = function.block_index(threaded).unwrap()
      if threaded_id >= 0 &&
        block_layout_index[threaded_id] >= 0 &&
        block_layout_index[threaded_id] <= block_index {
        is_loop_header[threaded_id] = true
      }
    }
  }
  let layout_max_prefix = Array::make(layout.length() + 1, 0L)
  for block_index, block in layout {
    let block_id = function.block_index(block).unwrap()
    let mut block_bound = if block_index > 0 && is_loop_header[block_id] {
      15L
    } else {
      0L
    }
    for instruction in function.block_body_view(block) {
      let abi = is_abi_materialization(
        function.instruction(instruction).unwrap(),
      )
      block_bound = block_bound +
        edit_bytes_upper_bound(allocation, instruction, abi) +
        (if abi {
          32L
        } else {
          max_single_inst_bytes(function, allocation, block, instruction)
        })
    }
    let terminator = function.block_terminator(block).unwrap()
    block_bound = block_bound +
      edit_bytes_upper_bound(allocation, terminator, false) +
      max_single_inst_bytes(function, allocation, block, terminator)
    layout_max_prefix[block_index + 1] = layout_max_prefix[block_index] +
      block_bound
  }
  (block_layout_index, layout_max_prefix, is_loop_header)
}

///|
fn emit_verified_with_features(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  features~ : X64Features = X64Features::baseline(),
) -> (@code_object.UnlinkedCodeObject, Int32, X64Features) raise X64EmitError {
  let block_offsets = Array::make(function.block_count(), -1)
  let layout = function.emission_layout()
  let (block_layout_index, layout_max_prefix, is_loop_header) = compute_layout_byte_bounds(
    function, allocation, layout,
  )
  let buffer = CodeBuffer(
    features~,
    use_constant_pool=true,
    block_offsets~,
    block_layout_index~,
    layout_max_prefix~,
  )
  let sites = @vcode.CodeSites()
  let unwind : Array[@code_object.UnwindDirective] = []
  emit_prologue(buffer, frame, unwind)
  let mut prev_can_fallthrough = true
  let inputs = (function, allocation)
  for block_index, block in layout {
    let block_id = function.block_index(block).unwrap()
    if block_index > 0 && is_loop_header[block_id] {
      let pad = (16 - (buffer.position() & 15)) & 15
      if pad > 0 && (!prev_can_fallthrough || pad <= 7) {
        emit_canonical_nop(buffer, pad)
      }
    }
    buffer.current_layout_index = block_index
    block_offsets[block_id] = buffer.position()
    // ABI transfer groups borrow this one snapshot; never copy/search the block
    // again for each materialized argument or result.
    let body = function.block_body_view(block)
    for body_index, instruction in body {
      let abi_materialization = is_abi_materialization(
        function.instruction(instruction).unwrap(),
      )
      if !abi_materialization {
        emit_edits_at(buffer, function, allocation, frame, instruction, Before)
      }
      let instruction_offset = emit_instruction(
        buffer,
        inputs,
        frame,
        block,
        body,
        body_index,
        instruction,
        None,
      )
      record_instruction_metadata(
        buffer, function, allocation, frame, instruction, instruction_offset, sites,
      )
      if !abi_materialization {
        emit_edits_at(buffer, function, allocation, frame, instruction, After)
      }
    }
    let terminator = function.block_terminator(block).unwrap()
    let next_block = layout.get(block_index + 1)
    buffer.current_after_terminator_max = allocation
      .edits_at(terminator, After)
      .length() *
      40
    emit_edits_at(buffer, function, allocation, frame, terminator, Before)
    let terminator_offset = emit_instruction(
      buffer,
      inputs,
      frame,
      block,
      body,
      body.length(),
      terminator,
      next_block,
    )
    record_instruction_metadata(
      buffer, function, allocation, frame, terminator, terminator_offset, sites,
    )
    emit_edits_at(buffer, function, allocation, frame, terminator, After)
    prev_can_fallthrough = match function.instruction(terminator).unwrap() {
      Return
      | Trap(_)
      | TailCallDirect(_, _, _)
      | TailCallIndirect(_, _)
      | Switch(_, _) => false
      Jump => {
        let target = threaded_branch_target(
          function,
          allocation,
          function.instruction_successor_target(terminator, 0).unwrap(),
        )
        next_block == Some(target)
      }
      _ => true
    }
  }
  patch_branches(buffer, function, block_offsets)
  buffer.flush_constant_pool()
  let object = sites.build(
    X64,
    buffer.code,
    buffer.relocations,
    unwind,
    inline_data=buffer.inline_data,
  ) catch {
    error => raise InvalidCodeObject(cause=error)
  }
  (
    object,
    frame.frame_size() + buffer.transient_call_size,
    buffer.emitted_features,
  )
}

///|
fn emit_verified(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  features~ : X64Features = X64Features::baseline(),
) -> @code_object.UnlinkedCodeObject raise X64EmitError {
  emit_verified_with_features(function, allocation, frame, features~).0
}

///|
pub fn emit(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
) -> @code_object.UnlinkedCodeObject raise X64EmitError {
  verify_frame(function, allocation, frame) catch {
    error => raise InvalidFrame(cause=error)
  }
  emit_verified(function, allocation, frame)
}

///|
fn CodeBuffer::x86_emit_fma213(
  self : CodeBuffer,
  scalar~ : Bool,
  f64~ : Bool,
  operation : X64FloatTernary,
  destination : Int32,
  multiplier : Int32,
  addend : Int32,
) -> Unit {
  let r = (destination >> 3) & 1
  let b = (addend >> 3) & 1
  self.emit_byte(0xC4)
  self.emit_byte(((r ^ 1) << 7) | 0x40 | ((b ^ 1) << 5) | 0x02)
  self.emit_byte(
    (if f64 { 0x80 } else { 0 }) | (((multiplier & 15) ^ 15) << 3) | 0x01,
  )
  let opcode = match (operation, scalar) {
    (FusedMultiplyAdd, true) => 0xA9
    (FusedMultiplyAdd, false) => 0xA8
    (FusedMultiplySubtract, true) => 0xAB
    (FusedMultiplySubtract, false) => 0xAA
    (FusedNegatedMultiplyAdd, true) => 0xAD
    (FusedNegatedMultiplyAdd, false) => 0xAC
    (FusedNegatedMultiplySubtract, true) => 0xAF
    (FusedNegatedMultiplySubtract, false) => 0xAE
  }
  self.emit_byte(opcode)
  emit_modrm(self.encoder, 3, destination, addend)
}

///|
fn CodeBuffer::can_use_forward_rel8(
  self : CodeBuffer,
  target_block : Int32,
  remaining_in_block_max : Int32,
) -> Bool {
  if remaining_in_block_max > 120 ||
    self.current_layout_index < 0 ||
    target_block < 0 ||
    target_block >= self.block_layout_index.length() {
    return false
  }
  let target_layout = self.block_layout_index[target_block]
  if target_layout <= self.current_layout_index {
    return false
  }
  let intervening = self.layout_max_prefix[target_layout] -
    self.layout_max_prefix[self.current_layout_index + 1]
  remaining_in_block_max.to_int64() +
  self.current_after_terminator_max.to_int64() +
  intervening <=
  120L
}

///|
fn CodeBuffer::x86_emit_jmp_rel32(
  self : CodeBuffer,
  target_block : Int32,
  remaining_in_block_max~ : Int32 = 1000,
) -> Unit {
  if target_block >= 0 &&
    target_block < self.block_offsets.length() &&
    self.block_offsets[target_block] >= 0 {
    let short_delta = self.block_offsets[target_block] -
      (self.current_pos() + 2)
    if short_delta >= -128 && short_delta <= 127 {
      self.emit_byte(0xEB)
      self.emit_byte(short_delta)
      return
    }
  }
  if self.can_use_forward_rel8(target_block, remaining_in_block_max) {
    self.emit_byte(0xEB)
    let disp_offset = self.current_pos()
    self.emit_byte(0)
    let next_ip_offset = self.current_pos()
    self.add_x86_fixup(target_block, disp_offset, next_ip_offset, 8)
    return
  }
  // jmp rel32: E9 disp32
  self.emit_byte(0xE9)
  let disp_offset = self.current_pos()
  emit_u32_le(self.encoder, 0)
  let next_ip_offset = self.current_pos()
  self.add_x86_fixup(target_block, disp_offset, next_ip_offset, 32)
}

///|
fn CodeBuffer::x86_emit_jcc_rel32(
  self : CodeBuffer,
  cond : RawCondition,
  target_block : Int32,
  remaining_in_block_max~ : Int32 = 1000,
) -> Unit {
  if target_block >= 0 &&
    target_block < self.block_offsets.length() &&
    self.block_offsets[target_block] >= 0 {
    let short_delta = self.block_offsets[target_block] -
      (self.current_pos() + 2)
    if short_delta >= -128 && short_delta <= 127 {
      self.emit_byte(x86_cond_to_jcc_opcode(cond) - 0x10)
      self.emit_byte(short_delta)
      return
    }
  }
  if self.can_use_forward_rel8(target_block, remaining_in_block_max) {
    self.emit_byte(x86_cond_to_jcc_opcode(cond) - 0x10)
    let disp_offset = self.current_pos()
    self.emit_byte(0)
    let next_ip_offset = self.current_pos()
    self.add_x86_fixup(target_block, disp_offset, next_ip_offset, 8)
    return
  }
  // jcc rel32: 0F 8? disp32
  self.emit_byte(0x0F)
  self.emit_byte(x86_cond_to_jcc_opcode(cond))
  let disp_offset = self.current_pos()
  emit_u32_le(self.encoder, 0)
  let next_ip_offset = self.current_pos()
  self.add_x86_fixup(target_block, disp_offset, next_ip_offset, 32)
}
