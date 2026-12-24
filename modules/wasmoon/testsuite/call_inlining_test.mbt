///|
test "call inlining: multi-block branching, br_table, and trapping arms match interpreter" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func $classify (param $mode i32) (param $x i32) (result i32)
    #|    (block $b2
    #|      (block $b1
    #|        (block $b0
    #|          (br_table $b0 $b1 $b2 (local.get $mode)))
    #|        (if (i32.lt_s (local.get $x) (i32.const 0))
    #|          (then (return (i32.const 0))))
    #|        (if (i32.gt_s (local.get $x) (i32.const 100))
    #|          (then (return (i32.const 100))))
    #|        (return (local.get $x)))
    #|      (return (i32.xor (local.get $x) (i32.const 0x5a))))
    #|    (unreachable))
    #|  (func $wrap0 (param $x i32) (result i32)
    #|    (call $classify (i32.const 0) (local.get $x)))
    #|  (func (export "run_loop") (param $n i32) (result i32)
    #|    (local $i i32) (local $acc i32)
    #|    (loop $l
    #|      (if (i32.lt_s (local.get $i) (local.get $n))
    #|        (then
    #|          (local.set $acc
    #|            (i32.add
    #|              (local.get $acc)
    #|              (i32.add
    #|                (call $wrap0 (i32.sub (local.get $i) (i32.const 10)))
    #|                (call $classify (i32.const 1) (local.get $i)))))
    #|          (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|          (br $l))))
    #|    (local.get $acc))
    #|  (func (export "run_trap") (param $mode i32) (result i32)
    #|    (call $classify (local.get $mode) (i32.const 7))))
  for mode in [@testsuite.Nova, Jit, Osr] {
    inspect(
      @testsuite.compare_jit_interp(source, "run_loop", [I32(150)], mode~),
      content="matched",
    )
  }
  for mode in [@testsuite.Nova, Jit] {
    inspect(
      @testsuite.compare_jit_interp(source, "run_trap", [I32(1)], mode~),
      content="matched",
    )
    assert_true(
      @testsuite.compare_result_errors_contain(
        @testsuite.compare_jit_interp(source, "run_trap", [I32(2)], mode~),
        "unreachable",
      ),
    )
  }
}

///|
test "call inlining: short scalar and read-only memory loops plus recursive wrappers match interpreter" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data (i32.const 0) "abcdefghabcdefgh")
    #|  (data (i32.const 32) "abcdefghabcdefgz")
    #|  (func $fib (param $n i32) (result i64)
    #|    (local $i i32) (local $a i64) (local $b i64) (local $t i64)
    #|    (local.set $a (i64.const 0))
    #|    (local.set $b (i64.const 1))
    #|    (block $exit
    #|      (loop $loop
    #|        (br_if $exit (i32.ge_u (local.get $i) (local.get $n)))
    #|        (local.set $t (i64.add (local.get $a) (local.get $b)))
    #|        (local.set $a (local.get $b))
    #|        (local.set $b (local.get $t))
    #|        (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|        (br $loop)))
    #|    (local.get $a))
    #|  (func $memcmp_short (param $a i32) (param $b i32) (param $n i32) (result i32)
    #|    (local $va i32) (local $vb i32)
    #|    (if (i32.eqz (local.get $n))
    #|      (then (return (i32.const 0))))
    #|    (block $diff
    #|      (loop $next
    #|        (local.set $va (i32.load8_u (local.get $a)))
    #|        (local.set $vb (i32.load8_u (local.get $b)))
    #|        (br_if $diff (i32.ne (local.get $va) (local.get $vb)))
    #|        (local.set $a (i32.add (local.get $a) (i32.const 1)))
    #|        (local.set $b (i32.add (local.get $b) (i32.const 1)))
    #|        (local.set $n (i32.sub (local.get $n) (i32.const 1)))
    #|        (br_if $next (local.get $n))
    #|        (return (i32.const 0))))
    #|    (i32.sub (local.get $va) (local.get $vb)))
    #|  (func $mut_a (param $x i32) (result i32)
    #|    (if (result i32) (i32.le_s (local.get $x) (i32.const 0))
    #|      (then (i32.const 1))
    #|      (else (call $mut_b (i32.sub (local.get $x) (i32.const 1))))))
    #|  (func $mut_b (param $x i32) (result i32)
    #|    (call $mut_a (local.get $x)))
    #|  (func (export "test") (result i64)
    #|    (local $i i32) (local $sum i64)
    #|    (loop $l
    #|      (local.set $sum (i64.add (local.get $sum) (call $fib (i32.const 20))))
    #|      (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|      (br_if $l (i32.lt_u (local.get $i) (i32.const 32))))
    #|    (i64.add
    #|      (local.get $sum)
    #|      (i64.extend_i32_s
    #|        (i32.add
    #|          (i32.add
    #|            (call $memcmp_short (i32.const 0) (i32.const 32) (i32.const 8))
    #|            (call $memcmp_short (i32.const 0) (i32.const 32) (i32.const 16)))
    #|          (call $mut_b (i32.const 9)))))))
  for mode in [@testsuite.Nova, Jit, Osr] {
    inspect(
      @testsuite.compare_jit_interp(source, "test", [], mode~),
      content="matched",
    )
  }
}

///|
test "call inlining: void multi-block 128-bit store helpers match interpreter across Jit, Nova, and Osr" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func $ashl128 (param $dst i32) (param $lo i64) (param $hi i64) (param $sh i32)
    #|    (if (i32.ge_s (local.get $sh) (i32.const 64))
    #|      (then
    #|        (i64.store (local.get $dst) (i64.const 0))
    #|        (i64.store offset=8 (local.get $dst)
    #|          (i64.shl (local.get $lo) (i64.extend_i32_u (i32.and (local.get $sh) (i32.const 63)))))
    #|        (return)))
    #|    (if (i32.eqz (local.get $sh))
    #|      (then
    #|        (i64.store (local.get $dst) (local.get $lo))
    #|        (i64.store offset=8 (local.get $dst) (local.get $hi))
    #|        (return)))
    #|    (i64.store (local.get $dst)
    #|      (i64.shl (local.get $lo) (i64.extend_i32_u (local.get $sh))))
    #|    (i64.store offset=8 (local.get $dst)
    #|      (i64.or
    #|        (i64.shl (local.get $hi) (i64.extend_i32_u (local.get $sh)))
    #|        (i64.shr_u (local.get $lo)
    #|          (i64.extend_i32_u (i32.sub (i32.const 64) (local.get $sh)))))))
    #|  (func (export "run") (param $n i32) (result i64)
    #|    (local $i i32) (local $lo i64) (local $hi i64)
    #|    (local.set $lo (i64.const 0x0123456789abcdef))
    #|    (local.set $hi (i64.const 0x1122334455667788))
    #|    (loop $l
    #|      (call $ashl128 (i32.const 16) (local.get $lo) (local.get $hi) (i32.const 13))
    #|      (local.set $lo (i64.xor (local.get $lo) (i64.load (i32.const 24))))
    #|      (local.set $hi (i64.add (local.get $hi) (i64.load (i32.const 16))))
    #|      (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|      (br_if $l (i32.lt_s (local.get $i) (local.get $n))))
    #|    (i64.xor (local.get $lo) (local.get $hi))))
  for mode in [@testsuite.Nova, Jit, Osr] {
    inspect(
      @testsuite.compare_jit_interp(source, "run", [I32(32)], mode~),
      content="matched",
    )
  }
}

///|
test "call inlining: Wasm-GC fresh multi-block closures and polymorphic call_ref loops match interpreter" {
  let source =
    #|(module
    #|  (rec
    #|    (type $fn_ty (func (param (ref $clos) i32) (result i32)))
    #|    (type $clos (struct (field (ref $fn_ty)) (field i32))))
    #|  (elem declare func $f_add $f_clamp)
    #|  (func $f_add (type $fn_ty) (param $c (ref $clos)) (param $x i32) (result i32)
    #|    (i32.add (local.get $x) (struct.get $clos 1 (local.get $c))))
    #|  (func $f_clamp (type $fn_ty) (param $c (ref $clos)) (param $x i32) (result i32)
    #|    (if (result i32) (i32.gt_s (local.get $x) (struct.get $clos 1 (local.get $c)))
    #|      (then (struct.get $clos 1 (local.get $c)))
    #|      (else (local.get $x))))
    #|  (func $apply (param $c (ref $clos)) (param $x i32) (result i32)
    #|    (call_ref $fn_ty (local.get $c) (local.get $x) (struct.get $clos 0 (local.get $c))))
    #|  (func (export "run") (param $n i32) (result i32)
    #|    (local $i i32) (local $acc i32) (local $c1 (ref $clos)) (local $c2 (ref $clos)) (local $cur (ref $clos))
    #|    (local.set $c1 (struct.new $clos (ref.func $f_add) (i32.const 3)))
    #|    (local.set $c2 (struct.new $clos (ref.func $f_clamp) (i32.const 50)))
    #|    (loop $l
    #|      (if (i32.lt_s (local.get $i) (local.get $n))
    #|        (then
    #|          (local.set $cur
    #|            (if (result (ref $clos)) (i32.and (local.get $i) (i32.const 1))
    #|              (then (local.get $c1))
    #|              (else (local.get $c2))))
    #|          (local.set $acc
    #|            (i32.add
    #|              (call_ref $fn_ty
    #|                (local.get $cur)
    #|                (local.get $acc)
    #|                (struct.get $clos 0 (local.get $cur)))
    #|              (call $apply
    #|                (struct.new $clos (ref.func $f_clamp) (i32.const 1000))
    #|                (i32.add (local.get $i) (i32.const 1)))))
    #|          (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|          (br $l))))
    #|    (local.get $acc)))
  inspect(
    @testsuite.compare_jit_interp(source, "run", [I32(64)]),
    content="matched",
  )
}
