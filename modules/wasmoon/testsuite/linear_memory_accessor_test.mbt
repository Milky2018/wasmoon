///|
test "repeated direct accessor calls observe intervening aliasing stores" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func $field (param i32) (result i32)
    #|    local.get 0 i32.load offset=12)
    #|  (func (export "sum") (param $count i32) (result i32)
    #|    (local $sum i32)
    #|    (block $done (loop $next
    #|      local.get $count i32.eqz br_if $done
    #|      local.get $sum
    #|      i32.const 0 call $field i32.add
    #|      i32.const 12 local.get $count i32.store
    #|      i32.const 0 call $field i32.add local.set $sum
    #|      local.get $count i32.const 1 i32.sub local.set $count
    #|      br $next))
    #|    local.get $sum))
  let result = @testsuite.compare_jit_interp(source, "sum", [I32(3)])
  inspect(
    result.to_string(),
    content=(
      #|JIT: I32(11)
      #|Interpreter: I32(11)
      #|Result: MATCH
    ),
  )
}

///|
test "overlapping scalar displacements use the same dynamic address" {
  let source =
    #|(module (memory 1)
    #|  (func (export "read") (param $p i32) (result i32 i32 i32 i32)
    #|    (i32.store offset=4 (local.get $p) (i32.const 0))
    #|    (i32.store offset=8 (local.get $p) (i32.const 42))
    #|    (i32.store8 offset=5 (local.get $p) (i32.const 255))
    #|    (i32.load offset=4 (local.get $p))
    #|    (i32.load8_s offset=5 (local.get $p))
    #|    (i32.load8_u offset=5 (local.get $p))
    #|    (i32.load offset=8 (local.get $p))))
  let result = @testsuite.compare_jit_interp(source, "read", [I32(1)])
  inspect(
    result.to_string(),
    content=(
      #|JIT: I32(65280), I32(-1), I32(255), I32(42)
      #|Interpreter: I32(65280), I32(-1), I32(255), I32(42)
      #|Result: MATCH
    ),
  )
}

///|
test "bounds-covered dual-pointer word pairs and wrapping i32 addresses match interpreter" {
  let source =
    #|(module (memory 1)
    #|  (data (i32.const 0) "\11\00\00\00\22\00\00\00\33\00\00\00\44\00\00\00")
    #|  (func (export "transform") (param $src i32) (param $dst i32) (result i32 i32)
    #|    (local $w0 i32) (local $w1 i32) (local $w2 i32) (local $w3 i32)
    #|    (local.set $w3 (i32.load offset=12 (local.get $src)))
    #|    (i64.store offset=8 (local.get $dst) (i64.const 0))
    #|    (local.set $w0 (i32.load (local.get $src)))
    #|    (local.set $w1 (i32.load offset=4 (local.get $src)))
    #|    (local.set $w2 (i32.load offset=8 (local.get $src)))
    #|    (i32.store offset=4 (local.get $dst) (i32.rotl (local.get $w1) (i32.const 4)))
    #|    (i32.store (local.get $dst) (i32.shr_u (local.get $w0) (i32.const 1)))
    #|    (i32.store offset=12 (local.get $dst) (local.get $w3))
    #|    (i32.store offset=8 (local.get $dst) (local.get $w2))
    #|    (i32.sub (i32.load offset=4 (local.get $dst)) (i32.load (local.get $dst)))
    #|    (i32.sub (i32.load offset=12 (local.get $dst)) (i32.load offset=8 (local.get $dst))))
    #|  (func (export "wrap_addr") (param $p i32) (result i32)
    #|    (i32.add
    #|      (i32.load (i32.add (local.get $p) (i32.const 60)))
    #|      (i32.load (i32.add (local.get $p) (i32.const 56))))))
  inspect(
    @testsuite.compare_jit_interp(source, "transform", [I32(0), I32(64)]),
    content="matched",
  )
  assert_true(
    @testsuite.compare_result_errors_contain(
      @testsuite.compare_jit_interp(source, "transform", [I32(65524), I32(64)]),
      "out of bounds memory access",
    ),
  )
  assert_true(
    @testsuite.compare_result_errors_contain(
      @testsuite.compare_jit_interp(source, "transform", [I32(0), I32(65524)]),
      "out of bounds memory access",
    ),
  )
  // 0xffffffc8 + 60 wraps to 4 (0x22) and + 56 wraps to 0 (0x11) in Wasm i32.
  inspect(
    @testsuite.compare_jit_interp(source, "wrap_addr", [I32(-56)]),
    content="matched",
  )
  // 0xffffffc6 + 60 wraps to 2 (in bounds), while + 56 is 0xfffffffe (traps).
  assert_true(
    @testsuite.compare_result_errors_contain(
      @testsuite.compare_jit_interp(source, "wrap_addr", [I32(-58)]),
      "out of bounds memory access",
    ),
  )
}

///|
test "memory64 and custom 1-byte page memories preserve exact adjacent word bounds" {
  let mem64_source =
    #|(module (memory i64 1)
    #|  (func (export "pair64") (param $p i64) (result i32)
    #|    (i32.store (local.get $p) (i32.const 19))
    #|    (i32.store offset=4 (local.get $p) (i32.const 23))
    #|    (i32.add (i32.load (local.get $p)) (i32.load offset=4 (local.get $p)))))
  inspect(
    @testsuite.compare_jit_interp(mem64_source, "pair64", [I64(16L)]),
    content="matched",
  )
  assert_true(
    @testsuite.compare_result_errors_contain(
      @testsuite.compare_jit_interp(mem64_source, "pair64", [I64(65532L)]),
      "out of bounds memory access",
    ),
  )

  let custom_page_source =
    #|(module (memory 8 16 (pagesize 1))
    #|  (func (export "in_min") (result i32)
    #|    (i32.store (i32.const 0) (i32.const 13))
    #|    (i32.store (i32.const 4) (i32.const 29))
    #|    (i32.add (i32.load (i32.const 0)) (i32.load (i32.const 4))))
    #|  (func (export "past_min") (result i32)
    #|    (i32.store (i32.const 4) (i32.const 13))
    #|    (i32.store (i32.const 8) (i32.const 29))
    #|    (i32.add (i32.load (i32.const 4)) (i32.load (i32.const 8)))))
  inspect(
    @testsuite.compare_jit_interp(custom_page_source, "in_min", []),
    content="matched",
  )
  assert_true(
    @testsuite.compare_result_errors_contain(
      @testsuite.compare_jit_interp(custom_page_source, "past_min", []),
      "out of bounds memory access",
    ),
  )
}
