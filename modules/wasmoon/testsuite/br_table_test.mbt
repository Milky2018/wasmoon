///|
/// Tests for br_table instruction - simplified from br_table.wast
/// Excludes the "large" function test which has ~16000 targets

///|
test "br_table_empty" {
  let source =
    #|(module
    #|  (func (export "empty") (param i32) (result i32)
    #|    (block (br_table 0 (local.get 0)) (return (i32.const 21)))
    #|    (i32.const 22)
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp(source, "empty", [I32(0)]),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(source, "empty", [I32(1)]),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(source, "empty", [I32(-1)]),
    content="matched",
  )
}

///|
test "br_table_singleton" {
  let source =
    #|(module
    #|  (func (export "singleton") (param i32) (result i32)
    #|    (block
    #|      (block
    #|        (br_table 1 0 (local.get 0))
    #|        (return (i32.const 21))
    #|      )
    #|      (return (i32.const 20))
    #|    )
    #|    (i32.const 22)
    #|  )
    #|)
  // index 0 -> branch to label 1 -> returns 22
  inspect(
    @testsuite.compare_jit_interp(source, "singleton", [I32(0)]),
    content="matched",
  )
  // index 1 -> branch to label 0 (default) -> returns 20
  inspect(
    @testsuite.compare_jit_interp(source, "singleton", [I32(1)]),
    content="matched",
  )
  // index >= table length -> use default (label 0) -> returns 20
  inspect(
    @testsuite.compare_jit_interp(source, "singleton", [I32(11)]),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(source, "singleton", [I32(-1)]),
    content="matched",
  )
}

///|
test "br_table_singleton_value" {
  let source =
    #|(module
    #|  (func (export "singleton-value") (param i32) (result i32)
    #|    (block (result i32)
    #|      (drop
    #|        (block (result i32)
    #|          (br_table 0 1 (i32.const 33) (local.get 0))
    #|          (return (i32.const 31))
    #|        )
    #|      )
    #|      (i32.const 32)
    #|    )
    #|  )
    #|)
  // index 0 -> label 0 (inner block) with value 33, dropped, returns 32
  inspect(
    @testsuite.compare_jit_interp(source, "singleton-value", [I32(0)]),
    content="matched",
  )
  // index 1 -> label 1 (outer block, default) with value 33, returns 33
  inspect(
    @testsuite.compare_jit_interp(source, "singleton-value", [I32(1)]),
    content="matched",
  )
  // index >= 2 -> default (label 1) with value 33, returns 33
  inspect(
    @testsuite.compare_jit_interp(source, "singleton-value", [I32(11)]),
    content="matched",
  )
}

///|
test "br_table_multiple" {
  let source =
    #|(module
    #|  (func (export "multiple") (param i32) (result i32)
    #|    (block
    #|      (block
    #|        (block
    #|          (block
    #|            (block
    #|              (br_table 3 2 1 0 4 (local.get 0))
    #|              (return (i32.const 99))
    #|            )
    #|            (return (i32.const 100))
    #|          )
    #|          (return (i32.const 101))
    #|        )
    #|        (return (i32.const 102))
    #|      )
    #|      (return (i32.const 103))
    #|    )
    #|    (i32.const 104)
    #|  )
    #|)
  // index 0 -> label 3 -> return 103
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(0)]),
    content="matched",
  )
  // index 1 -> label 2 -> return 102
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(1)]),
    content="matched",
  )
  // index 2 -> label 1 -> return 101
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(2)]),
    content="matched",
  )
  // index 3 -> label 0 -> return 100
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(3)]),
    content="matched",
  )
  // index 4 -> label 4 (default) -> return 104
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(4)]),
    content="matched",
  )
  // index >= 5 -> default -> return 104
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(5)]),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(source, "multiple", [I32(-1)]),
    content="matched",
  )
}

///|
test "br_table_nested_br_table_loop_block" {
  let source =
    #|(module
    #|  (func (export "nested-br_table-loop-block") (param i32) (result i32)
    #|    (local.set 0
    #|      (loop (result i32)
    #|        (block
    #|          (br_table 1 0 0 (local.get 0))
    #|        )
    #|        (i32.const 0)
    #|      )
    #|    )
    #|    (loop (result i32)
    #|      (block
    #|        (br_table 0 1 1 (local.get 0))
    #|      )
    #|      (i32.const 3)
    #|    )
    #|  )
    #|)
  // With input 1:
  // First loop: index=1 -> label 0 (block) -> continue to i32.const 0 -> local 0 = 0
  // Second loop: index=0 -> label 0 (block) -> continue to i32.const 3 -> return 3
  inspect(
    @testsuite.compare_jit_interp(source, "nested-br_table-loop-block", [I32(1)]),
    content="matched",
  )
}

///|
test "br_table_as_block_value" {
  let source =
    #|(module
    #|  (func $dummy)
    #|  (func (export "as-block-value") (result i32)
    #|    (block (result i32)
    #|      (nop) (call $dummy) (br_table 0 0 0 (i32.const 2) (i32.const 0))
    #|    )
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp(source, "as-block-value", []),
    content="matched",
  )
}

///|
test "br_table_as_loop_first" {
  let source =
    #|(module
    #|  (func (export "as-loop-first") (result i32)
    #|    (loop (result i32) (br_table 1 1 (i32.const 3) (i32.const 0)) (i32.const 1))
    #|  )
    #|)
  inspect(
    @testsuite.compare_jit_interp(source, "as-loop-first", []),
    content="matched",
  )
}

///|
test "dense switches preserve all case results, high index bits and default edges" {
  let small_source =
    #|(module (func (export "dispatch") (param i64 i32) (result i32)
    #| block $d (result i32) block $a (result i32) block $b (result i32)
    #| block $c (result i32) block $e (result i32) block $f (result i32)
    #| block $g (result i32) block $h (result i32) block $i (result i32)
    #| local.get 1 local.get 0 i32.wrap_i64 br_table $a $b $c $e $f $g $h $i $d
    #| end i32.const 1 i32.add end i32.const 2 i32.add end i32.const 3 i32.add
    #| end i32.const 4 i32.add end i32.const 5 i32.add end i32.const 6 i32.add
    #| end i32.const 7 i32.add end i32.const 8 i32.add end))
  for index in [-1L, 0L, 1L, 2L, 3L, 4L, 5L, 6L, 7L, 8L, 0x100000007L] {
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp_with_opt_level(
          small_source,
          "dispatch",
          [I64(index), I32(123)],
          2,
        ),
      ),
    )
  }
  let dense_source =
    #|(module
    #|  (func (export "dispatch") (param i64 i32) (result i32)
    #|    block $d (result i32)
    #|    block $c0 (result i32) block $c1 (result i32) block $c2 (result i32) block $c3 (result i32)
    #|    block $c4 (result i32) block $c5 (result i32) block $c6 (result i32) block $c7 (result i32)
    #|    block $c8 (result i32) block $c9 (result i32) block $c10 (result i32) block $c11 (result i32)
    #|      local.get 1 local.get 0 i32.wrap_i64
    #|      br_table $c0 $c1 $c2 $c3 $c4 $c5 $c6 $c7 $c8 $c9 $c10 $c11 $d
    #|    end i32.const 1 i32.add end i32.const 2 i32.add end i32.const 3 i32.add end i32.const 4 i32.add
    #|    end i32.const 5 i32.add end i32.const 6 i32.add end i32.const 7 i32.add end i32.const 8 i32.add
    #|    end i32.const 9 i32.add end i32.const 10 i32.add end i32.const 11 i32.add end i32.const 12 i32.add
    #|    end)
    #|  (func (export "dispatch_edits") (param $idx i64) (param $a i32) (param $b i32) (result i32)
    #|    block $join (result i32)
    #|      block $def
    #|        block $k0 block $k1 block $k2 block $k3 block $k4 block $k5
    #|        block $k6 block $k7 block $k8 block $k9 block $k10 block $k11
    #|          local.get $idx i32.wrap_i64
    #|          br_table $k0 $k1 $k2 $k3 $k4 $k5 $k6 $k7 $k8 $k9 $k10 $k11 $def
    #|        end local.get $a br $join
    #|        end local.get $b br $join
    #|        end local.get $a i32.const 10 i32.add br $join
    #|        end local.get $b i32.const 20 i32.add br $join
    #|        end local.get $a br $join
    #|        end local.get $b br $join
    #|        end local.get $a i32.const 30 i32.add br $join
    #|        end local.get $b i32.const 40 i32.add br $join
    #|        end local.get $a br $join
    #|        end local.get $b br $join
    #|        end local.get $a i32.const 50 i32.add br $join
    #|        end local.get $b i32.const 60 i32.add br $join
    #|      end
    #|      local.get $b i32.const 99 i32.xor
    #|    end))
  for
    index in [
      -1L, 0L, 1L, 2L, 3L, 4L, 5L, 6L, 7L, 8L, 9L, 10L, 11L, 12L, 0x10000000BL,
    ] {
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp_with_opt_level(
          dense_source,
          "dispatch",
          [I64(index), I32(123)],
          2,
        ),
      ),
    )
    assert_true(
      @testsuite.compare_result_is_match(
        @testsuite.compare_jit_interp_with_opt_level(
          dense_source,
          "dispatch_edits",
          [I64(index), I32(17), I32(29)],
          2,
        ),
      ),
    )
  }
}
