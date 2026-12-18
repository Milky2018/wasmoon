///|
test "scaled low-word multiply preserves wraparound and a second product" {
  let source =
    #|(module
    #| (func (export "test") (param $x i64) (param $y i64) (result i64)
    #|   (i64.add
    #|     (i64.mul (local.get $x) (local.get $y))
    #|     (i64.mul
    #|       (i64.and (i64.shl (local.get $x) (i64.const 1))
    #|         (i64.const 0x1fffffffe))
    #|       (i64.and (local.get $y) (i64.const 0xffffffff))))))
  for
    wat in [
      source,
      source.replace(old="i64.mul (local.get $x)", new="i64.add (local.get $x)"),
    ] {
    for (x, y) in [(-1L, -1L), (0x100000001L, -2L), (-1L, 0x100000000L)] {
      let result = compare_jit_interp_with_opt_level(
        wat,
        "test",
        [I64(x), I64(y)],
        2,
      )
      assert_true(result.match_)
    }
  }
}

///|
test "wide arithmetic: multiply returns low and high halves" {
  let source =
    #|(module
    #|  (func (export "test") (param i64 i64) (result i64 i64)
    #|    local.get 0 local.get 1 i64.mul_wide_u))
  let result = compare_jit_interp(source, "test", [I64(-1L), I64(-1L)])
  debug_inspect(result.interp_result, content="Ok([I64(1), I64(-2)])")
  debug_inspect(result.jit_result, content="Ok([I64(1), I64(-2)])")
}

///|
test "inlined wide product stores both halves and traps at the memory boundary" {
  let source =
    #|(module (memory 1)
    #|  (func $product (param i32 i64 i64) (local i64 i64)
    #|    local.get 1 local.get 2 i64.mul_wide_u local.set 4 local.set 3
    #|    local.get 0 local.get 4 i64.store offset=8
    #|    local.get 0 local.get 3 i64.store)
    #|  (func (export "test") (param i32 i64 i64) (result i64 i64)
    #|    local.get 0 local.get 1 local.get 2 call $product
    #|    local.get 0 i64.load local.get 0 i64.load offset=8))
  for address in [1, 65520, 65521] {
    let result = compare_jit_interp_with_opt_level(
      source,
      "test",
      [I32(address), I64(-1L), I64(-1L)],
      2,
    )
    if address == 65521 {
      assert_true(
        compare_result_errors_contain(result, "out of bounds memory access"),
      )
    } else {
      debug_inspect(result.interp_result, content="Ok([I64(1), I64(-2)])")
      debug_inspect(result.jit_result, content="Ok([I64(1), I64(-2)])")
    }
  }
}

///|
test "wide arithmetic: addition propagates unsigned carry" {
  let source =
    #|(module
    #|  (func (export "test") (param i64 i64 i64 i64) (result i64 i64)
    #|    local.get 0 local.get 1 local.get 2 local.get 3 i64.add128))
  let result = compare_jit_interp(source, "test", [
    I64(-1L),
    I64(7L),
    I64(1L),
    I64(9L),
  ])
  debug_inspect(result.interp_result, content="Ok([I64(0), I64(17)])")
  debug_inspect(result.jit_result, content="Ok([I64(0), I64(17)])")
}

///|
test "wide arithmetic: subtraction propagates unsigned borrow" {
  let source =
    #|(module
    #|  (func (export "test") (param i64 i64 i64 i64) (result i64 i64)
    #|    local.get 0 local.get 1 local.get 2 local.get 3 i64.sub128))
  let result = compare_jit_interp(source, "test", [
    I64(0L),
    I64(0L),
    I64(1L),
    I64(1L),
  ])
  debug_inspect(result.interp_result, content="Ok([I64(-1), I64(-2)])")
  debug_inspect(result.jit_result, content="Ok([I64(-1), I64(-2)])")
}

///|
test "wide arithmetic: conditional signed and unsigned products" {
  let source =
    #|(module
    #|  (func (export "test") (param i32 i64 i64) (result i64 i64)
    #|    local.get 0
    #|    if (result i64 i64)
    #|      local.get 1 local.get 2 i64.mul_wide_s
    #|    else
    #|      local.get 1 local.get 2 i64.mul_wide_u
    #|    end))
  let signed = compare_jit_interp(source, "test", [I32(1), I64(-1L), I64(-1L)])
  debug_inspect(signed.interp_result, content="Ok([I64(1), I64(0)])")
  debug_inspect(signed.jit_result, content="Ok([I64(1), I64(0)])")
  let unsigned = compare_jit_interp(source, "test", [I32(0), I64(-1L), I64(-1L)])
  debug_inspect(unsigned.interp_result, content="Ok([I64(1), I64(-2)])")
  debug_inspect(unsigned.jit_result, content="Ok([I64(1), I64(-2)])")
}
