///|
test "branches use byte offsets within the supplied view" {
  let code : Array[Byte] = [0xff, 0x90, 0xeb, 0xfd, 0xc3, 0xff]
  assert_eq(@objdump.disassemble(X64, code[1:5]), [
    (0, "nop"),
    (1, "jmp 0x0"),
    (3, "ret"),
  ])
  assert_eq(
    @objdump.disassemble(AArch64, [
      0x1f, 0x20, 0x03, 0xd5, 0xff, 0xff, 0xff, 0x17,
    ]),
    [(0, "nop"), (4, "b 0x0")],
  )
}

///|
test "data elements are little endian and preserve the following instruction" {
  let code : Array[Byte] = [
    0x90, 0x34, 0x12, 0x00, 0x00, 0x78, 0x56, 0x34, 0x12, 0x01, 0x23, 0x45, 0x67,
    0x89, 0xab, 0xcd, 0xef, 0xc3,
  ]
  let regions : Array[@objdump.InlineData] = [
    { offset: 1, length: 4, width: 2, },
    { offset: 5, length: 4, width: 4, },
    { offset: 9, length: 8, width: 8, },
  ]
  assert_eq(@objdump.disassemble(X64, code, inline_data=regions), [
    (0, "nop"),
    (1, ".short 0x1234"),
    (3, ".short 0x0"),
    (5, ".long 0x12345678"),
    (9, ".quad 0xefcdab8967452301"),
    (17, "ret"),
  ])
  let text = @objdump.dump(X64, code, inline_data=regions)
  assert_true(
    text.contains("0009  01 23 45 67 89 ab cd ef  .quad 0xefcdab8967452301\n"),
  )
  assert_true(text.has_suffix("0011  c3                       ret\n"))
}

///|
test "partial instructions stop at data boundaries and at end of input" {
  try
    @objdump.disassemble(X64, [0x90, 0x48, 0x89, 0xe5], inline_data=[
      { offset: 2, length: 2, width: 2, },
    ])
  catch {
    UnknownInstruction(X64, offset=1) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("decoded through inline data")
  }
  try @objdump.dump(AArch64, [0x1f, 0x20, 0x03, 0xd5, 0xc0]) catch {
    UnknownInstruction(AArch64, offset=4) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("accepted a partial A64 instruction")
  }
  inspect(@objdump.dump(X64, []), content="")
}

///|
test "overlapping and out-of-range regions report the offending index" {
  for
    region in [
      @objdump.InlineData::{ offset: 1, length: 2, width: 2, },
      { offset: 2, length: 2, width: 0, },
      { offset: 2, length: 1, width: 2, },
      { offset: 0x7fffffff, length: 2, width: 2, },
    ] {
    try
      @objdump.dump(X64, [0, 0, 0, 0], inline_data=[
        { offset: 0, length: 2, width: 2, },
        region,
      ])
    catch {
      InvalidInlineData(index=1) => ()
      err => fail(err.to_string())
    } noraise {
      _ => fail("accepted invalid inline data")
    }
  }
}
