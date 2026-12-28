///|
test "verified code object snapshots complete typed metadata" {
  let object = @code_object.build(
    AArch64,
    [b'\x00', b'\x00', b'\x00', b'\x94'],
    relocations=[
      Relocation(0, AArch64Call26, External(ExternalSymbol("runtime.poll"))),
    ],
    sources=[SourceSite(0, SourceLocation("fixture.wat", 8, 3))],
    traps=[TrapSite(0, MemoryOutOfBounds)],
    safepoints=[
      SafepointSite(
        0,
        Gc,
        [Register(Int, 0), Stack(offset=16, ty=GcRef64)],
        stack_map=StackMapMetadata(0, argument_root_count=1),
      ),
    ],
    unwind=[UnwindDirective(4, StackAlloc(size=16))],
  )
  debug_inspect(
    object,
    content=(
      #|{
      #|  inline_data: [],
      #|  architecture: AArch64,
      #|  code: [0x00, 0x00, 0x00, 0x94],
      #|  relocations: [
      #|    {
      #|      offset: 0,
      #|      kind: AArch64Call26,
      #|      target: External({ name: "runtime.poll" }),
      #|      addend: 0,
      #|    },
      #|  ],
      #|  sources: [
      #|    {
      #|      offset: 0,
      #|      length: 0,
      #|      source: {
      #|        file: "fixture.wat",
      #|        line: 8,
      #|        column: 3,
      #|        byte_offset: None,
      #|        inline_origin: None,
      #|      },
      #|    },
      #|  ],
      #|  traps: [{ offset: 0, reason: MemoryOutOfBounds, source: None }],
      #|  safepoints: [
      #|    {
      #|      offset: 0,
      #|      kind: Gc,
      #|      roots: [Register(Int, 0), Stack(offset=16, ty=GcRef64)],
      #|      source: None,
      #|      stack_map: Some({ id: 0, argument_root_count: 1 }),
      #|    },
      #|  ],
      #|  unwind: [{ offset: 4, operation: StackAlloc(size=16) }],
      #|}
    ),
  )
}

///|
test "code object rejects duplicate or non-dense stack-map ids" {
  try
    @code_object.build(
      AArch64,
      [b'\x00', b'\x00', b'\x00', b'\x94', b'\x00', b'\x00', b'\x00', b'\x94'],
      safepoints=[
        SafepointSite(
          0,
          Gc,
          [],
          stack_map=StackMapMetadata(0, argument_root_count=0),
        ),
        SafepointSite(
          4,
          Gc,
          [],
          stack_map=StackMapMetadata(0, argument_root_count=0),
        ),
      ],
    )
    |> ignore
  catch {
    error => inspect(error, content="InvalidStackMap(safepoint=1)")
  } noraise {
    _ => fail("expected duplicate stack-map ids to fail")
  }
}

///|
test "code object rejects target-mismatched relocations before escape" {
  try
    @code_object.build(AArch64, [b'\x1f', b'\x20', b'\x03', b'\xd5'], relocations=[
      Relocation(0, X64PcRelative32, Code(CodeSymbol("callee"))),
    ])
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidRelocation(
          #|  index=0,
          #|  message="kind, alignment, or range does not match the code object",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected a target-mismatched relocation to fail")
  }
}

///|
test "code object checks relocation encoding before duplicate offsets" {
  for
    (kind, expected) in [
      (
        @code_object.RelocationKind::AArch64Call26,
        "DuplicateRelocationOffset(offset=0)",
      ),
      (
        X64PcRelative32,
        (
          #|InvalidRelocation(
          #|  index=1,
          #|  message="kind, alignment, or range does not match the code object",
          #|)
        ),
      ),
    ] {
    try
      @code_object.build(AArch64, [b'\x00', b'\x00', b'\x00', b'\x94'], relocations=[
        Relocation(0, AArch64Call26, Code(CodeSymbol("first"))),
        Relocation(0, kind, Code(CodeSymbol("second"))),
      ])
      |> ignore
    catch {
      error => inspect(error, content=expected)
    } noraise {
      _ => fail("expected invalid relocations to fail")
    }
  }
}

///|
test "code object accepts reordered dense stack maps and rejects sparse ids" {
  for
    (ids, expected) in [
      ([1, 0], "accepted"),
      ([0, 2], "InvalidStackMap(safepoint=0)"),
      ([0, 2147483647], "InvalidStackMap(safepoint=0)"),
      ([2147483647, 2147483647], "InvalidStackMap(safepoint=1)"),
    ] {
    let result = try {
      @code_object.build(
        AArch64,
        [b'\x00', b'\x00', b'\x00', b'\x94'],
        safepoints=ids.map(id => {
          SafepointSite(
            0,
            Gc,
            [],
            stack_map=StackMapMetadata(id, argument_root_count=0),
          )
        }),
      )
      |> ignore
      "accepted"
    } catch {
      error => Repr(error).to_string()
    }
    inspect(result, content=expected)
  }
}

///|
test "code object rejects a call relocation on a non-call instruction" {
  try
    @code_object.build(AArch64, [b'\x1f', b'\x20', b'\x03', b'\xd5'], relocations=[
      Relocation(0, AArch64Call26, External(ExternalSymbol("runtime.poll"))),
    ])
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidRelocation(
          #|  index=0,
          #|  message="kind, alignment, or range does not match the code object",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected a relocation/encoding mismatch to fail")
  }
}

///|
test "code object rejects malformed unwind directives" {
  try
    @code_object.build(AArch64, [b'\x1f', b'\x20', b'\x03', b'\xd5'], unwind=[
      UnwindDirective(4, StackAlloc(size=3)),
    ])
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidUnwindDirective(
          #|  index=0,
          #|  message="stack allocation violates the target stack alignment",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected malformed unwind directives to fail verification")
  }
}

///|
test "code object rejects non-monotonic unwind offsets" {
  try
    @code_object.build(
      AArch64,
      [b'\x1f', b'\x20', b'\x03', b'\xd5', b'\x1f', b'\x20', b'\x03', b'\xd5'],
      unwind=[
        UnwindDirective(8, StackAlloc(size=16)),
        UnwindDirective(4, SaveRegister(Int, 19, cfa_offset=-8)),
      ],
    )
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidUnwindDirective(
          #|  index=1,
          #|  message="offset is out of range, misaligned, or not monotonic",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected non-monotonic unwind offsets to fail verification")
  }
}

///|
test "code object rejects invalid unwind register locations" {
  try
    @code_object.build(X64, [b'\x50', b'\xc3'], unwind=[
      UnwindDirective(1, StackAlloc(size=8)),
      UnwindDirective(1, SaveRegister(Int, 16, cfa_offset=-16)),
    ])
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidUnwindDirective(
          #|  index=1,
          #|  message="saved register or CFA-relative location is invalid",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected invalid unwind register locations to fail verification")
  }
}

///|
test "code object rejects an inconsistent frame pointer" {
  try
    @code_object.build(X64, [b'\x50', b'\x48', b'\x89', b'\xe5', b'\xc3'], unwind=[
      UnwindDirective(1, StackAlloc(size=8)),
      UnwindDirective(4, SetFramePointer(Int, 5, cfa_offset=8)),
    ])
    |> ignore
  catch {
    error =>
      inspect(
        error,
        content=(
          #|InvalidUnwindDirective(
          #|  index=1,
          #|  message="frame pointer register or CFA offset is invalid",
          #|)
        ),
      )
  } noraise {
    _ => fail("expected an inconsistent frame pointer to fail verification")
  }
}

///|
test "compact source ranges validate the prologue shift and own their storage" {
  let object = @code_object.build(AArch64, Array::make(16, b'\x00'))
  let first : @code_object.CompactSourceSite = {
    offset: 0,
    length: 4,
    line: 1,
    byte_offset: 42,
  }
  let second = { ..first, offset: 8, line: 2, byte_offset: -1, }
  let sites = [first, second]
  let mapped = object.with_compact_sources("input", 4, sites[:])
  sites[0] = second
  let map = mapped.source_map()
  assert_eq(map.lookup(4).unwrap().source.byte_offset, Some(42L))
  assert_true(map.lookup(8) is None)
  assert_true(map.lookup(15).unwrap().source.byte_offset is None)
  assert_true(map.lookup(16) is None)
  for
    invalid in [
      { ..second, offset: 0, },
      { ..second, offset: 5, },
      { ..second, offset: 0x7fffffff, },
      { ..second, length: 5, },
      { ..second, byte_offset: -2, },
    ] {
    try object.with_compact_sources("input", 4, [first, invalid]) catch {
      InvalidSourceSite(index=1, ..) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("invalid compact range accepted")
    }
  }
}

///|
test "source provenance rejects overlapping overflowing and negative ranges" {
  let source = @native.SourceLocation("input.wasm", 0, 0, byte_offset=Some(42L))
  let code = [
    b'\x1f', b'\x20', b'\x03', b'\xd5', b'\x1f', b'\x20', b'\x03', b'\xd5',
  ]
  let invalid = [
    [@code_object.SourceSite(0, source, length=9)],
    [SourceSite(0, source, length=-1)],
    [SourceSite(0, source, length=8), SourceSite(4, source, length=4)],
    [
      SourceSite(
        0,
        SourceLocation("input.wasm", 0, 0, byte_offset=Some(-1L)),
        length=4,
      ),
    ],
  ]
  for sources in invalid {
    try @code_object.build(AArch64, code, sources~) catch {
      InvalidSourceSite(..) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("invalid source range accepted")
    }
  }
  let object = @code_object.build(AArch64, code, sources=[
    SourceSite(0, source, length=4),
  ])
  assert_eq(object.sources()[0].length, 4)
}

///|
test "disassembly treats inline data as data and restarts at the next instruction" {
  let object = @code_object.build(X64, [0xcc, 0x48, 0xb8, 0xeb, 0xfb, 0xc3], inline_data=[
    { offset: 1, length: 2, width: 2, },
  ])
  assert_eq(object.disassemble(), [
    (0, "int3"),
    (1, ".short 0xb848"),
    (3, "jmp 0x0"),
    (5, "ret"),
  ])
  let arm = @code_object.build(AArch64, [
    0x1f, 0x20, 0x03, 0xd5, 0xff, 0xff, 0xff, 0x17,
  ])
  assert_eq(arm.disassemble(), [(0, "nop"), (4, "b 0x0")])
}

///|
test "disassembly refuses to read an instruction through an embedded data boundary" {
  let object = @code_object.build(X64, [0xc3, 0x48, 0x89, 0xc0], inline_data=[
    { offset: 2, length: 2, width: 2, },
  ])
  try object.disassemble() catch {
    error => assert_true(error.to_string().contains("0x1"))
  } noraise {
    _ => fail("expected a truncated instruction")
  }
  for
    span in [
      @code_object.InlineData::{ offset: 0, length: 2, width: 0, },
      { offset: 0, length: 3, width: 2, },
      { offset: 2, length: 4, width: 4, },
    ] {
    try @code_object.build(X64, [0, 0, 0, 0], inline_data=[span]) catch {
      InvalidInlineData(index=0) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("invalid inline data")
    }
  }
}
