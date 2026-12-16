///|
/// Bulk Memory Operations Tests
/// Tests for memory.init, data.drop, memory.copy, memory.fill
/// These tests run through the interpreter to verify correctness.

///|
test "memory.init: basic copy from data segment" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data "\aa\bb\cc\dd")
    #|
    #|  (func (export "test") (result i32)
    #|    ;; Initialize memory[0..2] from data[1..3] (bytes 0xbb, 0xcc)
    #|    (memory.init 0
    #|      (i32.const 0)   ;; dst in memory
    #|      (i32.const 1)   ;; src in data segment
    #|      (i32.const 2))  ;; size
    #|    ;; Return first byte copied
    #|    (i32.load8_u (i32.const 0))
    #|  )
    #|)
  let result = @testsuite.run_interp_only(source, "test", [])
  debug_inspect(result, content="Ok([I32(187)])") // 0xbb = 187
}

///|
test "memory.init: verify second byte" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data "\aa\bb\cc\dd")
    #|
    #|  (func (export "test") (result i32)
    #|    (memory.init 0
    #|      (i32.const 0)
    #|      (i32.const 1)
    #|      (i32.const 2))
    #|    (i32.load8_u (i32.const 1))
    #|  )
    #|)
  let result = @testsuite.run_interp_only(source, "test", [])
  debug_inspect(result, content="Ok([I32(204)])") // 0xcc = 204
}

///|
test "memory.init: zero length is valid" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data "\aa\bb\cc\dd")
    #|
    #|  (func (export "test") (result i32)
    #|    ;; First, write something to memory[100]
    #|    (i32.store8 (i32.const 100) (i32.const 42))
    #|    ;; Zero-length init should succeed and not change memory
    #|    (memory.init 0
    #|      (i32.const 100)
    #|      (i32.const 0)
    #|      (i32.const 0))
    #|    ;; Memory at 100 should still be 42
    #|    (i32.load8_u (i32.const 100))
    #|  )
    #|)
  let result = @testsuite.run_interp_only(source, "test", [])
  debug_inspect(result, content="Ok([I32(42)])")
}

///|
test "data.drop: dropped segment init with zero length succeeds" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data $d "x")
    #|
    #|  (func (export "test") (result i32)
    #|    ;; Drop the data segment
    #|    (data.drop $d)
    #|    ;; Init with zero length should still succeed
    #|    (memory.init $d
    #|      (i32.const 0)
    #|      (i32.const 0)
    #|      (i32.const 0))
    #|    (i32.const 1)  ;; Return success indicator
    #|  )
    #|)
  let result = @testsuite.run_interp_only(source, "test", [])
  debug_inspect(result, content="Ok([I32(1)])")
}

///|
test "data.drop: can drop multiple times" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data $d "hello")
    #|
    #|  (func (export "test") (result i32)
    #|    (data.drop $d)
    #|    (data.drop $d)
    #|    (data.drop $d)
    #|    (i32.const 42)
    #|  )
    #|)
  let result = @testsuite.run_interp_only(source, "test", [])
  debug_inspect(result, content="Ok([I32(42)])")
}

// ============ JIT Comparison Tests ============

///|
test "JIT: memory.init basic copy" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data "\aa\bb\cc\dd")
    #|
    #|  (func (export "test") (result i32)
    #|    (memory.init 0
    #|      (i32.const 0)
    #|      (i32.const 1)
    #|      (i32.const 2))
    #|    (i32.load8_u (i32.const 0))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(@testsuite.compare_result_is_match(result), content="true")
}

///|
test "JIT: memory.init second byte" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data "\aa\bb\cc\dd")
    #|
    #|  (func (export "test") (result i32)
    #|    (memory.init 0
    #|      (i32.const 0)
    #|      (i32.const 1)
    #|      (i32.const 2))
    #|    (i32.load8_u (i32.const 1))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(@testsuite.compare_result_is_match(result), content="true")
}

///|
test "JIT: data.drop and init with zero length" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data $d "x")
    #|
    #|  (func (export "test") (result i32)
    #|    (data.drop $d)
    #|    (memory.init $d
    #|      (i32.const 0)
    #|      (i32.const 0)
    #|      (i32.const 0))
    #|    (i32.const 1)
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(@testsuite.compare_result_is_match(result), content="true")
}

///|
test "bulk memory: memory64 addresses and lengths are not truncated" {
  for
    operation in [
      "i64.const 4294967296 i32.const 0 i64.const 0 memory.fill", "i64.const 0 i32.const 0 i64.const 4294967296 memory.fill",
      "i64.const 4294967296 i64.const 0 i64.const 0 memory.copy", "i64.const 0 i64.const 4294967296 i64.const 0 memory.copy",
      "i64.const 0 i64.const 0 i64.const 4294967296 memory.copy",
    ] {
    let source =
      #|(module
      #|  (memory i64 1)
      $|  (func (export "test") \{operation})
      #|)
    @validator.validate_module(@wat.parse(source))
    inspect(
      @testsuite.compare_result_errors_contain(
        @testsuite.compare_jit_interp(source, "test", []),
        "out of bounds memory access",
      ),
      content="true",
    )
  }
}

///|
test "bulk memory: dropped data still checks both zero-length offsets" {
  for (dst, src) in [(0, 0), (65536, 0), (65537, 0), (0, 1)] {
    let source =
      #|(module
      #|  (memory 1)
      #|  (data $d "x")
      #|  (func (export "test")
      #|    data.drop $d
      $|    i32.const \{dst}
      $|    i32.const \{src}
      #|    i32.const 0
      #|    memory.init $d)
      #|)
    @validator.validate_module(@wat.parse(source))
    let result = @testsuite.compare_jit_interp(source, "test", [])
    if dst > 65536 || src > 0 {
      inspect(
        @testsuite.compare_result_errors_contain(
          result, "out of bounds memory access",
        ),
        content="true",
      )
    } else {
      inspect(result, content="matched")
    }
  }
}

///|
test "fixed-width memory copy preserves both directions of unaligned overlap" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (data (i32.const 0) "\00\01\02\03\04\05\06\07\08\09\0a\0b\0c\0d\0e\0f\10")
    #|  (func (export "copy") (param $dst i32) (param $src i32) (result i32)
    #|    local.get $dst local.get $src i32.const 9 i32.const 7 i32.add memory.copy
    #|    local.get $dst i32.load8_u
    #|    local.get $dst i32.load8_u offset=15 i32.const 8 i32.shl i32.or))
  inspect(
    @testsuite.compare_jit_interp(source, "copy", [I32(1), I32(0)]).to_string(),
    content=(
      #|JIT: I32(3840)
      #|Interpreter: I32(3840)
      #|Result: MATCH
    ),
  )
  inspect(
    @testsuite.compare_jit_interp(source, "copy", [I32(0), I32(1)]).to_string(),
    content=(
      #|JIT: I32(4097)
      #|Interpreter: I32(4097)
      #|Result: MATCH
    ),
  )
}

///|
test "fixed fill truncates its byte and validates the complete range" {
  for size in [1, 2, 4, 8, 16] {
    let source =
      $|(module (memory 1)
      $| (func (export "test") (param $dst i32) (param $byte i32) (result i32)
      $|   local.get $dst local.get $byte i32.const \{size} memory.fill
      $|   local.get $dst i32.load8_u
      $|   local.get $dst i32.load8_u offset=\{size - 1} i32.add))
    for dst in [3, 65536 - size] {
      let result = @testsuite.compare_jit_interp(source, "test", [
        I32(dst),
        I32(0x1ab),
      ])
      assert_true(@testsuite.compare_result_is_match(result))
    }
    let out = @testsuite.compare_jit_interp(source, "test", [
      I32(65537 - size),
      I32(-1),
    ])
    assert_true(@testsuite.compare_result_errors_contain(out, "bounds"))
  }
}

///|
test "folded lengths split a fill and a copy in the same block" {
  let source =
    #|(module
    #|  (memory 1)
    #|  (func (export "run") (param $base i32) (param $byte i32) (result i32)
    #|    local.get $base local.get $byte i32.const 2 i32.const 2 i32.add memory.fill
    #|    local.get $base i32.const 4 i32.add local.get $base
    #|    i32.const 3 i32.const 1 i32.add memory.copy
    #|    local.get $base i32.load8_u offset=7))
  inspect(
    @testsuite.compare_jit_interp_with_opt_level(
      source,
      "run",
      [I32(11), I32(42)],
      2,
    ).to_string(),
    content=(
      #|JIT: I32(42)
      #|Interpreter: I32(42)
      #|Result: MATCH
    ),
  )
}
