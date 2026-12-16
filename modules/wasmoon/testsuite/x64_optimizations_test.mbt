///|
test "x64 float compare branches preserve IEEE NaN and signed-zero semantics" {
  let source =
    #|(module
    #|  (func $f64_suite (param $a f64) (param $b f64) (result i32)
    #|    (local $acc i32)
    #|    (if (f64.eq (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 1)))))
    #|    (if (f64.ne (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 2)))))
    #|    (if (f64.lt (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 4)))))
    #|    (if (f64.le (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 8)))))
    #|    (if (f64.gt (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 16)))))
    #|    (if (f64.ge (local.get $a) (local.get $b))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 32)))))
    #|    (if (i32.eqz (f64.eq (local.get $a) (local.get $b)))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 64)))))
    #|    (if (i32.eqz (f64.lt (local.get $a) (local.get $b)))
    #|      (then (local.set $acc (i32.or (local.get $acc) (i32.const 128)))))
    #|    (local.get $acc))
    #|  (func (export "test") (result i32)
    #|    (local $nan f64)
    #|    (local.set $nan (f64.reinterpret_i64 (i64.const 0x7ff8000000000001)))
    #|    (i32.add
    #|      (i32.add
    #|        (call $f64_suite (f64.const 1.5) (f64.const 2.5))
    #|        (i32.shl (call $f64_suite (f64.const 0.0) (f64.const -0.0)) (i32.const 8)))
    #|      (i32.add
    #|        (i32.shl (call $f64_suite (local.get $nan) (f64.const 1.0)) (i32.const 16))
    #|        (i32.shl (call $f64_suite (local.get $nan) (local.get $nan)) (i32.const 24))))))
  for level in [0, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(source, "test", [], level),
      content="matched",
    )
  }
}

///|
test "x64 bit-test branches handle i32 and i64 immediate and register masks" {
  let source =
    #|(module
    #|  (func $check (param $x i32) (param $y i64) (param $m i64) (result i32)
    #|    (local $out i32)
    #|    (if (i32.and (local.get $x) (i32.const 0x80000000))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 1)))))
    #|    (if (i32.eqz (i32.and (local.get $x) (i32.const 0x10)))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 2)))))
    #|    (if (i64.ne (i64.and (local.get $y) (i64.const 0x80000000)) (i64.const 0))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 4)))))
    #|    (if (i64.ne (i64.and (local.get $y) (i64.const -16)) (i64.const 0))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 8)))))
    #|    (if (i64.ne (i64.and (local.get $y) (i64.const 0x10000000000)) (i64.const 0))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 16)))))
    #|    (if (i64.eq (i64.and (local.get $y) (local.get $m)) (i64.const 0))
    #|      (then (local.set $out (i32.add (local.get $out) (i32.const 32)))))
    #|    (local.get $out))
    #|  (func (export "test") (result i32)
    #|    (i32.add
    #|      (call $check (i32.const -16) (i64.const 0x10000000000) (i64.const 0x80000000))
    #|      (i32.shl
    #|        (call $check (i32.const 7) (i64.const 0x80000001) (i64.const 0x80000000))
    #|        (i32.const 8)))))
  for level in [0, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(source, "test", [], level),
      content="matched",
    )
  }
}

///|
test "x64 immediate stores, SIB scales, LEA multiplies, negation, and copysign match interpreter" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func (export "test") (result i64)
    #|    (local $i i32)
    #|    (local $acc i64)
    #|    (loop $L
    #|      (i32.store8 offset=4 (local.get $i) (i32.const 0x5a))
    #|      (i32.store16 offset=64 (i32.shl (local.get $i) (i32.const 1)) (i32.const 0x1234))
    #|      (i32.store offset=128 (i32.shl (local.get $i) (i32.const 2)) (i32.const -1))
    #|      (i64.store offset=256 (i32.shl (local.get $i) (i32.const 3)) (i64.const -42))
    #|      (i64.store offset=512 (i32.shl (local.get $i) (i32.const 3)) (i64.const 0x10000000005))
    #|      (local.set $acc
    #|        (i64.add
    #|          (local.get $acc)
    #|          (i64.add
    #|            (i64.sub (i64.const 0) (i64.extend_i32_s (i32.mul (local.get $i) (i32.const 3))))
    #|            (i64.mul (i64.extend_i32_u (i32.mul (local.get $i) (i32.const 5))) (i64.const 9)))))
    #|      (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|      (br_if $L (i32.lt_u (local.get $i) (i32.const 8))))
    #|    (i64.add
    #|      (local.get $acc)
    #|      (i64.add
    #|        (i64.add
    #|          (i64.load8_u offset=7 (i32.const 0))
    #|          (i64.load16_u offset=70 (i32.const 0)))
    #|        (i64.add
    #|          (i64.add (i64.load32_s offset=140 (i32.const 0)) (i64.load offset=280 (i32.const 0)))
    #|          (i64.add
    #|            (i64.load offset=536 (i32.const 0))
    #|            (i64.reinterpret_f64 (f64.copysign (f64.const 3.25) (f64.const -1.0)))))))))
  for level in [0, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(source, "test", [], level),
      content="matched",
    )
  }
}

///|
test "x64 reference compare/select fusion and i31 immediate shifts match interpreter" {
  let source =
    #|(module
    #|  (type $box (struct (field (mut i32))))
    #|  (func $pick (param $a (ref null $box)) (param $b (ref null $box)) (result i32)
    #|    (local $chosen (ref null $box))
    #|    (local.set $chosen
    #|      (select (result (ref null $box))
    #|        (local.get $b)
    #|        (local.get $a)
    #|        (ref.is_null (local.get $a))))
    #|    (if (result i32) (ref.eq (local.get $chosen) (local.get $b))
    #|      (then (struct.get $box 0 (local.get $chosen)))
    #|      (else (i32.add (struct.get $box 0 (local.get $chosen)) (i32.const 100)))))
    #|  (func (export "test") (result i32)
    #|    (local $x (ref $box))
    #|    (local $y (ref $box))
    #|    (local $r i31ref)
    #|    (local.set $x (struct.new $box (i32.const 11)))
    #|    (local.set $y (struct.new $box (i32.const 29)))
    #|    (local.set $r (ref.i31 (i32.const -17)))
    #|    (i32.add
    #|      (i32.add
    #|        (call $pick (ref.null $box) (local.get $y))
    #|        (call $pick (local.get $x) (local.get $y)))
    #|      (i32.add
    #|        (i31.get_s (local.get $r))
    #|        (i32.and (i31.get_u (local.get $r)) (i32.const 0xff))))))
  for level in [0, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(source, "test", [], level),
      content="matched",
    )
  }
}

///|
test "x64 SIMD immediate shifts, predicates, shuffles, and relaxed ops match interpreter" {
  let source =
    #|(module
    #|  (func (export "test") (result i64)
    #|    (local $a v128)
    #|    (local $b v128)
    #|    (local $m v128)
    #|    (local $acc i64)
    #|    (local.set $a (v128.const i8x16 -128 -64 -1 0 1 63 127 -33 10 -20 30 -40 50 -60 70 -80))
    #|    (local.set $b (v128.const i16x8 -32768 -256 -1 0 1 256 32767 -12345))
    #|    (local.set $m (v128.const i32x4 -1 0 -1 0))
    #|    (local.set $a
    #|      (v128.xor
    #|        (i8x16.shl (local.get $a) (i32.const 1))
    #|        (v128.xor
    #|          (i8x16.shr_u (local.get $a) (i32.const 3))
    #|          (i8x16.shr_s (local.get $a) (i32.const 5)))))
    #|    (local.set $b
    #|      (v128.xor
    #|        (i16x8.shl (local.get $b) (i32.const 0))
    #|        (v128.xor
    #|          (i16x8.shr_s (local.get $b) (i32.const 4))
    #|          (i32x4.shr_s (local.get $b) (i32.const 7)))))
    #|    (local.set $b
    #|      (v128.xor
    #|        (i64x2.shr_s (local.get $b) (i32.const 19))
    #|        (i64x2.shr_s (local.get $b) (i32.const 63))))
    #|    ;; pshufd, palignr forward/reverse, single-source pshufb, and two-source pshufb
    #|    (local.set $a
    #|      (i8x16.shuffle 4 5 6 7 0 1 2 3 12 13 14 15 8 9 10 11 (local.get $a) (local.get $b)))
    #|    (local.set $a
    #|      (i8x16.shuffle 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 (local.get $a) (local.get $b)))
    #|    (local.set $a
    #|      (i8x16.shuffle 21 22 23 24 25 26 27 28 29 30 31 0 1 2 3 4 (local.get $a) (local.get $b)))
    #|    (local.set $a
    #|      (i8x16.shuffle 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1 0 (local.get $a) (local.get $b)))
    #|    ;; i64x2.eq/ne, bitselect, relaxed laneselect, relaxed q15mulr_s, relaxed trunc
    #|    (local.set $a
    #|      (v128.bitselect
    #|        (i64x2.eq (local.get $a) (local.get $a))
    #|        (i64x2.ne (local.get $a) (local.get $b))
    #|        (local.get $m)))
    #|    (local.set $a
    #|      (i16x8.relaxed_laneselect (local.get $a) (local.get $b) (local.get $m)))
    #|    (local.set $a
    #|      (i16x8.relaxed_q15mulr_s (local.get $a) (v128.const i16x8 16384 -16384 8192 -8192 4096 2048 1024 -1024)))
    #|    (local.set $b
    #|      (v128.xor
    #|        (i32x4.relaxed_trunc_f32x4_s (v128.const f32x4 -12.75 0.0 42.5 1024.25))
    #|        (i32x4.relaxed_trunc_f64x2_s_zero (v128.const f64x2 -99.875 12345.5))))
    #|    (local.set $acc
    #|      (i64.extend_i32_u
    #|        (i32.add
    #|          (i32.add
    #|            (i16x8.bitmask (v128.const i16x8 -32768 256 -1 0 32767 -256 1 -128))
    #|            (i32.shl (v128.any_true (local.get $a)) (i32.const 8)))
    #|          (i32.shl (i64x2.all_true (v128.const i64x2 1 -1)) (i32.const 9)))))
    #|    (i64.xor
    #|      (local.get $acc)
    #|      (i64.xor
    #|        (i64x2.extract_lane 0 (local.get $a))
    #|        (i64x2.extract_lane 0 (local.get $b))))))
  for level in [0, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(source, "test", [], level),
      content="matched",
    )
  }
}
