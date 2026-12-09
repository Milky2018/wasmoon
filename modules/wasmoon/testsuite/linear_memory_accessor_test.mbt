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
