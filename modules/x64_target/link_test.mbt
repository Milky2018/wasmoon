///|
test "X64 linker tracks duplicates across an out-of-order relocation" {
  let code = Array::make(32, b'\x00')
  let records : Array[@x64_target.X64Reloc[String]] = [
    X64Reloc(0, Absolute64, "a"),
    X64Reloc(16, Absolute64, "b"),
    X64Reloc(8, Absolute64, "c"),
  ]
  @x64_target.prepare_x64_link(code, records) |> ignore
  records.push(X64Reloc(16, Absolute64, "d"))
  try @x64_target.prepare_x64_link(code, records) catch {
    InvalidCodeObject(message~) =>
      inspect(message, content="duplicate relocation offset 16")
    e => fail(e.to_string())
  } noraise {
    _ => fail("accepted duplicate offset")
  }
}

///|
test "X64 linker applies relative and absolute relocations" {
  let code : Array[Byte] = [
    b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00', b'\x48', b'\xb8', b'\x00', b'\x00',
    b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ]
  let relocations : Array[@x64_target.X64Reloc[String]] = [
    X64Reloc(1, PcRelative32, "callee"),
    X64Reloc(7, Absolute64, "fixture.data"),
  ]
  debug_inspect(
    @x64_target.prepare_x64_link(code, relocations).link(0x1000L, fn(target) {
      match target {
        "callee" => Some(0x2000L)
        "fixture.data" => Some(0x123456789ABCDEFL)
        _ => None
      }
    }),
    content=(
      #|[
      #|  0xe8,
      #|  0xfb,
      #|  0x0f,
      #|  0x00,
      #|  0x00,
      #|  0x48,
      #|  0xb8,
      #|  0xef,
      #|  0xcd,
      #|  0xab,
      #|  0x89,
      #|  0x67,
      #|  0x45,
      #|  0x23,
      #|  0x01,
      #|  0xff,
      #|  0x25,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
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
}

///|
test "X64 linker routes out-of-range relative targets through a veneer" {
  let code : Array[Byte] = [b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00']
  let relocations : Array[@x64_target.X64Reloc[String]] = [
    X64Reloc(1, PcRelative32, "far"),
  ]
  debug_inspect(
    @x64_target.prepare_x64_link(code, relocations).link(0L, fn(_) {
      Some(0x100000000L)
    }),
    content=(
      #|[
      #|  0xe8,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0xff,
      #|  0x25,
      #|  0x00,
      #|  0x00,
      #|  0x00,
      #|  0x00,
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
test "X64 linker deduplicates call veneers by target and addend" {
  let code : Array[Byte] = [
    b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00', b'\xe8', b'\x00', b'\x00', b'\x00',
    b'\x00',
  ]
  let relocations : Array[@x64_target.X64Reloc[String]] = [
    X64Reloc(1, PcRelative32, "callee"),
    X64Reloc(6, PcRelative32, "callee"),
  ]
  let plan = @x64_target.prepare_x64_link(code, relocations)
  debug_inspect(
    (plan.code(), plan.veneer_offsets()),
    content=(
      #|(
      #|  [
      #|    0xe8,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0xe8,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0xff,
      #|    0x25,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|    0x00,
      #|  ],
      #|  [10, 10],
      #|)
    ),
  )
}

///|
test "X64 linker rejects wrapping relocation offsets with structured error" {
  let code : Array[Byte] = [b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00']
  let rejected = try {
    let _ = @x64_target.prepare_x64_link(code, [
      X64Reloc(0x7FFFFFFE, PcRelative32, "callee"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  inspect(rejected, content="true")
  let qword : Array[Byte] = Array::make(8, b'\x00')
  let duplicate = try {
    let _ = @x64_target.prepare_x64_link(qword, [
      X64Reloc(0, Absolute64, "first"),
      X64Reloc(0, Absolute64, "second"),
    ])
    false
  } catch {
    InvalidCodeObject(_) => true
    _ => false
  }
  inspect(duplicate, content="true")
}
