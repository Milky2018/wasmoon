///|
test "AArch64 linker tracks duplicates across an out-of-order relocation" {
  let code = Array::make(32, b'\x00')
  let records : Array[@aarch64_target.AArch64Reloc[String]] = [
    AArch64Reloc(0, Absolute64, "a"),
    AArch64Reloc(16, Absolute64, "b"),
    AArch64Reloc(8, Absolute64, "c"),
  ]
  @aarch64_target.prepare_aarch64_link(code, records) |> ignore
  records.push(AArch64Reloc(16, Absolute64, "d"))
  try @aarch64_target.prepare_aarch64_link(code, records) catch {
    InvalidCodeObject(message~) =>
      inspect(message, content="duplicate relocation offset 16")
    e => fail(e.to_string())
  } noraise {
    _ => fail("accepted duplicate offset")
  }
}

///|
test "AArch64 link plans share veneers and preserve branch kinds" {
  let code : Array[Byte] = [
    b'\x00', b'\x00', b'\x00', b'\x94', b'\x00', b'\x00', b'\x00', b'\x14',
  ]
  let relocations : Array[@aarch64_target.AArch64Reloc[String]] = [
    AArch64Reloc(0, Call26, "callee"),
    AArch64Reloc(4, Jump26, "callee"),
  ]
  let plan = @aarch64_target.prepare_aarch64_link(code, relocations)
  debug_inspect(
    (plan.code(), plan.veneer_offsets()),
    content=(
      #|(
      #|  [
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x94,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x14,
      #|    0x50,
      #|    0x00,
      #|    0x00,
      #|    0x58,
      #|    0x00,
      #|    0x02,
      #|    0x1f,
      #|    0xd6,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|  ],
      #|  [8, 8],
      #|)
    ),
  )
  debug_inspect(
    plan.link(0x1000L, fn(_) { Some(0x2000L) }),
    content=(
      #|[
      #|  0x00,
      #|  0x04,
      #|  0x00,
      #|  0x94,
      #|  0xff,
      #|  0x03,
      #|  0x00,
      #|  0x14,
      #|  0x50,
      #|  0x00,
      #|  0x00,
      #|  0x58,
      #|  0x00,
      #|  0x02,
      #|  0x1f,
      #|  0xd6,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|]
    ),
  )
  debug_inspect(
    plan.link(0x1000L, fn(_) { Some(0x100000000L) }),
    content=(
      #|[
      #|  0x02,
      #|  0x00,
      #|  0x00,
      #|  0x94,
      #|  0x01,
      #|  0x00,
      #|  0x00,
      #|  0x14,
      #|  0x50,
      #|  0x00,
      #|  0x00,
      #|  0x58,
      #|  0x00,
      #|  0x02,
      #|  0x1f,
      #|  0xd6,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x01,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|]
    ),
  )
}

///|
test "AArch64 linker applies page and absolute relocations" {
  let code : Array[Byte] = [
    b'\x00', b'\x00', b'\x00', b'\x90', b'\x00', b'\x00', b'\x00', b'\x91', b'\x00',
    b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ]
  let relocations : Array[@aarch64_target.AArch64Reloc[String]] = [
    AArch64Reloc(0, Page21, "fixture.data"),
    AArch64Reloc(4, PageOffset12, "fixture.data"),
    AArch64Reloc(8, Absolute64, "fixture.data"),
  ]
  debug_inspect(
    @aarch64_target.prepare_aarch64_link(code, relocations).link(0x1000L, fn(
      _,
    ) {
      Some(0x2345L)
    }),
    content=(
      #|[
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0xb0,
      #|  0x00,
      #|  0x14,
      #|  0x0d,
      #|  0x91,
      #|  0x45,
      #|  0x23,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|]
    ),
  )
}

///|
test "AArch64 hardware immediate encoders match logical and add-sub rules" {
  inspect(@aarch64_target.valid_imm_binary(W64, Add, 4095UL), content="true")
  inspect(@aarch64_target.valid_imm_binary(W64, Add, 4097UL), content="false")
  inspect(
    @aarch64_target.valid_imm_binary(W64, And, 0x5555555555555555UL),
    content="true",
  )
  inspect(@aarch64_target.valid_imm_binary(W64, And, 0UL), content="false")
}

///|
test "AArch64 linker validates branch relocation opcodes and wrapping offsets" {
  let b_only : Array[Byte] = [b'\x00', b'\x00', b'\x00', b'\x14']
  let bl_only : Array[Byte] = [b'\x00', b'\x00', b'\x00', b'\x94']
  let call_on_b = try {
    let _ = @aarch64_target.prepare_aarch64_link(b_only, [
      AArch64Reloc(0, Call26, "callee"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  let jump_on_bl = try {
    let _ = @aarch64_target.prepare_aarch64_link(bl_only, [
      AArch64Reloc(0, Jump26, "callee"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  let wrapping_offset = try {
    let _ = @aarch64_target.prepare_aarch64_link(bl_only, [
      AArch64Reloc(0x7FFFFFFC, Call26, "callee"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  debug_inspect(
    (call_on_b, jump_on_bl, wrapping_offset),
    content="(true, true, true)",
  )
  debug_inspect(
    @aarch64_target.aapcs64_int_result_regs,
    content="<ReadOnlyArray: [0, 1]>",
  )
  let qword : Array[Byte] = Array::make(8, b'\x00')
  let duplicate = try {
    let _ = @aarch64_target.prepare_aarch64_link(qword, [
      AArch64Reloc(0, Absolute64, "first"),
      AArch64Reloc(0, Absolute64, "second"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  inspect(duplicate, content="true")
}
