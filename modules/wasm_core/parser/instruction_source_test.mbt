///|
test "binary instruction sources retain module offsets and nested subtree boundaries" {
  let bytes = make_wasm_module([
    [0x00, 0x04, 0x01, 0x78, 0x00, 0x00],
    [0x01, 0x04, 0x01, 0x60, 0x00, 0x00],
    [0x03, 0x02, 0x01, 0x00],
    // code: non-canonical zero locals; block { if { nop } else { nop } }; end.
    [
      0x0a, 0x0e, 0x01, 0x0c, 0x80, 0x00, 0x02, 0x40, 0x04, 0x40, 0x01, 0x05, 0x01,
      0x0b, 0x0b, 0x0b,
    ],
  ])
  let ordinary = @parser.parse_module(bytes)
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  assert_eq(module_.codes, ordinary.codes)
  assert_eq(sources.length(), 1)
  assert_eq(
    sources[0].map(source => (source.byte_offset, source.subtree_end)),
    [(30, 4), (32, 4), (34, 3), (36, 4)],
  )
  let flat = @parser.parse_module_skeleton(bytes).decode_flat_function_body(0)
  assert_eq(flat.bounds(0), (4, 4))
  assert_eq(flat.bounds(1), (3, 4))
  for i, site in sources[0] {
    assert_eq(flat.byte_offset(i), site.byte_offset)
    assert_eq(flat.bounds(i).1, site.subtree_end)
  }
  assert_true(
    @types.validate_instruction_sources(module_.codes[0].body, sources[0]),
  )
  assert_false(
    @types.validate_instruction_sources(module_.codes[0].body, sources[0][:3]),
  )
  let stale = sources[0].copy()
  stale[0] = { byte_offset: stale[0].byte_offset, subtree_end: 1, }
  assert_false(
    @types.validate_instruction_sources(module_.codes[0].body, stale),
  )
  stale[0] = sources[0][0]
  stale[1] = { byte_offset: stale[0].byte_offset, subtree_end: 4, }
  assert_false(
    @types.validate_instruction_sources(module_.codes[0].body, stale),
  )
}

///|
test "flat decoding distinguishes short, multibyte and padded immediates" {
  let bytes = make_wasm_module([
    [0x01, 0x04, 0x01, 0x60, 0x00, 0x00],
    [0x03, 0x02, 0x01, 0x00],
    // 129 i32 locals, get 127, set 128, get 128, tee 127, drop, const 0, drop.
    [
      0x0a, 0x16, 0x01, 0x14, 0x01, 0x81, 0x01, 0x7f, 0x20, 0x7f, 0x21, 0x80, 0x01,
      0x20, 0x80, 0x01, 0x22, 0x7f, 0x1a, 0x41, 0x80, 0x00, 0x1a, 0x0b,
    ],
  ])
  let code = @parser.parse_module(bytes).codes[0]
  let flat = @parser.parse_module_skeleton(bytes).decode_flat_function_body(
    0,
    charge_work=false,
  )
  assert_eq(flat.locals, code.locals)
  assert_eq(flat.instructions().to_owned(), code.body[:].to_owned())
}

///|
test "flat decoding sign extends short i64 constants and falls back for longer LEBs" {
  let bytes = make_wasm_module([
    [0x01, 0x04, 0x01, 0x60, 0x00, 0x00],
    [0x03, 0x02, 0x01, 0x00],
    // -64, 63, -65, 64, and a padded -1.
    [
      0x0a, 0x16, 0x01, 0x14, 0x00, 0x42, 0x40, 0x1a, 0x42, 0x3f, 0x1a, 0x42, 0xbf,
      0x7f, 0x1a, 0x42, 0xc0, 0x00, 0x1a, 0x42, 0xff, 0x7f, 0x1a, 0x0b,
    ],
  ])
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let flat = @parser.parse_module_skeleton(bytes).decode_flat_function_body(
    0,
    charge_work=false,
  )
  assert_eq(flat.instructions().to_owned(), module_.codes[0].body[:].to_owned())
  for i, site in sources[0] {
    assert_eq(flat.byte_offset(i), site.byte_offset)
  }
}

///|
test "flat decoding shares common leaves and preserves general immediates" {
  let bytes = make_wasm_module([
    [0x01, 0x04, 0x01, 0x60, 0x00, 0x00],
    [0x03, 0x02, 0x01, 0x00],
    [
      0x0a, 0x3d, 0x01, 0x3b, 0x00,
      // Nine shared leaves, including the largest cached depth and call index.
       0x0c, 15, 0x0d, 0, 0x10, 127, 0x28, 2, 0, 0x29, 3, 0, 0x2d, 0, 0, 0x36, 1,
      0, 0x37, 0, 0, 0x3a, 0, 0,
      // Deeper branch, padded depth, multibyte and padded call indices.
       0x0c, 16, 0x0d, 0x80, 0, 0x10, 0x80, 1, 0x10, 0xff, 0,
      // Explicit memory, padded flags and offset, 64-bit offset, f32.load.
       0x28, 0x42, 1, 0, 0x28, 0x82, 0, 0, 0x29, 3, 0x80, 0, 0x37, 3, 0x80, 0x80,
      0x80, 0x80, 0x10, 0x2a, 2, 0, 0x0b,
    ],
  ])
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let skeleton = @parser.parse_module_skeleton(bytes)
  let a = skeleton.decode_flat_function_body(0, charge_work=false)
  let b = skeleton.decode_flat_function_body(0, charge_work=false)
  assert_eq(a.instructions().to_owned(), module_.codes[0].body[:].to_owned())
  for i in 0..<9 {
    assert_true(physical_equal(a.instructions()[i], b.instructions()[i]))
  }
  for i, site in sources[0] {
    assert_eq(a.byte_offset(i), site.byte_offset)
    assert_eq(a.bounds(i), (i + 1, i + 1))
  }
}

///|
test "flat decoding rejects truncated branch and memory immediates" {
  for op in [0x0c, 0x0d, 0x10, 0x28, 0x37] {
    let bytes = make_wasm_module([
      [0x01, 0x04, 0x01, 0x60, 0x00, 0x00],
      [0x03, 0x02, 0x01, 0x00],
      [0x0a, 5, 1, 3, 0, op, if op < 0x20 { 0x80 } else { 0 }],
    ])
    let skeleton = @parser.parse_module_skeleton(bytes)
    try skeleton.decode_flat_function_body(0, charge_work=false) catch {
      e => inspect(e.to_string(), content="unexpected end of input")
    } noraise {
      _ => fail("expected an incomplete immediate")
    }
  }
}

///|
test "source validation resumes after nested arms and checks leaf boundaries" {
  let body : Array[@types.Instruction] = [
    If(Empty, [Block(Empty, []), Nop], [Nop]),
    Nop,
  ]
  let sources : Array[@types.InstructionSource] = [
    for i, end in [4, 2, 3, 4, 5] => { byte_offset: i, subtree_end: end, }
  ]
  inspect(@types.validate_instruction_sources(body, sources), content="true")
  sources[2] = { byte_offset: 2, subtree_end: 4, }
  inspect(@types.validate_instruction_sources(body, sources), content="false")
}
