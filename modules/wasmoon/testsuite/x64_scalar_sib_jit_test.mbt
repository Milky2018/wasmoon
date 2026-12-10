///|
test "JIT: runtime ctz, immediate shifts/rotates, and immediate ALU match interpreter" {
  let source =
    #|(module
    #|  (func (export "i32_ops") (param i32 i32) (result i32)
    #|    (local $x i32)
    #|    (local.set $x
    #|      (i32.xor
    #|        (i32.rotr (i32.add (local.get 0) (i32.const 127)) (i32.const 13))
    #|        (i32.rotl (i32.sub (local.get 0) (i32.const -2147483648)) (local.get 1))))
    #|    (i32.add
    #|      (i32.ctz (local.get 0))
    #|      (i32.add
    #|        (i32.mul (local.get $x) (i32.const 37))
    #|        (i32.shl (local.get 1) (i32.const 2)))))
    #|  (func (export "i64_ops") (param i64 i64) (result i64)
    #|    (local $x i64)
    #|    (local.set $x
    #|      (i64.xor
    #|        (i64.rotr (i64.add (local.get 0) (i64.const 2147483648)) (i64.const 14))
    #|        (i64.rotl (i64.and (local.get 0) (i64.const 4294967295)) (local.get 1))))
    #|    (i64.add
    #|      (i64.ctz (local.get 0))
    #|      (i64.add
    #|        (i64.mul (local.get $x) (i64.const -19))
    #|        (i64.shl (local.get 1) (i64.const 3)))))
    #|)
  for a in [0, 1, -1, 0x40000000, -2147483648, 0x12345678] {
    for b in [0, 1, 7, 31, 33] {
      assert_true(
        @testsuite.compare_result_is_match(
          @testsuite.compare_jit_interp(source, "i32_ops", [I32(a), I32(b)]),
        ),
      )
    }
  }
  for
    a in [
      0L, 1L, -1L, 0x100000000L, -0x80000000L, -9223372036854775808L, 0x123456789ABCDEF0L,
    ] {
    for b in [0L, 1L, 19L, 63L, 65L] {
      assert_true(
        @testsuite.compare_result_is_match(
          @testsuite.compare_jit_interp(source, "i64_ops", [I64(a), I64(b)]),
        ),
      )
    }
  }
}

///|
test "JIT: zero-immediate comparisons and branches match interpreter across all predicates" {
  let source =
    #|(module
    #|  (func (export "cmp_zero_i64") (param i64) (result i32)
    #|    (local $acc i32)
    #|    (local.set $acc
    #|      (i32.or
    #|        (i32.shl (i64.eq (local.get 0) (i64.const 0)) (i32.const 0))
    #|        (i32.or
    #|          (i32.shl (i64.ne (local.get 0) (i64.const 0)) (i32.const 1))
    #|          (i32.or
    #|            (i32.shl (i64.lt_s (local.get 0) (i64.const 0)) (i32.const 2))
    #|            (i32.or
    #|              (i32.shl (i64.le_s (local.get 0) (i64.const 0)) (i32.const 3))
    #|              (i32.or
    #|                (i32.shl (i64.gt_s (local.get 0) (i64.const 0)) (i32.const 4))
    #|                (i32.shl (i64.ge_s (local.get 0) (i64.const 0)) (i32.const 5))))))))
    #|    (local.set $acc
    #|      (i32.or
    #|        (local.get $acc)
    #|        (i32.or
    #|          (i32.shl (i64.lt_u (local.get 0) (i64.const 0)) (i32.const 6))
    #|          (i32.or
    #|            (i32.shl (i64.le_u (local.get 0) (i64.const 0)) (i32.const 7))
    #|            (i32.or
    #|              (i32.shl (i64.gt_u (local.get 0) (i64.const 0)) (i32.const 8))
    #|              (i32.shl (i64.ge_u (local.get 0) (i64.const 0)) (i32.const 9)))))))
    #|    (if (result i32) (i64.lt_s (local.get 0) (i64.const 0))
    #|      (then (i32.add (local.get $acc) (i32.const 1024)))
    #|      (else (local.get $acc))))
    #|)
  for value in [-9223372036854775808L, -1L, 0L, 1L, 9223372036854775807L] {
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp(source, "cmp_zero_i64", [I64(value)]),
      ),
    )
  }
}

///|
test "JIT: SIB indexed loads and stores handle both dirty wrapped i32 and proven zero-extended i32 indices" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func (export "sib_roundtrip") (param $dirty i64) (param $clean i32) (result i64)
    #|    (local $idx_dirty i32)
    #|    (local $idx_clean i32)
    #|    (local.set $idx_dirty (i32.wrap_i64 (local.get $dirty)))
    #|    (local.set $idx_clean (i32.and (i32.add (local.get $clean) (i32.const 1)) (i32.const 15)))
    #|    (i64.store offset=32
    #|      (i32.shl (local.get $idx_dirty) (i32.const 3))
    #|      (i64.const 0x1122334455667788))
    #|    (i32.store offset=256
    #|      (i32.shl (local.get $idx_clean) (i32.const 2))
    #|      (i32.const -123456789))
    #|    (i64.add
    #|      (i64.load offset=32 (i32.shl (local.get $idx_dirty) (i32.const 3)))
    #|      (i64.load32_s offset=256 (i32.shl (local.get $idx_clean) (i32.const 2)))))
    #|)
  // Pass high bits 0x7FFFFFFF_00000003 in $dirty so failing to clear bits 32..63
  // before SIB scaling would fault out of bounds instead of accessing index 3.
  let dirty = 0x7FFFFFFF00000003L
  assert_true(
    @testsuite.compare_result_is_match(
      @testsuite.compare_jit_interp(source, "sib_roundtrip", [
        I64(dirty),
        I32(4),
      ]),
    ),
  )
}

///|
test "JIT: 32-bit and 64-bit byte-swap trees match interpreter across bor, bxor, iadd, and rotate forms" {
  let source =
    #|(module
    #|  (func (export "bswap32_variants") (param $x i32) (result i64)
    #|    (local $flat_or i32)
    #|    (local $flat_add i32)
    #|    (local $rot_butterfly i32)
    #|    (local $half i32)
    #|    (local.set $flat_or
    #|      (i32.or
    #|        (i32.or
    #|          (i32.and (i32.shl (local.get $x) (i32.const 8)) (i32.const 0x00FF0000))
    #|          (i32.shl (local.get $x) (i32.const 24)))
    #|        (i32.or
    #|          (i32.and (i32.shr_u (local.get $x) (i32.const 8)) (i32.const 0x0000FF00))
    #|          (i32.shr_u (local.get $x) (i32.const 24)))))
    #|    (local.set $flat_add
    #|      (i32.add
    #|        (i32.add
    #|          (i32.and (i32.shl (local.get $x) (i32.const 8)) (i32.const 0x00FF0000))
    #|          (i32.shl (local.get $x) (i32.const 24)))
    #|        (i32.add
    #|          (i32.and (i32.shr_u (local.get $x) (i32.const 8)) (i32.const 0x0000FF00))
    #|          (i32.shr_u (local.get $x) (i32.const 24)))))
    #|    (local.set $half
    #|      (i32.xor
    #|        (i32.shr_u (i32.and (local.get $x) (i32.const 0xFF00FF00)) (i32.const 8))
    #|        (i32.shl (i32.and (local.get $x) (i32.const 0x00FF00FF)) (i32.const 8))))
    #|    (local.set $rot_butterfly (i32.rotl (local.get $half) (i32.const 16)))
    #|    (i64.add
    #|      (i64.extend_i32_u (local.get $flat_or))
    #|      (i64.add
    #|        (i64.extend_i32_u (local.get $flat_add))
    #|        (i64.extend_i32_u (local.get $rot_butterfly)))))
    #|  (func (export "bswap64_flat") (param $x i64) (result i64)
    #|    (i64.or
    #|      (i64.or
    #|        (i64.or
    #|          (i64.and (i64.shl (local.get $x) (i64.const 40)) (i64.const 0x00FF000000000000))
    #|          (i64.shl (local.get $x) (i64.const 56)))
    #|        (i64.or
    #|          (i64.and (i64.shl (local.get $x) (i64.const 24)) (i64.const 0x0000FF0000000000))
    #|          (i64.and (i64.shl (local.get $x) (i64.const 8)) (i64.const 0x000000FF00000000))))
    #|      (i64.or
    #|        (i64.or
    #|          (i64.and (i64.shr_u (local.get $x) (i64.const 8)) (i64.const 0x00000000FF000000))
    #|          (i64.and (i64.shr_u (local.get $x) (i64.const 24)) (i64.const 0x0000000000FF0000)))
    #|        (i64.or
    #|          (i64.and (i64.shr_u (local.get $x) (i64.const 40)) (i64.const 0x000000000000FF00))
    #|          (i64.shr_u (local.get $x) (i64.const 56))))))
    #|)
  for value in [0, 1, -1, 0x12345678, -2147483648, 0x7F80FF01] {
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp(source, "bswap32_variants", [I32(value)]),
      ),
    )
  }
  for
    value in [
      0L, 1L, -1L, 0x0123456789ABCDEFL, -9223372036854775808L, 0x800102030405067FL,
    ] {
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp(source, "bswap64_flat", [I64(value)]),
      ),
    )
  }
}

///|
test "JIT: fused 128-bit wide multiplies and vector/float constant fast paths match interpreter" {
  let source =
    #|(module
    #|  (func $mul128_hi_first (param $a i64) (param $b i64) (result i64)
    #|    (local $al i64) (local $ah i64) (local $bl i64) (local $bh i64)
    #|    (local $p0 i64) (local $p1 i64) (local $p2 i64) (local $p3 i64)
    #|    (local $cy i64) (local $hi i64) (local $lo i64)
    #|    (local.set $al (i64.and (local.get $a) (i64.const 0xFFFFFFFF)))
    #|    (local.set $ah (i64.shr_u (local.get $a) (i64.const 32)))
    #|    (local.set $bl (i64.and (local.get $b) (i64.const 0xFFFFFFFF)))
    #|    (local.set $bh (i64.shr_u (local.get $b) (i64.const 32)))
    #|    (local.set $p0 (i64.mul (local.get $al) (local.get $bl)))
    #|    (local.set $p1 (i64.mul (local.get $al) (local.get $bh)))
    #|    (local.set $p2 (i64.mul (local.get $ah) (local.get $bl)))
    #|    (local.set $p3 (i64.mul (local.get $ah) (local.get $bh)))
    #|    (local.set $cy
    #|      (i64.shr_u
    #|        (i64.add
    #|          (i64.shr_u (local.get $p0) (i64.const 32))
    #|          (i64.add
    #|            (i64.and (local.get $p1) (i64.const 0xFFFFFFFF))
    #|            (i64.and (local.get $p2) (i64.const 0xFFFFFFFF))))
    #|        (i64.const 32)))
    #|    (local.set $hi
    #|      (i64.add
    #|        (local.get $p3)
    #|        (i64.add
    #|          (i64.shr_u (local.get $p1) (i64.const 32))
    #|          (i64.add (i64.shr_u (local.get $p2) (i64.const 32)) (local.get $cy)))))
    #|    (local.set $lo (i64.mul (local.get $b) (local.get $a)))
    #|    (i64.xor (local.get $hi) (i64.rotl (local.get $lo) (i64.const 7))))
    #|  (func (export "wide_and_consts") (param $a i64) (param $b i64) (result i64)
    #|    (local $v0 v128) (local $v1 v128) (local $vr v128)
    #|    (local.set $v0 (v128.const i64x2 0 0))
    #|    (local.set $v1 (v128.const i64x2 -1 -1))
    #|    (local.set $vr (v128.const i32x4 0x0F0F0F0F 0x0F0F0F0F 0x0F0F0F0F 0x0F0F0F0F))
    #|    (i64.add
    #|      (call $mul128_hi_first (local.get $a) (local.get $b))
    #|      (i64.add
    #|        (call $mul128_hi_first (local.get $a) (local.get $a))
    #|        (i64.add
    #|          (i64.reinterpret_f64 (f64.add (f64.const 0.0) (f64.const -0.0)))
    #|          (i64.add
    #|            (i64.reinterpret_f64 (f64.const -0.0))
    #|            (i64x2.extract_lane 1 (v128.xor (v128.or (local.get $v0) (local.get $v1)) (local.get $vr))))))))
    #|)
  let values = [
    0L, 1L, -1L, 0xFFFFFFFFL, 0x123456789ABCDEF0L, -0x76543210FEDCBA98L,
  ]
  for a in values {
    for b in values {
      assert_true(
        @testsuite.compare_result_is_match(
          @testsuite.compare_jit_interp(source, "wide_and_consts", [
            I64(a),
            I64(b),
          ]),
        ),
      )
    }
  }
}
