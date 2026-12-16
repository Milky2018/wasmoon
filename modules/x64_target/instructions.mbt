///|
/// x86_64 instruction encoding helpers used by the target emitter.

///|
pub fn emit_u32_le(mc : CodeBuffer, v : Int32) -> Unit {
  mc.emit_byte(v & 255)
  mc.emit_byte((v >> 8) & 255)
  mc.emit_byte((v >> 16) & 255)
  mc.emit_byte((v >> 24) & 255)
}

///|
fn emit_u64_le(mc : CodeBuffer, v : Int64) -> Unit {
  // Emit in little-endian order.
  let mut x = v
  for _i in 0..<8 {
    mc.emit_byte((x & 0xFFL).to_int())
    x = x >> 8
  }
}

///|
pub fn emit_rex_w(mc : CodeBuffer, r : Int32, b : Int32) -> Unit {
  // REX prefix: 0100WRXB with W=1, X=0.
  let rex = 0x48 | ((r & 1) << 2) | (b & 1)
  mc.emit_byte(rex)
}

///|
fn emit_rex_w_rxb(mc : CodeBuffer, r : Int32, x : Int32, b : Int32) -> Unit {
  let rex = 0x48 | ((r & 1) << 2) | ((x & 1) << 1) | (b & 1)
  mc.emit_byte(rex)
}

///|
fn emit_rex(mc : CodeBuffer, r : Int32, b : Int32) -> Unit {
  // REX prefix without W bit (used by 32-bit GPR and some SSE encodings).
  let rex = 0x40 | ((r & 1) << 2) | (b & 1)
  mc.emit_byte(rex)
}

///|
fn emit_rex_rxb(mc : CodeBuffer, r : Int32, x : Int32, b : Int32) -> Unit {
  let rex = 0x40 | ((r & 1) << 2) | ((x & 1) << 1) | (b & 1)
  mc.emit_byte(rex)
}

///|
fn validate_reg_idx_0_15(kind : String, idx : Int32) -> Unit {
  guard idx >= 0 && idx < 16 else {
    abort("x86_64 encode: invalid \{kind} reg idx \{idx} (expected 0..15)")
  }
}

///|
pub fn emit_modrm(
  mc : CodeBuffer,
  mod_ : Int32,
  reg : Int32,
  rm : Int32,
) -> Unit {
  validate_reg_idx_0_15("modrm.reg", reg)
  validate_reg_idx_0_15("modrm.rm", rm)
  let b = ((mod_ & 3) << 6) | ((reg & 7) << 3) | (rm & 7)
  mc.emit_byte(b)
}

///|
fn emit_sib(
  mc : CodeBuffer,
  scale : Int32,
  index : Int32,
  base : Int32,
) -> Unit {
  validate_reg_idx_0_15("sib.index", index)
  validate_reg_idx_0_15("sib.base", base)
  let b = ((scale & 3) << 6) | ((index & 7) << 3) | (base & 7)
  mc.emit_byte(b)
}

///|
#inline
fn CodeBuffer::emit_legacy_prefix(
  self : CodeBuffer,
  prefix : Int32,
  reg : Int32,
  rm : Int32,
  wide : Bool,
) -> Unit {
  if prefix != 0 {
    self.emit_byte(prefix)
  }
  let r = (reg >> 3) & 1
  let b = (rm >> 3) & 1
  if wide {
    emit_rex_w(self, r, b)
  } else if r != 0 || b != 0 {
    emit_rex(self, r, b)
  }
}

///|
#inline
fn CodeBuffer::emit_legacy_opcode(
  self : CodeBuffer,
  prefix : Int32,
  escape : Int32,
  opcode : Int32,
  reg : Int32,
  rm : Int32,
  wide : Bool,
) -> Unit {
  self.emit_legacy_prefix(prefix, reg, rm, wide)
  self.emit_byte(0x0F)
  if escape != 0 {
    self.emit_byte(escape)
  }
  self.emit_byte(opcode)
}

///|
#inline
fn CodeBuffer::emit_legacy_rr(
  self : CodeBuffer,
  prefix : Int32,
  escape : Int32,
  opcode : Int32,
  reg : Int32,
  rm : Int32,
  wide : Bool,
) -> Unit {
  self.emit_legacy_opcode(prefix, escape, opcode, reg, rm, wide)
  emit_modrm(self, 3, reg, rm)
}

///|
fn CodeBuffer::emit_vex128_rrr(
  self : CodeBuffer,
  pp : Int32,
  map : Int32,
  opcode : Int32,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
) -> Unit {
  let r = (dst >> 3) & 1
  let b = (src2 >> 3) & 1
  if map == 1 && b == 0 {
    self.emit_byte(0xC5)
    self.emit_byte(((r ^ 1) << 7) | (((src1 & 15) ^ 15) << 3) | pp)
  } else {
    self.emit_byte(0xC4)
    self.emit_byte(((r ^ 1) << 7) | 0x40 | ((b ^ 1) << 5) | map)
    self.emit_byte((((src1 & 15) ^ 15) << 3) | pp)
  }
  self.emit_byte(opcode)
  emit_modrm(self, 3, dst, src2)
}

///|
#inline
fn CodeBuffer::emit_legacy_memory(
  self : CodeBuffer,
  prefix : Int32,
  escape : Int32,
  opcode : Int32,
  reg : Int32,
  base : Int32,
  disp : Int32,
  wide : Bool,
) -> Unit {
  self.emit_legacy_opcode(prefix, escape, opcode, reg, base, wide)
  self.emit_memory_operand(reg, base, disp)
}

///|
#inline
fn CodeBuffer::emit_legacy_indexed_prefix(
  self : CodeBuffer,
  prefix : Int32,
  reg : Int32,
  base : Int32,
  index : Int32,
  wide : Bool,
) -> Unit {
  if prefix != 0 {
    self.emit_byte(prefix)
  }
  let r = (reg >> 3) & 1
  let x = (index >> 3) & 1
  let b = (base >> 3) & 1
  if wide {
    emit_rex_w_rxb(self, r, x, b)
  } else if r != 0 || x != 0 || b != 0 {
    emit_rex_rxb(self, r, x, b)
  }
}

///|
#inline
fn CodeBuffer::emit_legacy_indexed_memory(
  self : CodeBuffer,
  prefix : Int32,
  escape : Int32,
  opcode : Int32,
  reg : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  wide : Bool,
) -> Unit {
  self.emit_legacy_indexed_prefix(prefix, reg, base, index, wide)
  self.emit_byte(0x0F)
  if escape != 0 {
    self.emit_byte(escape)
  }
  self.emit_byte(opcode)
  self.emit_indexed_memory_operand(reg, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_imm64(
  self : CodeBuffer,
  dst : Int32,
  imm : Int64,
) -> Unit {
  // mov r64, imm64: REX.W + B8+rd, imm64
  let b = (dst >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0xB8 + (dst & 7))
  emit_u64_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_add_r_imm8(
  self : CodeBuffer,
  dst : Int32,
  imm : Int32,
) -> Unit {
  // add r/m64, imm8: REX.W + 83 /0 ib (sign-extended imm8)
  let b = (dst >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0x83)
  // /0 in reg field.
  emit_modrm(self, 3, 0, dst)
  self.emit_byte(imm & 255)
}

///|
pub fn CodeBuffer::x86_emit_add_r_imm32(
  self : CodeBuffer,
  dst : Int32,
  imm : Int32,
) -> Unit {
  // add r/m64, imm32: REX.W + 81 /0 id (imm32 sign-extended to 64-bit).
  let b = (dst >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0x81)
  emit_modrm(self, 3, 0, dst)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_movsxd_r64_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movsxd r64, r/m32: REX.W + 63 /r
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  emit_rex_w(self, r, b)
  self.emit_byte(0x63)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r32_r8(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movsx r32, r/m8: 0F BE /r
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  if r != 0 || b != 0 || (src & 7) >= 4 {
    emit_rex(self, r, b)
  }
  self.emit_byte(0x0F)
  self.emit_byte(0xBE)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_r8(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movsx r64, r/m8: REX.W + 0F BE /r
  self.emit_legacy_rr(0, 0, 0xBE, dst, src, true)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r32_r16(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movsx r32, r/m16: 0F BF /r
  self.emit_legacy_rr(0, 0, 0xBF, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_r16(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movsx r64, r/m16: REX.W + 0F BF /r
  self.emit_legacy_rr(0, 0, 0xBF, dst, src, true)
}

///|
pub fn CodeBuffer::x86_emit_push_r64(self : CodeBuffer, reg : Int32) -> Unit {
  // push r64: 50+rd, with optional REX.B for r8-r15.
  let b = (reg >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0x50 + (reg & 7))
}

///|
pub fn CodeBuffer::x86_emit_pop_r64(self : CodeBuffer, reg : Int32) -> Unit {
  // pop r64: 58+rd, with optional REX.B for r8-r15.
  let b = (reg >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0x58 + (reg & 7))
}

///|
pub fn CodeBuffer::x86_emit_call_r64(self : CodeBuffer, reg : Int32) -> Unit {
  // call r/m64: FF /2
  let b = (reg >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xFF)
  // /2 in reg field.
  emit_modrm(self, 3, 2, reg)
}

///|
pub fn CodeBuffer::x86_emit_jmp_r64(self : CodeBuffer, reg : Int32) -> Unit {
  // jmp r/m64: FF /4
  let b = (reg >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xFF)
  // /4 in reg field.
  emit_modrm(self, 3, 4, reg)
}

///|
pub fn CodeBuffer::x86_emit_sub_rsp_imm32(
  self : CodeBuffer,
  imm : Int32,
) -> Unit {
  // sub rsp, imm32: 48 81 EC imm32
  self.emit_byte(0x48)
  self.emit_byte(0x81)
  self.emit_byte(0xEC)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_add_rsp_imm32(
  self : CodeBuffer,
  imm : Int32,
) -> Unit {
  // add rsp, imm32: 48 81 C4 imm32
  self.emit_byte(0x48)
  self.emit_byte(0x81)
  self.emit_byte(0xC4)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_sub_rsp_imm(self : CodeBuffer, imm : Int32) -> Unit {
  if imm >= -128 && imm <= 127 {
    self.x86_emit_gpr_imm(Sub, R64, 4, imm)
  } else {
    self.x86_emit_sub_rsp_imm32(imm)
  }
}

///|
pub fn CodeBuffer::x86_emit_add_rsp_imm(self : CodeBuffer, imm : Int32) -> Unit {
  if imm >= -128 && imm <= 127 {
    self.x86_emit_gpr_imm(Add, R64, 4, imm)
  } else {
    self.x86_emit_add_rsp_imm32(imm)
  }
}

///|
pub fn CodeBuffer::x86_emit_mov_r64_m64(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // mov r64, [base + disp32]: REX.W + 8B /r, modrm with mod=10 (disp32).
  self.emit_legacy_prefix(0, dst, base, true)
  self.emit_byte(0x8B)
  self.emit_memory_operand(dst, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_r32_m32(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // mov r32, [base + disp32]: 8B /r
  self.emit_legacy_prefix(0, dst, base, false)
  self.emit_byte(0x8B)
  self.emit_memory_operand(dst, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m64_r64(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  // mov [base + disp32], r64: REX.W + 89 /r, modrm with mod=10 (disp32).
  self.emit_legacy_prefix(0, src, base, true)
  self.emit_byte(0x89)
  self.emit_memory_operand(src, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m32_r32(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  // mov [base + disp32], r32: 89 /r
  self.emit_legacy_prefix(0, src, base, false)
  self.emit_byte(0x89)
  self.emit_memory_operand(src, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m8_r8(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  // mov r/m8, r8: 88 /r
  //
  // Low 8-bit register forms SPL/BPL/SIL/DIL require a REX prefix, so we emit
  // a REX prefix whenever the src reg needs it (or when selecting r8b-r15b).
  let r = (src >> 3) & 1
  let b = (base >> 3) & 1
  if r != 0 || b != 0 || (src & 7) >= 4 {
    emit_rex(self, r, b)
  }
  self.emit_byte(0x88)
  self.emit_memory_operand(src, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m16_r16(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  // mov r/m16, r16: 66 89 /r
  self.emit_legacy_prefix(0x66, src, base, false)
  self.emit_byte(0x89)
  self.emit_memory_operand(src, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m8_imm8(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  imm8 : Int32,
) -> Unit {
  self.emit_legacy_prefix(0, 0, base, false)
  self.emit_byte(0xC6)
  self.emit_memory_operand(0, base, disp)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_mov_m16_imm16(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  imm16 : Int32,
) -> Unit {
  self.emit_legacy_prefix(0x66, 0, base, false)
  self.emit_byte(0xC7)
  self.emit_memory_operand(0, base, disp)
  self.emit_byte(imm16 & 255)
  self.emit_byte((imm16 >> 8) & 255)
}

///|
pub fn CodeBuffer::x86_emit_mov_m32_imm32(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  imm32 : Int32,
) -> Unit {
  self.emit_legacy_prefix(0, 0, base, false)
  self.emit_byte(0xC7)
  self.emit_memory_operand(0, base, disp)
  emit_u32_le(self, imm32)
}

///|
pub fn CodeBuffer::x86_emit_mov_m64_imm32_sext(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  imm32 : Int32,
) -> Unit {
  self.emit_legacy_prefix(0, 0, base, true)
  self.emit_byte(0xC7)
  self.emit_memory_operand(0, base, disp)
  emit_u32_le(self, imm32)
}

///|
pub fn CodeBuffer::x86_emit_pslld_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pslld xmm, imm8: 66 0F 72 /6 ib
  self.emit_legacy_rr(0x66, 0, 0x72, 6, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psllq_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psllq xmm, imm8: 66 0F 73 /6 ib
  self.emit_legacy_rr(0x66, 0, 0x73, 6, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psllw_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psllw xmm, imm8: 66 0F 71 /6 ib
  self.emit_legacy_rr(0x66, 0, 0x71, 6, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psll_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // psll{w,d,q} xmm, xmm/m128: 66 0F F1/F2/F3 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    H16 => self.emit_byte(0xF1)
    S32 => self.emit_byte(0xF2)
    D64 => self.emit_byte(0xF3)
    _ => abort("x86_64 psll: unsupported lane size \{lane_size}")
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_psrl_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // psrl{w,d,q} xmm, xmm/m128: 66 0F D1/D2/D3 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    H16 => self.emit_byte(0xD1)
    S32 => self.emit_byte(0xD2)
    D64 => self.emit_byte(0xD3)
    _ => abort("x86_64 psrl: unsupported lane size \{lane_size}")
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_psra_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // psra{w,d} xmm, xmm/m128: 66 0F E1/E2 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    H16 => self.emit_byte(0xE1)
    S32 => self.emit_byte(0xE2)
    _ => abort("x86_64 psra: unsupported lane size \{lane_size}")
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_psrlw_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psrlw xmm, imm8: 66 0F 71 /2 ib
  self.emit_legacy_rr(0x66, 0, 0x71, 2, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psrad_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psrad xmm, imm8: 66 0F 72 /4 ib
  self.emit_legacy_rr(0x66, 0, 0x72, 4, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psraw_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psraw xmm, imm8: 66 0F 71 /4 ib
  self.emit_legacy_rr(0x66, 0, 0x71, 4, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_vex_psll_xmm_imm8(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpsll_imm.dst", dst_xmm)
  validate_reg_idx_0_15("vpsll_imm.src", src_xmm)
  let opcode = match lane_size {
    H16 => 0x71
    S32 => 0x72
    D64 => 0x73
    _ => abort("x86_64 vpsll_imm: unsupported lane size \{lane_size}")
  }
  self.emit_vex128_rrr(1, 1, opcode, 6, dst_xmm, src_xmm)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_vex_psrl_xmm_imm8(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpsrl_imm.dst", dst_xmm)
  validate_reg_idx_0_15("vpsrl_imm.src", src_xmm)
  let opcode = match lane_size {
    H16 => 0x71
    S32 => 0x72
    D64 => 0x73
    _ => abort("x86_64 vpsrl_imm: unsupported lane size \{lane_size}")
  }
  self.emit_vex128_rrr(1, 1, opcode, 2, dst_xmm, src_xmm)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_vex_psra_xmm_imm8(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpsra_imm.dst", dst_xmm)
  validate_reg_idx_0_15("vpsra_imm.src", src_xmm)
  let opcode = match lane_size {
    H16 => 0x71
    S32 => 0x72
    _ => abort("x86_64 vpsra_imm: unsupported lane size \{lane_size}")
  }
  self.emit_vex128_rrr(1, 1, opcode, 4, dst_xmm, src_xmm)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_cmpps_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // cmpps xmm, xmm/m128, imm8: 0F C2 /r ib
  self.emit_legacy_rr(0, 0, 0xC2, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_cmppd_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // cmppd xmm, xmm/m128, imm8: 66 0F C2 /r ib
  self.emit_legacy_rr(0x66, 0, 0xC2, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_roundps_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // roundps xmm, xmm/m128, imm8: 66 0F 3A 08 /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x08, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_roundpd_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // roundpd xmm, xmm/m128, imm8: 66 0F 3A 09 /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x09, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_roundss_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // roundss xmm, xmm/m32, imm8: 66 0F 3A 0A /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x0A, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_roundsd_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // roundsd xmm, xmm/m64, imm8: 66 0F 3A 0B /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x0B, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psrld_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psrld xmm, imm8: 66 0F 72 /2 ib
  self.emit_legacy_rr(0x66, 0, 0x72, 2, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_psrlq_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // psrlq xmm, imm8: 66 0F 73 /2 ib
  self.emit_legacy_rr(0x66, 0, 0x73, 2, dst_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_movss_xmm_m32(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movss xmm, m32: F3 0F 10 /r
  self.emit_legacy_memory(0xF3, 0, 0x10, dst_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movss_m32_xmm(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  // movss m32, xmm: F3 0F 11 /r
  self.emit_legacy_memory(0xF3, 0, 0x11, src_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movsd_m64_xmm(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  // movsd m64, xmm: F2 0F 11 /r
  self.emit_legacy_memory(0xF2, 0, 0x11, src_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movsd_xmm_m64(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movsd xmm, m64: F2 0F 10 /r
  self.emit_legacy_memory(0xF2, 0, 0x10, dst_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_pinsrq_xmm_r64_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
  imm8 : Int32,
) -> Unit {
  // pinsrq xmm, r/m64, imm8: 66 REX.W 0F 3A 22 /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x22, dst_xmm, src, true)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pinsrd_xmm_r32_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
  imm8 : Int32,
) -> Unit {
  // pinsrd xmm, r/m32, imm8: 66 0F 3A 22 /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x22, dst_xmm, src, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pinsrw_xmm_r32_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
  imm8 : Int32,
) -> Unit {
  // pinsrw xmm, r/m16, imm8: 66 0F C4 /r ib
  self.emit_legacy_rr(0x66, 0, 0xC4, dst_xmm, src, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pinsrb_xmm_r32_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
  imm8 : Int32,
) -> Unit {
  // pinsrb xmm, r/m8, imm8 (SSE4.1): 66 0F 3A 20 /r ib
  let r = (dst_xmm >> 3) & 1
  let b = (src >> 3) & 1
  self.emit_byte(0x66)
  // Low 8-bit register forms SPL/BPL/SIL/DIL require a REX prefix.
  if r != 0 || b != 0 || (src & 7) >= 4 {
    emit_rex(self, r, b)
  }
  self.emit_byte(0x0F)
  self.emit_byte(0x3A)
  self.emit_byte(0x20)
  emit_modrm(self, 3, dst_xmm, src)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_insertps_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // insertps xmm1, xmm2/m32, imm8 (SSE4.1): 66 0F 3A 21 /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x21, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_padd_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // padd{b,w,d,q}: 66 0F FC/FD/FE/D4 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    B8 => self.emit_byte(0xFC)
    H16 => self.emit_byte(0xFD)
    S32 => self.emit_byte(0xFE)
    D64 => self.emit_byte(0xD4)
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_psub_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // psub{b,w,d,q}: 66 0F F8/F9/FA/FB /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    B8 => self.emit_byte(0xF8)
    H16 => self.emit_byte(0xF9)
    S32 => self.emit_byte(0xFA)
    D64 => self.emit_byte(0xFB)
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_vex_padd_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src1_xmm : Int32,
  src2_xmm : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpadd.dst", dst_xmm)
  validate_reg_idx_0_15("vpadd.src1", src1_xmm)
  validate_reg_idx_0_15("vpadd.src2", src2_xmm)
  let opcode = match lane_size {
    B8 => 0xFC
    H16 => 0xFD
    S32 => 0xFE
    D64 => 0xD4
  }
  self.emit_vex128_rrr(1, 1, opcode, dst_xmm, src1_xmm, src2_xmm)
}

///|
pub fn CodeBuffer::x86_emit_vex_psub_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src1_xmm : Int32,
  src2_xmm : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpsub.dst", dst_xmm)
  validate_reg_idx_0_15("vpsub.src1", src1_xmm)
  validate_reg_idx_0_15("vpsub.src2", src2_xmm)
  let opcode = match lane_size {
    B8 => 0xF8
    H16 => 0xF9
    S32 => 0xFA
    D64 => 0xFB
  }
  self.emit_vex128_rrr(1, 1, opcode, dst_xmm, src1_xmm, src2_xmm)
}

///|
pub fn CodeBuffer::x86_emit_pcmpeq_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // pcmpeq{b,w,d,q}: 66 0F 74/75/76/38 29 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    B8 => {
      self.emit_byte(0x74)
      emit_modrm(self, 3, dst_xmm, src_xmm)
    }
    H16 => {
      self.emit_byte(0x75)
      emit_modrm(self, 3, dst_xmm, src_xmm)
    }
    S32 => {
      self.emit_byte(0x76)
      emit_modrm(self, 3, dst_xmm, src_xmm)
    }
    D64 => {
      self.emit_byte(0x38)
      self.emit_byte(0x29)
      emit_modrm(self, 3, dst_xmm, src_xmm)
    }
  }
}

///|
pub fn CodeBuffer::x86_emit_vex_pcmpeq_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src1_xmm : Int32,
  src2_xmm : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpcmpeq.dst", dst_xmm)
  validate_reg_idx_0_15("vpcmpeq.src1", src1_xmm)
  validate_reg_idx_0_15("vpcmpeq.src2", src2_xmm)
  let (map, opcode) = match lane_size {
    B8 => (1, 0x74)
    H16 => (1, 0x75)
    S32 => (1, 0x76)
    D64 => (2, 0x29)
  }
  self.emit_vex128_rrr(1, map, opcode, dst_xmm, src1_xmm, src2_xmm)
}

///|
pub fn CodeBuffer::x86_emit_pcmpgt_xmm_xmm(
  self : CodeBuffer,
  lane_size : RawLaneSize,
  dst_xmm : Int32,
  src_xmm : Int32,
) -> Unit {
  // pcmpgt{b,w,d}: 66 0F 64/65/66 /r
  self.emit_legacy_prefix(0x66, dst_xmm, src_xmm, false)
  self.emit_byte(0x0F)
  match lane_size {
    B8 => self.emit_byte(0x64)
    H16 => self.emit_byte(0x65)
    S32 => self.emit_byte(0x66)
    D64 => abort("x86_64 pcmpgt.i64: use emulation sequence instead")
  }
  emit_modrm(self, 3, dst_xmm, src_xmm)
}

///|
pub fn CodeBuffer::x86_emit_pshufd_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pshufd xmm1, xmm2/m128, imm8: 66 0F 70 /r ib
  self.emit_legacy_rr(0x66, 0, 0x70, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pshuflw_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pshuflw xmm1, xmm2/m128, imm8: F2 0F 70 /r ib
  self.emit_legacy_rr(0xF2, 0, 0x70, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_shufps_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // shufps xmm1, xmm2/m128, imm8: 0F C6 /r ib
  self.emit_legacy_rr(0, 0, 0xC6, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_shufpd_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // shufpd xmm1, xmm2/m128, imm8: 66 0F C6 /r ib
  self.emit_legacy_rr(0x66, 0, 0xC6, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_palignr_xmm_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // palignr xmm, xmm/m128, imm8 (SSSE3): 66 0F 3A 0F /r ib
  self.emit_legacy_rr(0x66, 0x3A, 0x0F, dst_xmm, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_vex_palignr_xmm_imm8(
  self : CodeBuffer,
  dst_xmm : Int32,
  src1_xmm : Int32,
  src2_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  validate_reg_idx_0_15("vpalignr.dst", dst_xmm)
  validate_reg_idx_0_15("vpalignr.src1", src1_xmm)
  validate_reg_idx_0_15("vpalignr.src2", src2_xmm)
  self.emit_vex128_rrr(1, 3, 0x0F, dst_xmm, src1_xmm, src2_xmm)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pextrb_r32_xmm_imm8(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pextrb r32, xmm, imm8 (SSE4.1): 66 0F 3A 14 /r ib
  // ModRM.reg encodes the XMM source; ModRM.r/m encodes the GPR destination.
  self.emit_legacy_rr(0x66, 0x3A, 0x14, src_xmm, dst, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pextrd_r32_xmm_imm8(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pextrd r32, xmm, imm8 (SSE4.1): 66 0F 3A 16 /r ib
  // ModRM.reg encodes the XMM source; ModRM.r/m encodes the GPR destination.
  self.emit_legacy_rr(0x66, 0x3A, 0x16, src_xmm, dst, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pextrq_r64_xmm_imm8(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pextrq r64, xmm, imm8 (SSE4.1): 66 REX.W 0F 3A 16 /r ib
  // ModRM.reg encodes the XMM source; ModRM.r/m encodes the GPR destination.
  self.emit_legacy_rr(0x66, 0x3A, 0x16, src_xmm, dst, true)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pextrw_r32_xmm_imm8(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
  imm8 : Int32,
) -> Unit {
  // pextrw r32, xmm, imm8 (SSE2): 66 0F C5 /r ib
  self.emit_legacy_rr(0x66, 0, 0xC5, dst, src_xmm, false)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_pmovmskb_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // pmovmskb r32, xmm: 66 0F D7 /r
  //
  // Note: Intel manual notes operand-size is 64-bit by default in 64-bit mode
  // but we only need 16 bits. Do not set REX.W.
  self.emit_legacy_rr(0x66, 0, 0xD7, dst, src_xmm, false)
}

///|
pub fn CodeBuffer::x86_emit_movmskps_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // movmskps r32, xmm: 0F 50 /r
  self.emit_legacy_rr(0, 0, 0x50, dst, src_xmm, false)
}

///|
pub fn CodeBuffer::x86_emit_movmskpd_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // movmskpd r32, xmm: 66 0F 50 /r
  self.emit_legacy_rr(0x66, 0, 0x50, dst, src_xmm, false)
}

///|
pub fn CodeBuffer::x86_emit_cvttss2si_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // cvttss2si r32, xmm: F3 0F 2C /r
  self.emit_legacy_rr(0xF3, 0, 0x2C, dst, src_xmm, false)
}

///|
pub fn CodeBuffer::x86_emit_cvttss2si_r64_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // cvttss2si r64, xmm: REX.W + F3 0F 2C /r
  self.emit_legacy_rr(0xF3, 0, 0x2C, dst, src_xmm, true)
}

///|
pub fn CodeBuffer::x86_emit_cvttsd2si_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // cvttsd2si r32, xmm: F2 0F 2C /r
  self.emit_legacy_rr(0xF2, 0, 0x2C, dst, src_xmm, false)
}

///|
pub fn CodeBuffer::x86_emit_cvttsd2si_r64_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // cvttsd2si r64, xmm: REX.W + F2 0F 2C /r
  self.emit_legacy_rr(0xF2, 0, 0x2C, dst, src_xmm, true)
}

///|
pub fn CodeBuffer::x86_emit_cvtsi2ss_xmm_r32(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // cvtsi2ss xmm, r/m32: F3 0F 2A /r
  self.emit_legacy_rr(0xF3, 0, 0x2A, dst_xmm, src, false)
}

///|
pub fn CodeBuffer::x86_emit_cvtsi2ss_xmm_r64(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // cvtsi2ss xmm, r/m64: REX.W + F3 0F 2A /r
  self.emit_legacy_rr(0xF3, 0, 0x2A, dst_xmm, src, true)
}

///|
pub fn CodeBuffer::x86_emit_cvtsi2sd_xmm_r32(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // cvtsi2sd xmm, r/m32: F2 0F 2A /r
  self.emit_legacy_rr(0xF2, 0, 0x2A, dst_xmm, src, false)
}

///|
pub fn CodeBuffer::x86_emit_cvtsi2sd_xmm_r64(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // cvtsi2sd xmm, r/m64: REX.W + F2 0F 2A /r
  self.emit_legacy_rr(0xF2, 0, 0x2A, dst_xmm, src, true)
}

///|
pub fn CodeBuffer::x86_emit_movdqu_m128_xmm(
  self : CodeBuffer,
  base : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  // movdqu m128, xmm: F3 0F 7F /r
  self.emit_legacy_memory(0xF3, 0, 0x7F, src_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movdqu_xmm_m128(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movdqu xmm, m128: F3 0F 6F /r
  self.emit_legacy_memory(0xF3, 0, 0x6F, dst_xmm, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_m8(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movsx r64, m8: REX.W + 0F BE /r
  self.emit_legacy_memory(0, 0, 0xBE, dst, base, disp, true)
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_m8(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movzx r32, m8: 0F B6 /r
  self.emit_legacy_memory(0, 0, 0xB6, dst, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_m16(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movsx r64, m16: REX.W + 0F BF /r
  self.emit_legacy_memory(0, 0, 0xBF, dst, base, disp, true)
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_m16(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movzx r32, m16: 0F B7 /r
  self.emit_legacy_memory(0, 0, 0xB7, dst, base, disp, false)
}

///|
pub fn CodeBuffer::x86_emit_movsxd_r64_m32(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  // movsxd r64, m32: REX.W + 63 /r
  self.emit_legacy_prefix(0, dst, base, true)
  self.emit_byte(0x63)
  self.emit_memory_operand(dst, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_ret(self : CodeBuffer) -> Unit {
  self.emit_byte(0xC3)
}

///|
/// Return and discard the argument area without clobbering result registers.
pub fn CodeBuffer::x86_emit_ret_pop(self : CodeBuffer, size : Int32) -> Unit {
  if size == 0 {
    self.x86_emit_ret()
  } else if size <= 0xffff {
    self.emit_byte(0xc2)
    self.emit_byte(size & 0xff)
    self.emit_byte(size >> 8)
  } else {
    // POP computes its destination after advancing RSP by eight bytes.
    // Place the return address at the original RSP + size for RET.
    self.emit_byte(0x8f)
    self.emit_memory_operand(0, 4, size - 8)
    self.x86_emit_add_rsp_imm32(size - 8)
    self.x86_emit_ret()
  }
}

///|
pub fn x86_cond_to_jcc_opcode(cond : RawCondition) -> Int32 {
  match cond {
    // Signed/unsigned conditions match the usual interpretation after CMP.
    RawEq => 0x84 // JE
    RawNe => 0x85 // JNE
    RawHs => 0x83 // JAE/JNB
    RawLo => 0x82 // JB
    RawPl => 0x89 // JNS
    RawVs => 0x80 // JO
    // Parity conditions (x86_64-only; used after UCOMIS*).
    RawPs => 0x8A // JP/JPE (parity set)
    RawPc => 0x8B // JNP/JPO (parity clear)
    RawHi => 0x87 // JA
    RawLs => 0x86 // JBE
    RawGe => 0x8D // JGE
    RawLt => 0x8C // JL
    RawGt => 0x8F // JG
    RawLe => 0x8E // JLE
    RawAl => abort("x86_64 jcc: AL is not a conditional branch")
  }
}

///|
pub fn CodeBuffer::x86_emit_setcc_r8(
  self : CodeBuffer,
  cond : RawCondition,
  dst : Int32,
) -> Unit {
  // setcc r/m8: 0F 90+cc /r
  //
  // Note: low 8-bit register forms SPL/BPL/SIL/DIL require a REX prefix. We
  // always emit a REX prefix when needed to select those forms or r8b-r15b.
  let opcode = x86_cond_to_jcc_opcode(cond) + 0x10 // 0x90+cc
  let b = (dst >> 3) & 1
  if b != 0 || (dst & 7) >= 4 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0x0F)
  self.emit_byte(opcode)
  emit_modrm(self, 3, 0, dst)
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_r8(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // movzx r32, r/m8: 0F B6 /r (modrm mod=11 for register source)
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  if r != 0 || b != 0 || (src & 7) >= 4 {
    emit_rex(self, r, b)
  }
  self.emit_byte(0x0F)
  self.emit_byte(0xB6)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_r16(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0, 0, 0xB7, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_cqo(self : CodeBuffer) -> Unit {
  // cqo: sign-extend rax into rdx:rax (64-bit)
  self.emit_byte(0x48)
  self.emit_byte(0x99)
}

///|
pub fn CodeBuffer::x86_emit_cdq(self : CodeBuffer) -> Unit {
  // cdq: sign-extend eax into edx:eax (32-bit)
  self.emit_byte(0x99)
}

///|
pub fn CodeBuffer::x86_emit_idiv_r64(
  self : CodeBuffer,
  divisor : Int32,
) -> Unit {
  // idiv r/m64: REX.W + F7 /7
  let b = (divisor >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 7, divisor)
}

///|
pub fn CodeBuffer::x86_emit_idiv_r32(
  self : CodeBuffer,
  divisor : Int32,
) -> Unit {
  // idiv r/m32: F7 /7
  let b = (divisor >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 7, divisor)
}

///|
pub fn CodeBuffer::x86_emit_div_r64(self : CodeBuffer, divisor : Int32) -> Unit {
  // div r/m64: REX.W + F7 /6
  let b = (divisor >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 6, divisor)
}

///|
pub fn CodeBuffer::x86_emit_div_r32(self : CodeBuffer, divisor : Int32) -> Unit {
  // div r/m32: F7 /6
  let b = (divisor >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 6, divisor)
}

///|
pub fn CodeBuffer::x86_emit_mul_r64(self : CodeBuffer, src : Int32) -> Unit {
  // mul r/m64: REX.W + F7 /4
  let b = (src >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 4, src)
}

///|
pub fn CodeBuffer::x86_emit_mul_r32(self : CodeBuffer, src : Int32) -> Unit {
  let b = (src >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 4, src)
}

///|
pub fn CodeBuffer::x86_emit_imul1_r64(self : CodeBuffer, src : Int32) -> Unit {
  // imul r/m64 (one-operand): REX.W + F7 /5
  let b = (src >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 5, src)
}

///|
pub fn CodeBuffer::x86_emit_imul1_r32(self : CodeBuffer, src : Int32) -> Unit {
  let b = (src >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0xF7)
  emit_modrm(self, 3, 5, src)
}

///|
pub fn CodeBuffer::x86_emit_cmp_r_imm32(
  self : CodeBuffer,
  reg : Int32,
  imm : Int32,
) -> Unit {
  // cmp r/m64, imm32: REX.W + 81 /7 id
  let b = (reg >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0x81)
  emit_modrm(self, 3, 7, reg)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_cmp_r32_imm32(
  self : CodeBuffer,
  reg : Int32,
  imm : Int32,
) -> Unit {
  // cmp r/m32, imm32: 81 /7 id
  let b = (reg >> 3) & 1
  if b != 0 {
    emit_rex(self, 0, b)
  }
  self.emit_byte(0x81)
  emit_modrm(self, 3, 7, reg)
  emit_u32_le(self, imm)
}

///|
pub fn CodeBuffer::x86_emit_and_r_imm8_sxb64(
  self : CodeBuffer,
  reg : Int32,
  imm8 : Int32,
) -> Unit {
  // and r/m64, imm8: REX.W + 83 /4 ib (imm8 sign-extended)
  let b = (reg >> 3) & 1
  emit_rex_w(self, 0, b)
  self.emit_byte(0x83)
  emit_modrm(self, 3, 4, reg)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_cmovcc_rr(
  self : CodeBuffer,
  cond : RawCondition,
  dst : Int32,
  src : Int32,
) -> Unit {
  // cmovcc r64, r/m64: REX.W + 0F 40+cc /r
  let cc = x86_cond_to_jcc_opcode(cond) & 15
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  emit_rex_w(self, r, b)
  self.emit_byte(0x0F)
  self.emit_byte(0x40 + cc)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_cmovcc_rr32(
  self : CodeBuffer,
  cond : RawCondition,
  dst : Int32,
  src : Int32,
) -> Unit {
  // cmovcc r32, r/m32: 0F 40+cc /r
  let cc = x86_cond_to_jcc_opcode(cond) & 15
  let r = (dst >> 3) & 1
  let b = (src >> 3) & 1
  if r != 0 || b != 0 {
    emit_rex(self, r, b)
  }
  self.emit_byte(0x0F)
  self.emit_byte(0x40 + cc)
  emit_modrm(self, 3, dst, src)
}

///|
pub fn CodeBuffer::x86_emit_movd_r32_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // movd r/m32, xmm: 66 0F 7E /r
  self.emit_legacy_rr(0x66, 0, 0x7E, src_xmm, dst, false)
}

///|
pub fn CodeBuffer::x86_emit_movd_xmm_r32(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // movd xmm, r/m32: 66 0F 6E /r
  self.emit_legacy_rr(0x66, 0, 0x6E, dst_xmm, src, false)
}

///|
pub fn CodeBuffer::x86_emit_movq_r64_xmm(
  self : CodeBuffer,
  dst : Int32,
  src_xmm : Int32,
) -> Unit {
  // movq r/m64, xmm: REX.W + 66 0F 7E /r
  self.emit_legacy_rr(0x66, 0, 0x7E, src_xmm, dst, true)
}

///|
pub fn CodeBuffer::x86_emit_movq_xmm_r64(
  self : CodeBuffer,
  dst_xmm : Int32,
  src : Int32,
) -> Unit {
  // movq xmm, r/m64: REX.W + 66 0F 6E /r
  self.emit_legacy_rr(0x66, 0, 0x6E, dst_xmm, src, true)
}

///|
pub fn CodeBuffer::x86_emit_bsf_r32_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // bsf r32, r/m32: 0F BC /r
  self.emit_legacy_rr(0, 0, 0xBC, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_bsf_r64_r64(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // bsf r64, r/m64: REX.W 0F BC /r
  self.emit_legacy_rr(0, 0, 0xBC, dst, src, true)
}

///|
pub fn CodeBuffer::x86_emit_bsr_r32_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // bsr r32, r/m32: 0F BD /r
  self.emit_legacy_rr(0, 0, 0xBD, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_bsr_r64_r64(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  // bsr r64, r/m64: REX.W 0F BD /r
  self.emit_legacy_rr(0, 0, 0xBD, dst, src, true)
}

///|
/// Emit a trap instruction with a 16-bit payload.
///
/// Encoding: INT3 (0xCC) followed by imm16 (little-endian). The embedding trap
/// handler owns the payload policy.
pub fn CodeBuffer::x86_emit_trap_imm16(
  self : CodeBuffer,
  imm16 : Int32,
) -> Unit {
  self.emit_byte(0xCC)
  self.emit_byte(imm16 & 255)
  self.emit_byte((imm16 >> 8) & 255)
}

///|
fn CodeBuffer::x86_emit_atomic_memory_prefix(
  self : CodeBuffer,
  width : X64AccessWidth,
  reg : Int32,
  base : Int32,
) -> Unit {
  if width == W16 {
    self.emit_byte(0x66)
  }
  let r = (reg >> 3) & 1
  let b = (base >> 3) & 1
  if width == W64 {
    emit_rex_w(self, r, b)
  } else if r != 0 || b != 0 || (width == W8 && (reg & 7) >= 4) {
    emit_rex(self, r, b)
  }
}

///|
#inline
fn CodeBuffer::emit_memory_operand(
  self : CodeBuffer,
  reg : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  if disp == 0 && (base & 7) != 5 {
    emit_modrm(self, 0, reg, base)
    if (base & 7) == 4 {
      // SIB is required for rsp/r12 bases, including zero displacements.
      emit_sib(self, 0, 4, base)
    }
  } else if disp >= -128 && disp <= 127 {
    emit_modrm(self, 1, reg, base)
    if (base & 7) == 4 {
      emit_sib(self, 0, 4, base)
    }
    self.emit_byte(disp & 255)
  } else {
    emit_modrm(self, 2, reg, base)
    if (base & 7) == 4 {
      emit_sib(self, 0, 4, base)
    }
    emit_u32_le(self, disp)
  }
}

///|
#inline
fn CodeBuffer::emit_indexed_memory_operand(
  self : CodeBuffer,
  reg : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  guard index != 4 else {
    abort("x86_64 encode: rsp (4) cannot be used as a SIB index register")
  }
  guard scale >= 0 && scale <= 3 else {
    abort("x86_64 encode: invalid SIB scale \{scale} (expected 0..3)")
  }
  if disp == 0 && (base & 7) != 5 {
    emit_modrm(self, 0, reg, 4)
    emit_sib(self, scale, index, base)
  } else if disp >= -128 && disp <= 127 {
    emit_modrm(self, 1, reg, 4)
    emit_sib(self, scale, index, base)
    self.emit_byte(disp & 255)
  } else {
    emit_modrm(self, 2, reg, 4)
    emit_sib(self, scale, index, base)
    emit_u32_le(self, disp)
  }
}

///|
pub fn CodeBuffer::x86_emit_lea_disp(
  self : CodeBuffer,
  width : GprEncodingWidth,
  dst : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_prefix(0, dst, base, width is R64)
  self.emit_byte(0x8D)
  self.emit_memory_operand(dst, base, disp)
}

///|
pub fn CodeBuffer::x86_emit_lea_indexed(
  self : CodeBuffer,
  width : GprEncodingWidth,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, dst, base, index, width is R64)
  self.emit_byte(0x8D)
  self.emit_indexed_memory_operand(dst, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_r64_m64_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, dst, base, index, true)
  self.emit_byte(0x8B)
  self.emit_indexed_memory_operand(dst, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_r32_m32_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, dst, base, index, false)
  self.emit_byte(0x8B)
  self.emit_indexed_memory_operand(dst, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m64_r64_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, src, base, index, true)
  self.emit_byte(0x89)
  self.emit_indexed_memory_operand(src, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m32_r32_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, src, base, index, false)
  self.emit_byte(0x89)
  self.emit_indexed_memory_operand(src, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m16_r16_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0x66, src, base, index, false)
  self.emit_byte(0x89)
  self.emit_indexed_memory_operand(src, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m8_r8_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src : Int32,
) -> Unit {
  let r = (src >> 3) & 1
  let x = (index >> 3) & 1
  let b = (base >> 3) & 1
  if r != 0 || x != 0 || b != 0 || (src & 7) >= 4 {
    emit_rex_rxb(self, r, x, b)
  }
  self.emit_byte(0x88)
  self.emit_indexed_memory_operand(src, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_mov_m8_imm8_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  imm8 : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, 0, base, index, false)
  self.emit_byte(0xC6)
  self.emit_indexed_memory_operand(0, base, index, scale, disp)
  self.emit_byte(imm8 & 255)
}

///|
pub fn CodeBuffer::x86_emit_mov_m16_imm16_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  imm16 : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0x66, 0, base, index, false)
  self.emit_byte(0xC7)
  self.emit_indexed_memory_operand(0, base, index, scale, disp)
  self.emit_byte(imm16 & 255)
  self.emit_byte((imm16 >> 8) & 255)
}

///|
pub fn CodeBuffer::x86_emit_mov_m32_imm32_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  imm32 : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, 0, base, index, false)
  self.emit_byte(0xC7)
  self.emit_indexed_memory_operand(0, base, index, scale, disp)
  emit_u32_le(self, imm32)
}

///|
pub fn CodeBuffer::x86_emit_mov_m64_imm32_sext_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  imm32 : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, 0, base, index, true)
  self.emit_byte(0xC7)
  self.emit_indexed_memory_operand(0, base, index, scale, disp)
  emit_u32_le(self, imm32)
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_m8_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0, 0, 0xBE, dst, base, index, scale, disp, true,
  )
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_m8_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0, 0, 0xB6, dst, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movsx_r64_m16_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0, 0, 0xBF, dst, base, index, scale, disp, true,
  )
}

///|
pub fn CodeBuffer::x86_emit_movzx_r32_m16_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0, 0, 0xB7, dst, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movsxd_r64_m32_indexed(
  self : CodeBuffer,
  dst : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_prefix(0, dst, base, index, true)
  self.emit_byte(0x63)
  self.emit_indexed_memory_operand(dst, base, index, scale, disp)
}

///|
pub fn CodeBuffer::x86_emit_movss_xmm_m32_indexed(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF3, 0, 0x10, dst_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movss_m32_xmm_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF3, 0, 0x11, src_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movsd_xmm_m64_indexed(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF2, 0, 0x10, dst_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movsd_m64_xmm_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF2, 0, 0x11, src_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movdqu_xmm_m128_indexed(
  self : CodeBuffer,
  dst_xmm : Int32,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF3, 0, 0x6F, dst_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_movdqu_m128_xmm_indexed(
  self : CodeBuffer,
  base : Int32,
  index : Int32,
  scale : Int32,
  disp : Int32,
  src_xmm : Int32,
) -> Unit {
  self.emit_legacy_indexed_memory(
    0xF3, 0, 0x7F, src_xmm, base, index, scale, disp, false,
  )
}

///|
pub fn CodeBuffer::x86_emit_lock_xadd(
  self : CodeBuffer,
  width : X64AccessWidth,
  base : Int32,
  reg : Int32,
) -> Unit {
  self.emit_byte(0xF0)
  self.x86_emit_atomic_memory_prefix(width, reg, base)
  self.emit_byte(0x0F)
  self.emit_byte(if width == W8 { 0xC0 } else { 0xC1 })
  self.emit_memory_operand(reg, base, 0)
}

///|
pub fn CodeBuffer::x86_emit_xchg_memory(
  self : CodeBuffer,
  width : X64AccessWidth,
  base : Int32,
  reg : Int32,
) -> Unit {
  self.x86_emit_atomic_memory_prefix(width, reg, base)
  self.emit_byte(if width == W8 { 0x86 } else { 0x87 })
  self.emit_memory_operand(reg, base, 0)
}

///|
pub fn CodeBuffer::x86_emit_lock_cmpxchg(
  self : CodeBuffer,
  width : X64AccessWidth,
  base : Int32,
  replacement : Int32,
) -> Unit {
  self.emit_byte(0xF0)
  self.x86_emit_atomic_memory_prefix(width, replacement, base)
  self.emit_byte(0x0F)
  self.emit_byte(if width == W8 { 0xB0 } else { 0xB1 })
  self.emit_memory_operand(replacement, base, 0)
}

///|
pub fn CodeBuffer::x86_emit_mfence(self : CodeBuffer) -> Unit {
  self.emit_byte(0x0F)
  self.emit_byte(0xAE)
  self.emit_byte(0xF0)
}

///|
pub fn CodeBuffer::x86_emit_popcnt_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xB8, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_popcnt_r64(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xB8, dst, src, true)
}

///|
pub fn CodeBuffer::x86_emit_lzcnt_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xBD, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_lzcnt_r64(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xBD, dst, src, true)
}

///|
pub fn CodeBuffer::x86_emit_tzcnt_r32(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xBC, dst, src, false)
}

///|
pub fn CodeBuffer::x86_emit_tzcnt_r64(
  self : CodeBuffer,
  dst : Int32,
  src : Int32,
) -> Unit {
  self.emit_legacy_rr(0xF3, 0, 0xBC, dst, src, true)
}

///|
fn CodeBuffer::emit_rip_xmm_load(
  self : CodeBuffer,
  prefix : Int32,
  opcode : Int32,
  dst_xmm : Int32,
) -> Int32 {
  validate_reg_idx_0_15("rip_xmm.dst", dst_xmm)
  self.emit_byte(prefix)
  if dst_xmm >> 3 != 0 {
    self.emit_byte(0x44)
  }
  self.emit_byte(0x0F)
  self.emit_byte(opcode)
  emit_modrm(self, 0, dst_xmm, 5)
  let disp_offset = self.position()
  emit_u32_le(self, 0)
  disp_offset
}

///|
fn CodeBuffer::emit_vex128_rip_xmm_load(
  self : CodeBuffer,
  pp : Int32,
  opcode : Int32,
  dst_xmm : Int32,
) -> Int32 {
  validate_reg_idx_0_15("vex_rip_xmm.dst", dst_xmm)
  let r = (dst_xmm >> 3) & 1
  self.emit_byte(0xC5)
  self.emit_byte(((r ^ 1) << 7) | 0x78 | (pp & 3))
  self.emit_byte(opcode)
  emit_modrm(self, 0, dst_xmm, 5)
  let disp_offset = self.position()
  emit_u32_le(self, 0)
  disp_offset
}

///|
/// Emit `movdqu dst_xmm, [rip + disp32]` and return the byte offset of `disp32`.
pub fn CodeBuffer::x86_emit_movdqu_xmm_rip(
  self : CodeBuffer,
  dst_xmm : Int32,
) -> Int32 {
  self.emit_rip_xmm_load(0xF3, 0x6F, dst_xmm)
}

///|
/// Emit AVX `vmovdqu dst_xmm, [rip + disp32]` and return the byte offset of `disp32`.
pub fn CodeBuffer::x86_emit_vmovdqu_xmm_rip(
  self : CodeBuffer,
  dst_xmm : Int32,
) -> Int32 {
  self.emit_vex128_rip_xmm_load(2, 0x6F, dst_xmm)
}
