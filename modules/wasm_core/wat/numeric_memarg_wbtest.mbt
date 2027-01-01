///|
test "numeric memory indices and SIMD lanes have distinct immediate positions" {
  let source =
    #|(module (memory 1) (memory 1)
    #| (func
    #|  i32.const 0 i32.load 1 drop
    #|  i32.const 0 i32.const 7 i32.store 1
    #|  i32.const 0 v128.const i32x4 0 0 0 0 (v128.load8_lane 0) drop
    #|  i32.const 0 v128.const i32x4 0 0 0 0 v128.load8_lane 1 2 drop))
  let mod = parse(source)
  let accesses = mod.codes[0].body.filter(fn(instruction) {
    match instruction {
      I32Load(_, _, _) | I32Store(_, _, _) | V128Load8Lane(_, _, _, _) => true
      _ => false
    }
  })
  debug_inspect(
    accesses[:].to_owned(),
    content=(
      #|[
      #|  I32Load(1, 2, 0),
      #|  I32Store(1, 2, 0),
      #|  V128Load8Lane(0, 0, 0, 0),
      #|  V128Load8Lane(1, 0, 0, 2),
      #|]
    ),
  )
}

///|
test "omitted alignment matches the access width for scalar and SIMD memory instructions" {
  let groups = [
    (1, "i32.load8_s i32.load8_u i64.load8_s i64.load8_u i32.store8 i64.store8"),
    (1, "v128.load8_splat v128.load8_lane v128.store8_lane"),
    (
      2, "i32.load16_s i32.load16_u i64.load16_s i64.load16_u i32.store16 i64.store16",
    ),
    (2, "v128.load16_splat v128.load16_lane v128.store16_lane"),
    (
      4, "i32.load f32.load i32.store f32.store i64.load32_s i64.load32_u i64.store32",
    ),
    (4, "v128.load32_splat v128.load32_zero v128.load32_lane v128.store32_lane"),
    (8, "i64.load f64.load i64.store f64.store"),
    (
      8, "v128.load8x8_s v128.load8x8_u v128.load16x4_s v128.load16x4_u v128.load32x2_s v128.load32x2_u",
    ),
    (8, "v128.load64_splat v128.load64_zero v128.load64_lane v128.store64_lane"),
    (16, "v128.load v128.store"),
  ]
  for (width, ops) in groups {
    for op in ops.split(" ") {
      let lane = if op.has_suffix("_lane") { " 1" } else { "" }
      let source =
        $|(module (memory 1) (func
        $|  \{op} offset=7\{lane}
        $|  \{op} offset=7 align=\{width}\{lane}
        $|  \{op} offset=7 align=1\{lane}))
      let body = parse(source).codes[0].body
      assert_eq(body[0], body[1])
      assert_eq(body[0] == body[2], width == 1)
    }
  }
}

///|
test "text alignment decodes unsigned powers of two through bit 63" {
  let module_ = parse(
    (
      #|(module (memory 1 1 shared) (func
      #|  i32.const 0 i32.load align=0x8000_0000_0000_0000 drop
      #|  i32.const 0 i32.atomic.load align=0x8000_0000_0000_0000 drop
      #|  i32.const 0 v128.const i32x4 0 0 0 0
      #|  v128.load8_lane align=0x8000_0000_0000_0000 0 drop))
    ),
  )
  for instruction in module_.codes[0].body {
    match instruction {
      I32Load(_, align, _)
      | Atomic(_, _, align, _)
      | V128Load8Lane(_, align, _, _) => assert_eq(align, 63)
      _ => ()
    }
  }
  for alignment in ["0", "3", "0x1_0000_0000_0000_0000"] {
    try
      parse(
        (
          #|(module
          #|  (memory 1)
          $|  (func i32.const 0 i32.load align=\{alignment} drop)
          #|)
        ),
      )
    catch {
      _ => ()
    } noraise {
      _ => fail("invalid alignment syntax was accepted")
    }
  }
}
