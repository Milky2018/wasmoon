///|
/// Regression tests for AArch64 shifted-operand instruction selection on i32.
///
/// The lowering currently matches patterns like:
///   i32.add(x, i32.shl(y, const)) -> AddShifted(..., const)
/// and emits AArch64 "shifted register" forms.
///
/// For i32, the shift amount is masked by WebAssembly semantics (amount & 31).
/// If the pattern uses the constant directly (e.g. 32), the JIT can miscompile.
/// Additionally, using 64-bit forms can leave non-zero upper 32 bits, which can
/// break i32-as-boolean conditions when the JIT uses 64-bit CBZ/CBNZ.

///|
test "JIT: i32.add + i32.shl with shift=32 (must mask to 0)" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    ;; (1 << (32 & 31)) == 1
    #|    (i32.add (i32.const 10) (i32.shl (i32.const 1) (i32.const 32)))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "JIT: i32.and + i32.shl with shift=32 (must mask to 0)" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    ;; (1 << (32 & 31)) == 1; (0xFF & 1) == 1
    #|    (i32.and (i32.const 255) (i32.shl (i32.const 1) (i32.const 32)))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "JIT: consecutive i32 shifts use the i32 width" {
  let source =
    #|(module
    #|  (func (export "test") (param i32) (result i32)
    #|    (i32.shl
    #|      (i32.shl (local.get 0) (i32.const 20))
    #|      (i32.const 20))
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp_with_opt_level(source, "test", [I32(1)], 2),
    content="matched",
  )
}

///|
test "JIT: consecutive i32 logical right shifts use the i32 width" {
  let source =
    #|(module
    #|  (func (export "test") (param i32) (result i32)
    #|    (i32.shr_u
    #|      (i32.shr_u (local.get 0) (i32.const 20))
    #|      (i32.const 20))
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp_with_opt_level(source, "test", [I32(-1)], 2),
    content="matched",
  )
}

///|
test "JIT: consecutive i32 arithmetic right shifts use the i32 width" {
  let source =
    #|(module
    #|  (func (export "test") (param i32) (result i32)
    #|    (i32.shr_s
    #|      (i32.shr_s (local.get 0) (i32.const 20))
    #|      (i32.const 20))
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp_with_opt_level(
      source,
      "test",
      [I32(-2147483648)],
      2,
    ),
    content="matched",
  )
}

///|
test "JIT: i32 boolean via br_if must use low 32 bits" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    (block (result i32)
    #|      (i32.const 1)
    #|      ;; 0x80000000 + (1 << 31) wraps to 0 in i32.
    #|      ;; If the JIT computes it in 64-bit and tests the full 64-bit value,
    #|      ;; it may branch incorrectly (upper bits non-zero).
    #|      (br_if 0 (i32.add (i32.const 0x80000000) (i32.shl (i32.const 1) (i32.const 31))))
    #|      (drop)
    #|      (i32.const 42)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "JIT: XOR with constant rotations in either operand and width" {
  let source =
    #|(module
    #|  (func (export "left") (param i32 i32) (result i32)
    #|    (i32.xor (i32.rotl (local.get 0) (i32.const 33)) (local.get 1)))
    #|  (func (export "right") (param i64 i64) (result i64)
    #|    (i64.xor (local.get 0) (i64.rotr (local.get 1) (i64.const -1)))))
  inspect(
    @testsuite.compare_jit_interp(source, "left", [I32(-17), I32(37)]),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(source, "right", [I64(37L), I64(-17L)]),
    content="matched",
  )
}
