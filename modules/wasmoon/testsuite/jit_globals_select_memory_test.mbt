///|
test "differential: shaped VMContext globals stay disambiguated from linear memory across O0..O3" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (global $g0 (mut i32) (i32.const 10))
    #|  (global $g1 (mut i64) (i64.const 100))
    #|  (global $g_const i32 (i32.const 7))
    #|  (func $bump (param $delta i32)
    #|    (global.set $g0 (i32.add (global.get $g0) (local.get $delta)))
    #|    (global.set $g1 (i64.add (global.get $g1) (i64.extend_i32_s (local.get $delta))))
    #|    (i32.store (i32.const 48) (i32.const 999))
    #|  )
    #|  (func (export "run") (param $n i32) (result i64)
    #|    (local $i i32)
    #|    (local $acc i64)
    #|    (i32.store (i32.const 0) (i32.const 111))
    #|    (i32.store (i32.const 40) (i32.const 222))
    #|    (i32.store (i32.const 48) (i32.const 333))
    #|    (loop $l
    #|      (if (i32.lt_s (local.get $i) (local.get $n))
    #|        (then
    #|          (i32.store (i32.const 0) (i32.add (i32.load (i32.const 0)) (global.get $g_const)))
    #|          (call $bump (i32.const 3))
    #|          (local.set $acc
    #|            (i64.add
    #|              (local.get $acc)
    #|              (i64.add
    #|                (global.get $g1)
    #|                (i64.extend_i32_s
    #|                  (i32.add (global.get $g0) (i32.load (i32.const 0)))))))
    #|          (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|          (br $l)
    #|        )
    #|      )
    #|    )
    #|    (i64.add (local.get $acc) (i64.extend_i32_s (i32.load (i32.const 48))))
    #|  )
    #|)
  for level in [0, 1, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(wat, "run", [I32(5)], level),
      content="matched",
    )
  }
}

///|
test "differential: 32-bit and 64-bit bit-test select patterns across O0..O3" {
  let wat =
    #|(module
    #|  (func (export "run") (param $x32 i32) (param $x64 i64) (param $m64 i64) (result i64)
    #|    (local $a i64)
    #|    (local $b i64)
    #|    (local $c i64)
    #|    (local $d i64)
    #|    (local.set $a
    #|      (select
    #|        (i64.const 11)
    #|        (i64.const 22)
    #|        (i32.and (local.get $x32) (i32.const 4))))
    #|    (local.set $b
    #|      (select
    #|        (i64.const 33)
    #|        (i64.const 44)
    #|        (i32.eqz (i32.and (local.get $x32) (i32.const 8)))))
    #|    (local.set $c
    #|      (select
    #|        (i64.const 550)
    #|        (i64.const 660)
    #|        (i64.ne
    #|          (i64.and (local.get $x64) (i64.const 0x80000000))
    #|          (i64.const 0))))
    #|    (local.set $d
    #|      (select
    #|        (i64.const 7700)
    #|        (i64.const 8800)
    #|        (i64.eq
    #|          (i64.and (local.get $x64) (local.get $m64))
    #|          (i64.const 0))))
    #|    (i64.add
    #|      (i64.add (local.get $a) (local.get $b))
    #|      (i64.add (local.get $c) (local.get $d)))
    #|  )
    #|)
  let cases : Array[Array[@types.Value]] = [
    [I32(0), I64(0L), I64(0x123456789L)],
    [I32(4), I64(0x80000000L), I64(0x80000000L)],
    [I32(12), I64(-1L), I64(0x100000000L)],
    [I32(8), I64(0x100000000L), I64(0x80000000L)],
  ]
  for level in [0, 1, 2, 3] {
    for args in cases {
      inspect(
        @testsuite.compare_jit_interp_with_opt_level(wat, "run", args, level),
        content="matched",
      )
    }
  }
}

///|
test "differential: ascending and descending constant-offset stores and paired loads across O0..O3" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (func (export "run") (param $base i32) (result i64)
    #|    (i32.store (i32.const 16) (i32.const 0x11223344))
    #|    (i32.store (i32.const 20) (i32.const 0x55667788))
    #|    (i32.store (i32.const 28) (i32.const 0x76543210))
    #|    (i32.store (i32.const 24) (i32.const 0x0fedcba9))
    #|    (drop (i32.load offset=12 (local.get $base)))
    #|    (i32.store offset=8 (local.get $base) (i32.const 0x13572468))
    #|    (i32.store offset=4 (local.get $base) (i32.const 0x24681357))
    #|    (i64.xor
    #|      (i64.xor (i64.load (i32.const 16)) (i64.load (i32.const 24)))
    #|      (i64.add
    #|        (i64.extend_i32_u (i32.load offset=4 (local.get $base)))
    #|        (i64.shl
    #|          (i64.extend_i32_u (i32.load offset=8 (local.get $base)))
    #|          (i64.const 32))))
    #|  )
    #|)
  for level in [0, 1, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(wat, "run", [I32(64)], level),
      content="matched",
    )
  }
}

///|
test "differential: multi-guard call_ref loop specialization and funcref hoisting across O0..O3" {
  let wat =
    #|(module
    #|  (type $bin1 (func (param i32 i32) (result i32)))
    #|  (type $bin2 (func (param i32 i32) (result i32)))
    #|  (global $post_calls (mut i32) (i32.const 0))
    #|  (elem declare func $step_a $step_b $step_alt)
    #|  (func $step_a (type $bin1) (param $acc i32) (param $i i32) (result i32)
    #|    (i32.add (local.get $acc) (i32.add (local.get $i) (i32.const 1))))
    #|  (func $step_b (type $bin2) (param $acc i32) (param $i i32) (result i32)
    #|    (i32.add (local.get $acc) (i32.mul (local.get $i) (i32.const 3))))
    #|  (func $step_alt (type $bin1) (param $acc i32) (param $i i32) (result i32)
    #|    (i32.sub (local.get $acc) (local.get $i)))
    #|  (func $record_post (param $v i32) (result i32)
    #|    (global.set $post_calls (i32.add (global.get $post_calls) (i32.const 10)))
    #|    (i32.add (local.get $v) (global.get $post_calls)))
    #|  (func $drive (param $f (ref $bin1)) (param $g (ref $bin2)) (param $n i32) (result i32)
    #|    (local $i i32)
    #|    (local $acc i32)
    #|    (if (result i32) (i32.gt_s (local.get $n) (i32.const 0))
    #|      (then
    #|        (loop $l
    #|          (local.set $acc
    #|            (call_ref $bin1 (local.get $acc) (local.get $i) (local.get $f)))
    #|          (local.set $acc
    #|            (call_ref $bin2 (local.get $acc) (local.get $i) (local.get $g)))
    #|          (local.set $acc
    #|            (call_ref $bin1 (local.get $acc) (i32.const 2) (ref.func $step_a)))
    #|          (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|          (br_if $l (i32.lt_s (local.get $i) (local.get $n)))
    #|        )
    #|        (call $record_post (local.get $acc)))
    #|      (else (i32.const -1)))
    #|  )
    #|  (func (export "run") (param $mode i32) (param $n i32) (result i32)
    #|    (if (result i32) (local.get $mode)
    #|      (then (call $drive (ref.func $step_a) (ref.func $step_b) (local.get $n)))
    #|      (else (call $drive (ref.func $step_alt) (ref.func $step_b) (local.get $n))))
    #|  )
    #|)
  for level in [0, 1, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(
        wat,
        "run",
        [I32(1), I32(8)],
        level,
      ),
      content="matched",
    )
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(
        wat,
        "run",
        [I32(0), I32(8)],
        level,
      ),
      content="matched",
    )
    inspect(
      @testsuite.compare_jit_interp_with_opt_level(
        wat,
        "run",
        [I32(1), I32(0)],
        level,
      ),
      content="matched",
    )
  }
}
