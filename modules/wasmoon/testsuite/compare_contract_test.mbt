///|
test "success parity rejects parse validation and export lookup failures" {
  for
    source in [
      "(module (func (export \"test\") i32.not))", "(module (func (export \"test\") (result i32) f64.const 0))",
      "(module (func (export \"other\")))",
    ] {
    let result = @testsuite.compare_jit_interp(source, "test", [])
    inspect(result.matched(), content="false")
  }
}

///|
test "success parity rejects matching traps and trap checks require expected text" {
  let result = @testsuite.compare_jit_interp(
    "(module (func (export \"test\") unreachable))",
    "test",
    [],
  )
  inspect(result.matched(), content="false")
  inspect(
    @testsuite.compare_result_errors_contain(result, "unreachable"),
    content="true",
  )
  inspect(
    @testsuite.compare_result_errors_contain(result, "out of bounds"),
    content="false",
  )
}

///|
test "success parity accepts successful execution with explicit expected values" {
  let result = @testsuite.compare_jit_interp(
    "(module (func (export \"test\") (result i32) i32.const 42))",
    "test",
    [],
  )
  inspect(result, content="matched")
  inspect(
    result.to_string(),
    content=(
      #|JIT: I32(42)
      #|Interpreter: I32(42)
      #|Result: MATCH
    ),
  )
  inspect(
    @testsuite.compare_result_errors_contain(result, "unreachable"),
    content="false",
  )
}

///|
test "compare_jit_interp compares i31ref, funcrefs, and loops across Eager, Tiered, Nova, and Interp" {
  let source =
    #|(module
    #|  (func $f0)
    #|  (func $f1)
    #|  (elem declare func $f0 $f1)
    #|  (func (export "refs") (param i32) (result (ref i31) funcref)
    #|    (local $acc i32)
    #|    (loop $step
    #|      (if (i32.gt_s (local.get 0) (i32.const 0))
    #|        (then
    #|          (local.set $acc (i32.add (local.get $acc) (local.get 0)))
    #|          (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
    #|          (br $step))))
    #|    (ref.i31 (local.get $acc))
    #|    (ref.func $f1)))
  let result = @testsuite.compare_jit_interp(source, "refs", [I32(10)])
  inspect(result, content="matched")
}
