///|
/// Legacy SSE register-to-register opcodes. Each entry selects its mandatory
/// prefix and opcode map; register extension is encoded by the shared REX path.
pub(all) enum XmmRegisterOp {
  Movaps
  Minps
  Minpd
  Maxps
  Maxpd
  Subps
  Subpd
  Addps
  Addpd
  Mulps
  Mulpd
  Divps
  Divpd
  Sqrtps
  Sqrtpd
  Movss
  Movsd
  Movlhps
  Unpcklps
  Ucomiss
  Ucomisd
  Ptest
  Pcmpeqd
  Pcmpeqq
  Pand
  Por
  Pxor
  Pandn
  Phaddw
  Pmullw
  Pmulld
  Paddusb
  Paddsb
  Paddsw
  Paddusw
  Psubsb
  Psubsw
  Psubusb
  Psubusw
  Pavgb
  Pavgw
  Pminub
  Pmaxub
  Pminsw
  Pmaxsw
  Pminsb
  Pmaxsb
  Pminuw
  Pmaxuw
  Pminsd
  Pmaxsd
  Pminud
  Pmaxud
  Pabsb
  Pabsw
  Pabsd
  Pmovsxbw
  Pmovzxbw
  Pmovsxwd
  Pmovzxwd
  Pmovsxdq
  Pmovzxdq
  Pshufb
  Punpcklbw
  Punpckhbw
  Packsswb
  Packuswb
  Packssdw
  Packusdw
  Pmaddwd
  Pmaddubsw
  Pmulhrsw
  Xorpd
  Xorps
  Subss
  Subsd
  Addss
  Addsd
  Minss
  Minsd
  Maxss
  Maxsd
  Mulss
  Mulsd
  Divss
  Divsd
  Sqrtss
  Sqrtsd
  Andps
  Andnps
  Andpd
  Andnpd
  Orps
  Orpd
  Cvtss2sd
  Cvtsd2ss
  Cvtdq2ps
  Cvttps2dq
  Cvttpd2dq
  Cvtdq2pd
  Cvtps2pd
  Cvtpd2ps
}

///|
fn xmm_register_spec(operation : XmmRegisterOp) -> (Int32, Int32, Int32) {
  match operation {
    Movaps => (0, 0, 0x28)
    Minps => (0, 0, 0x5D)
    Minpd => (0x66, 0, 0x5D)
    Maxps => (0, 0, 0x5F)
    Maxpd => (0x66, 0, 0x5F)
    Subps => (0, 0, 0x5C)
    Subpd => (0x66, 0, 0x5C)
    Addps => (0, 0, 0x58)
    Addpd => (0x66, 0, 0x58)
    Mulps => (0, 0, 0x59)
    Mulpd => (0x66, 0, 0x59)
    Divps => (0, 0, 0x5E)
    Divpd => (0x66, 0, 0x5E)
    Sqrtps => (0, 0, 0x51)
    Sqrtpd => (0x66, 0, 0x51)
    Movss => (0xF3, 0, 0x10)
    Movsd => (0xF2, 0, 0x10)
    Movlhps => (0, 0, 0x16)
    Unpcklps => (0, 0, 0x14)
    Ucomiss => (0, 0, 0x2E)
    Ucomisd => (0x66, 0, 0x2E)
    Ptest => (0x66, 0x38, 0x17)
    Pcmpeqd => (0x66, 0, 0x76)
    Pcmpeqq => (0x66, 0x38, 0x29)
    Pand => (0x66, 0, 0xDB)
    Por => (0x66, 0, 0xEB)
    Pxor => (0x66, 0, 0xEF)
    Pandn => (0x66, 0, 0xDF)
    Phaddw => (0x66, 0x38, 0x01)
    Pmullw => (0x66, 0, 0xD5)
    Pmulld => (0x66, 0x38, 0x40)
    Paddusb => (0x66, 0, 0xDC)
    Paddsb => (0x66, 0, 0xEC)
    Paddsw => (0x66, 0, 0xED)
    Paddusw => (0x66, 0, 0xDD)
    Psubsb => (0x66, 0, 0xE8)
    Psubsw => (0x66, 0, 0xE9)
    Psubusb => (0x66, 0, 0xD8)
    Psubusw => (0x66, 0, 0xD9)
    Pavgb => (0x66, 0, 0xE0)
    Pavgw => (0x66, 0, 0xE3)
    Pminub => (0x66, 0, 0xDA)
    Pmaxub => (0x66, 0, 0xDE)
    Pminsw => (0x66, 0, 0xEA)
    Pmaxsw => (0x66, 0, 0xEE)
    Pminsb => (0x66, 0x38, 0x38)
    Pmaxsb => (0x66, 0x38, 0x3C)
    Pminuw => (0x66, 0x38, 0x3A)
    Pmaxuw => (0x66, 0x38, 0x3E)
    Pminsd => (0x66, 0x38, 0x39)
    Pmaxsd => (0x66, 0x38, 0x3D)
    Pminud => (0x66, 0x38, 0x3B)
    Pmaxud => (0x66, 0x38, 0x3F)
    Pabsb => (0x66, 0x38, 0x1C)
    Pabsw => (0x66, 0x38, 0x1D)
    Pabsd => (0x66, 0x38, 0x1E)
    Pmovsxbw => (0x66, 0x38, 0x20)
    Pmovzxbw => (0x66, 0x38, 0x30)
    Pmovsxwd => (0x66, 0x38, 0x23)
    Pmovzxwd => (0x66, 0x38, 0x33)
    Pmovsxdq => (0x66, 0x38, 0x25)
    Pmovzxdq => (0x66, 0x38, 0x35)
    Pshufb => (0x66, 0x38, 0x00)
    Punpcklbw => (0x66, 0, 0x60)
    Punpckhbw => (0x66, 0, 0x68)
    Packsswb => (0x66, 0, 0x63)
    Packuswb => (0x66, 0, 0x67)
    Packssdw => (0x66, 0, 0x6B)
    Packusdw => (0x66, 0x38, 0x2B)
    Pmaddwd => (0x66, 0, 0xF5)
    Pmaddubsw => (0x66, 0x38, 0x04)
    Pmulhrsw => (0x66, 0x38, 0x0B)
    Xorpd => (0x66, 0, 0x57)
    Xorps => (0, 0, 0x57)
    Subss => (0xF3, 0, 0x5C)
    Subsd => (0xF2, 0, 0x5C)
    Addss => (0xF3, 0, 0x58)
    Addsd => (0xF2, 0, 0x58)
    Minss => (0xF3, 0, 0x5D)
    Minsd => (0xF2, 0, 0x5D)
    Maxss => (0xF3, 0, 0x5F)
    Maxsd => (0xF2, 0, 0x5F)
    Mulss => (0xF3, 0, 0x59)
    Mulsd => (0xF2, 0, 0x59)
    Divss => (0xF3, 0, 0x5E)
    Divsd => (0xF2, 0, 0x5E)
    Sqrtss => (0xF3, 0, 0x51)
    Sqrtsd => (0xF2, 0, 0x51)
    Andps => (0, 0, 0x54)
    Andnps => (0, 0, 0x55)
    Andpd => (0x66, 0, 0x54)
    Andnpd => (0x66, 0, 0x55)
    Orps => (0, 0, 0x56)
    Orpd => (0x66, 0, 0x56)
    Cvtss2sd => (0xF3, 0, 0x5A)
    Cvtsd2ss => (0xF2, 0, 0x5A)
    Cvtdq2ps => (0, 0, 0x5B)
    Cvttps2dq => (0xF3, 0, 0x5B)
    Cvttpd2dq => (0x66, 0, 0xE6)
    Cvtdq2pd => (0xF3, 0, 0xE6)
    Cvtps2pd => (0, 0, 0x5A)
    Cvtpd2ps => (0x66, 0, 0x5A)
  }
}

///|
pub fn CodeBuffer::x86_emit_xmm(
  self : CodeBuffer,
  operation : XmmRegisterOp,
  dst : Int32,
  src : Int32,
) -> Unit {
  let (prefix, escape, opcode) = xmm_register_spec(operation)
  self.emit_legacy_rr(prefix, escape, opcode, dst, src, false)
}

///|
/// 128-bit AVX VEX 3-operand XMM register operations (`dst = op(src1, src2)` via
/// `VEX.NDS.128` / `VEX.NDS.LIG`). Two-operand opcodes that reserve `VEX.vvvv`
/// as `1111b` (such as `vmovaps`, `vucomiss`, `vsqrtps`, `vpabs*`, `vpmovsx*`,
/// `vpmovzx*`, and packed conversions) are intentionally excluded so invalid
/// encodings cannot be constructed through this API.
pub(all) enum VexXmmBinaryOp {
  Minps
  Minpd
  Maxps
  Maxpd
  Subps
  Subpd
  Addps
  Addpd
  Mulps
  Mulpd
  Divps
  Divpd
  Movlhps
  Unpcklps
  Pcmpeqd
  Pcmpeqq
  Pand
  Por
  Pxor
  Pandn
  Phaddw
  Pmullw
  Pmulld
  Paddusb
  Paddsb
  Paddsw
  Paddusw
  Psubsb
  Psubsw
  Psubusb
  Psubusw
  Pavgb
  Pavgw
  Pminub
  Pmaxub
  Pminsw
  Pmaxsw
  Pminsb
  Pmaxsb
  Pminuw
  Pmaxuw
  Pminsd
  Pmaxsd
  Pminud
  Pmaxud
  Pshufb
  Punpcklbw
  Punpckhbw
  Packsswb
  Packuswb
  Packssdw
  Packusdw
  Pmaddwd
  Pmaddubsw
  Pmulhrsw
  Xorpd
  Xorps
  Subss
  Subsd
  Addss
  Addsd
  Minss
  Minsd
  Maxss
  Maxsd
  Mulss
  Mulsd
  Divss
  Divsd
  Andps
  Andnps
  Andpd
  Andnpd
  Orps
  Orpd
}

///|
pub fn VexXmmBinaryOp::to_legacy(self : VexXmmBinaryOp) -> XmmRegisterOp {
  match self {
    Minps => Minps
    Minpd => Minpd
    Maxps => Maxps
    Maxpd => Maxpd
    Subps => Subps
    Subpd => Subpd
    Addps => Addps
    Addpd => Addpd
    Mulps => Mulps
    Mulpd => Mulpd
    Divps => Divps
    Divpd => Divpd
    Movlhps => Movlhps
    Unpcklps => Unpcklps
    Pcmpeqd => Pcmpeqd
    Pcmpeqq => Pcmpeqq
    Pand => Pand
    Por => Por
    Pxor => Pxor
    Pandn => Pandn
    Phaddw => Phaddw
    Pmullw => Pmullw
    Pmulld => Pmulld
    Paddusb => Paddusb
    Paddsb => Paddsb
    Paddsw => Paddsw
    Paddusw => Paddusw
    Psubsb => Psubsb
    Psubsw => Psubsw
    Psubusb => Psubusb
    Psubusw => Psubusw
    Pavgb => Pavgb
    Pavgw => Pavgw
    Pminub => Pminub
    Pmaxub => Pmaxub
    Pminsw => Pminsw
    Pmaxsw => Pmaxsw
    Pminsb => Pminsb
    Pmaxsb => Pmaxsb
    Pminuw => Pminuw
    Pmaxuw => Pmaxuw
    Pminsd => Pminsd
    Pmaxsd => Pmaxsd
    Pminud => Pminud
    Pmaxud => Pmaxud
    Pshufb => Pshufb
    Punpcklbw => Punpcklbw
    Punpckhbw => Punpckhbw
    Packsswb => Packsswb
    Packuswb => Packuswb
    Packssdw => Packssdw
    Packusdw => Packusdw
    Pmaddwd => Pmaddwd
    Pmaddubsw => Pmaddubsw
    Pmulhrsw => Pmulhrsw
    Xorpd => Xorpd
    Xorps => Xorps
    Subss => Subss
    Subsd => Subsd
    Addss => Addss
    Addsd => Addsd
    Minss => Minss
    Minsd => Minsd
    Maxss => Maxss
    Maxsd => Maxsd
    Mulss => Mulss
    Mulsd => Mulsd
    Divss => Divss
    Divsd => Divsd
    Andps => Andps
    Andnps => Andnps
    Andpd => Andpd
    Andnpd => Andnpd
    Orps => Orps
    Orpd => Orpd
  }
}

///|
/// Emit 128-bit AVX VEX 3-operand XMM register operation (`dst = op(src1, src2)`).
pub fn CodeBuffer::x86_emit_vex_xmm(
  self : CodeBuffer,
  operation : VexXmmBinaryOp,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
) -> Unit {
  validate_reg_idx_0_15("vex_xmm.dst", dst)
  validate_reg_idx_0_15("vex_xmm.src1", src1)
  validate_reg_idx_0_15("vex_xmm.src2", src2)
  let (prefix, escape, opcode) = xmm_register_spec(operation.to_legacy())
  let pp = match prefix {
    0 => 0
    0x66 => 1
    0xF3 => 2
    0xF2 => 3
    _ => abort("invalid VEX prefix")
  }
  let map = match escape {
    0 => 1
    0x38 => 2
    0x3A => 3
    _ => abort("invalid VEX opcode map")
  }
  self.emit_vex128_rrr(pp, map, opcode, dst, src1, src2)
}

///|
fn CodeBuffer::emit_vex128_blendv(
  self : CodeBuffer,
  opcode : Int32,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
  mask : Int32,
) -> Unit {
  validate_reg_idx_0_15("vex_blendv.dst", dst)
  validate_reg_idx_0_15("vex_blendv.src1", src1)
  validate_reg_idx_0_15("vex_blendv.src2", src2)
  validate_reg_idx_0_15("vex_blendv.mask", mask)
  self.emit_vex128_rrr(1, 3, opcode, dst, src1, src2)
  self.emit_byte((mask & 15) << 4)
}

///|
/// Emit 128-bit AVX `vblendvps dst, src1, src2, mask`.
pub fn CodeBuffer::x86_emit_vblendvps_xmm(
  self : CodeBuffer,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
  mask : Int32,
) -> Unit {
  self.emit_vex128_blendv(0x4A, dst, src1, src2, mask)
}

///|
/// Emit 128-bit AVX `vblendvpd dst, src1, src2, mask`.
pub fn CodeBuffer::x86_emit_vblendvpd_xmm(
  self : CodeBuffer,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
  mask : Int32,
) -> Unit {
  self.emit_vex128_blendv(0x4B, dst, src1, src2, mask)
}

///|
/// Emit 128-bit AVX `vpblendvb dst, src1, src2, mask`.
pub fn CodeBuffer::x86_emit_vpblendvb_xmm(
  self : CodeBuffer,
  dst : Int32,
  src1 : Int32,
  src2 : Int32,
  mask : Int32,
) -> Unit {
  self.emit_vex128_blendv(0x4C, dst, src1, src2, mask)
}
