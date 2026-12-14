///|
test "x64 decodes complete instructions and rejects every truncated prefix" {
  let cases : Array[(Array[Byte], String)] = [
    ([0x66, 0x0f, 0x1f, 0x44, 0, 0], "nop word ptr [rax + rax]"),
    ([0x48, 0x89, 0xe5], "mov rbp, rsp"),
    ([0x4f, 0x63, 0x54, 0x93, 0xf0], "movsxd r10, dword ptr [r11 + r10*4 - 16]"),
    ([0x4c, 0x8d, 0x1d, 0x0a, 0, 0, 0], "lea r11, [rip + 10]"),
    ([0x40, 0x0f, 0x94, 0xc4], "sete spl"),
    ([0x0f, 0x85, 0xf6, 0xff, 0xff, 0xff], "jne 0xc"),
    ([0x48, 0x83, 0xc0, 0xff], "add rax, -1"),
    ([0xf0, 0x66, 0x45, 0x0f, 0xc1, 0x01], "lock xadd word ptr [r9], r8w"),
    ([0xc4, 0xe2, 0xb9, 0xf7, 0xc2], "shlx rax, rdx, r8"),
    ([0x66, 0x0f, 0x38, 0x01, 0xd1], "phaddw xmm2, xmm1"),
    ([0xc5, 0xe0, 0x58, 0xd4], "vaddps xmm2, xmm3, xmm4"),
    ([0xc4, 0xe3, 0x71, 0x4b, 0xc2, 0xe0], "vblendvpd xmm0, xmm1, xmm2, xmm14"),
    ([0xc4, 0xe2, 0xf1, 0xa9, 0xc2], "vfmadd213sd xmm0, xmm1, xmm2"),
  ]
  for pair in cases {
    let (code, text) = pair
    for cut in 0..<code.length() {
      assert_eq(@x64_target.decode_instruction(code[:cut]), None)
    }
    let size = code.length()
    code.push(0xc3)
    assert_eq(
      @x64_target.decode_instruction(code, offset=16),
      Some((size, text)),
    )
  }
  assert_eq(@x64_target.decode_instruction([0x0f, 0xff, 0xff]), None)
}
