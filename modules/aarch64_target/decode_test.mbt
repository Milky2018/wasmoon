///|
test "A64 branch, stack registers, extended addressing and atomics" {
  for
    pair in [
      (0xa9bf7bfdU, "stp x29, x30, [sp, #-16]!"),
      (0x910003fdU, "mov x29, sp"),
      (0xf85f8020U, "ldur x0, [x1, #-8]"),
      (0xb8625820U, "ldr w0, [x1, w2, uxtw #2]"),
      (0x54ffffe1U, "b.ne 0x10"),
      (0x9a9f17e0U, "cset x0, eq"),
      (0x9b027c20U, "mul x0, x1, x2"),
      (0xf8e10062U, "ldaddal x1, x2, [x3]"),
      (0x885ffc21U, "ldaxr w1, [x1]"),
      (0xd4202460U, "brk #291"),
    ] {
    assert_eq(
      @aarch64_target.decode_instruction(pair.0, offset=20),
      Some(pair.1),
    )
  }
  assert_eq(@aarch64_target.decode_instruction(0xffffffffU), None)
}

///|
test "A64 logical masks survive encoding and decoding" {
  for
    value in [
      1UL, 0xffUL, 0x8000000000000000UL, 0x5555555555555555UL, 0xff00ff00ff00ff00UL,
      0xf00000000000000fUL,
    ] {
    let word = @aarch64_target.encode_imm_binary(W64, And, value, 1, 2)
    assert_eq(
      @aarch64_target.decode_instruction(word),
      Some("and x1, x2, #0x\{value.to_string(radix=16)}"),
    )
  }
}

///|
test "A64 floating point, vector arrangements, lanes and narrowing" {
  for
    pair in [
      (0x1e622820U, "fadd d0, d1, d2"),
      (0x1f420c20U, "fmadd d0, d1, d2, d3"),
      (0x4e228420U, "add v0.16b, v1.16b, v2.16b"),
      (0x4e22d420U, "fadd v0.4s, v1.4s, v2.4s"),
      (0x4e181c20U, "mov v0.d[1], x1"),
      (0x6e021820U, "ext v0.16b, v1.16b, v2.16b, #3"),
      (0x0e614820U, "sqxtn v0.4h, v1.4s"),
      (0x4d40c820U, "ld1r { v0.4s }, [x1]"),
      (0x4d408420U, "ld1 { v0.d }[1], [x1]"),
    ] {
    assert_eq(@aarch64_target.decode_instruction(pair.0), Some(pair.1))
  }
}
