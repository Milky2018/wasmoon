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
