///|
test "x64 callee cleanup handles argument areas beyond the RET immediate" {
  let code : Array[Byte] = []
  let buffer = @x64_target.CodeBuffer(code)
  buffer.x86_emit_ret_pop(65520)
  buffer.x86_emit_ret_pop(65536)
  let mut offset = 0
  for
    expected in [
      "ret 65520", "pop qword ptr [rsp + 65528]", "add rsp, 65528", "ret",
    ] {
    let (size, text) = @x64_target.decode_instruction(code[offset:]).unwrap()
    assert_eq(text, expected)
    offset += size
  }
  assert_eq(offset, code.length())
}

///|
test "x64 immediate stores, RSP imm8, bit tests, and SIMD helpers round-trip decode" {
  let code : Array[Byte] = []
  let buffer = @x64_target.CodeBuffer(code)
  buffer.x86_emit_sub_rsp_imm(16)
  buffer.x86_emit_add_rsp_imm(16)
  buffer.x86_emit_mov_m8_imm8(7, 4, 0x7f)
  buffer.x86_emit_mov_m16_imm16(7, 8, 0x1234)
  buffer.x86_emit_mov_m32_imm32(7, 12, -5)
  buffer.x86_emit_mov_m64_imm32_sext(7, 16, -9)
  buffer.x86_emit_mov_m32_imm32_indexed(7, 1, 2, 20, 42)
  buffer.x86_emit_test_imm(R32, 1, 7)
  buffer.x86_emit_test_imm(R64, 8, -16)
  buffer.x86_emit_xmm(Ptest, 1, 1)
  buffer.x86_emit_pcmpeq_xmm_xmm(D64, 2, 1)
  buffer.x86_emit_vex_pcmpeq_xmm(D64, 3, 2, 1)
  buffer.x86_emit_xmm(Andnpd, 4, 5)
  buffer.x86_emit_psraw_xmm_imm8(6, 3)
  buffer.x86_emit_vex_psll_xmm_imm8(S32, 2, 3, 5)
  buffer.x86_emit_vex_psrl_xmm_imm8(D64, 9, 10, 7)
  buffer.x86_emit_vex_psra_xmm_imm8(H16, 11, 12, 4)
  buffer.x86_emit_vex_palignr_xmm_imm8(1, 2, 3, 8)
  let expected = [
    "sub rsp, 16", "add rsp, 16", "mov byte ptr [rdi + 4], 127", "mov word ptr [rdi + 8], 4660",
    "mov dword ptr [rdi + 12], -5", "mov qword ptr [rdi + 16], -9", "mov dword ptr [rdi + rcx*4 + 20], 42",
    "test ecx, 7", "test r8, -16", "ptest xmm1, xmm1", "pcmpeqq xmm2, xmm1", "vpcmpeqq xmm3, xmm2, xmm1",
    "andnpd xmm4, xmm5", "psraw xmm6, 3", "vpslld xmm2, xmm3, 5", "vpsrlq xmm9, xmm10, 7",
    "vpsraw xmm11, xmm12, 4", "vpalignr xmm1, xmm2, xmm3, 8",
  ]
  let mut offset = 0
  for line in expected {
    let (size, text) = @x64_target.decode_instruction(code[offset:]).unwrap()
    assert_eq(text, line)
    offset += size
  }
  assert_eq(offset, code.length())
}

///|
test "x64 pairwise i16 add uses horizontal lane semantics" {
  let code : Array[Byte] = []
  let buffer = @x64_target.CodeBuffer(code)
  buffer.x86_emit_xmm(Phaddw, 2, 1)
  debug_inspect(
    code,
    content=(
      #|[0x66, 0x0f, 0x38, 0x01, 0xd1]
    ),
  )
}

///|
test "x64 immediate predicates and SysV ABI registers match hardware rules" {
  inspect(@x64_target.fits_signed_imm32(0x7FFFFFFFL), content="true")
  inspect(@x64_target.fits_signed_imm32(0x80000000L), content="false")
  inspect(@x64_target.fits_signed_imm8(-128), content="true")
  inspect(@x64_target.fits_signed_imm8(128), content="false")
  inspect(@x64_target.sysv_int_arg_regs.length(), content="6")
  debug_inspect(
    @x64_target.sysv_int_result_regs,
    content="<ReadOnlyArray: [0, 2]>",
  )
}

///|
test "x64 bit-manipulation and AVX VEX encoders match Intel SDM byte sequences" {
  let code : Array[Byte] = []
  let buffer = @x64_target.CodeBuffer(code)
  // popcnt eax, ecx: f3 0f b8 c1
  buffer.x86_emit_popcnt_r32(0, 1)
  // lzcnt r8, r9: f3 4d 0f bd c1
  buffer.x86_emit_lzcnt_r64(8, 9)
  // tzcnt edx, esi: f3 0f bc d6
  buffer.x86_emit_tzcnt_r32(2, 6)
  // andn rax, rcx, rdx: c4 e2 f0 f2 c2
  buffer.x86_emit_andn(R64, 0, 1, 2)
  // rorx eax, ecx, 7: c4 e3 7b f0 c1 07
  buffer.x86_emit_rorx_imm8(R32, 0, 1, 7)
  // shlx rax, rdx, r8: c4 e2 b9 f7 c2
  buffer.x86_emit_shiftx(Shlx, R64, 0, 2, 8)
  // vaddps xmm2, xmm3, xmm4: c5 e0 58 d4
  let vex_add : @x64_target.VexXmmBinaryOp = Addps
  inspect(vex_add.to_legacy() is Addps, content="true")
  buffer.x86_emit_vex_xmm(vex_add, 2, 3, 4)
  // vpaddd xmm1, xmm2, xmm3: c5 e9 fe cb
  buffer.x86_emit_vex_padd_xmm(S32, 1, 2, 3)
  // vblendvpd xmm0, xmm1, xmm2, xmm14: c4 e3 71 4b c2 e0
  buffer.x86_emit_vblendvpd_xmm(0, 1, 2, 14)
  // sbb r10d, r10d: 45 19 d2
  buffer.x86_emit_gpr(Sbb, R32, 10, 10)
  // vmovdqu xmm9, [rip + 0]: c5 7a 6f 0d 00 00 00 00
  let disp_off = buffer.x86_emit_vmovdqu_xmm_rip(9)
  inspect(disp_off, content="50")
  debug_inspect(
    code,
    content=(
      #|[
      #|  0xf3,
      #|  0x0f,
      #|  0xb8,
      #|  0xc1,
      #|  0xf3,
      #|  0x4d,
      #|  0x0f,
      #|  0xbd,
      #|  0xc1,
      #|  0xf3,
      #|  0x0f,
      #|  0xbc,
      #|  0xd6,
      #|  0xc4,
      #|  0xe2,
      #|  0xf0,
      #|  0xf2,
      #|  0xc2,
      #|  0xc4,
      #|  0xe3,
      #|  0x7b,
      #|  0xf0,
      #|  0xc1,
      #|  0x07,
      #|  0xc4,
      #|  0xe2,
      #|  0xb9,
      #|  0xf7,
      #|  0xc2,
      #|  0xc5,
      #|  0xe0,
      #|  0x58,
      #|  0xd4,
      #|  0xc5,
      #|  0xe9,
      #|  0xfe,
      #|  0xcb,
      #|  0xc4,
      #|  0xe3,
      #|  0x71,
      #|  0x4b,
      #|  0xc2,
      #|  0xe0,
      #|  0x45,
      #|  0x19,
      #|  0xd2,
      #|  0xc5,
      #|  0x7a,
      #|  0x6f,
      #|  0x0d,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|]
    ),
  )
}
