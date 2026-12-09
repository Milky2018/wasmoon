///|
/// GC JIT Tests - Compare JIT and interpreter execution for GC operations

///|
test "gc jit: i31.new and i31.get_u" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    (i31.get_u
    #|      (ref.i31 (i32.const 123))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: i31.new and i31.get_s" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    (i31.get_s
    #|      (ref.i31 (i32.const 123))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: struct.new and struct.get" {
  let source =
    #|(module
    #|  (type $point (struct (field i32) (field i32)))
    #|  (func (export "test") (result i32)
    #|    (struct.get $point 0
    #|      (struct.new $point (i32.const 10) (i32.const 20))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: struct.new and struct.get second field" {
  let source =
    #|(module
    #|  (type $point (struct (field i32) (field i32)))
    #|  (func (export "test") (result i32)
    #|    (struct.get $point 1
    #|      (struct.new $point (i32.const 10) (i32.const 20))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: struct.new_default" {
  let source =
    #|(module
    #|  (type $point (struct (field i32) (field i64)))
    #|  (func (export "test") (result i32)
    #|    (struct.get $point 0
    #|      (struct.new_default $point)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: struct.set" {
  let source =
    #|(module
    #|  (type $point (struct (field (mut i32)) (field i32)))
    #|  (func (export "test") (result i32)
    #|    (local $p (ref $point))
    #|    (local.set $p (struct.new $point (i32.const 10) (i32.const 20)))
    #|    (struct.set $point 0 (local.get $p) (i32.const 100))
    #|    (struct.get $point 0 (local.get $p))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.new and array.len" {
  let source =
    #|(module
    #|  (type $arr (array i32))
    #|  (func (export "test") (result i32)
    #|    (array.len
    #|      (array.new $arr (i32.const 42) (i32.const 5))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.new and array.get" {
  let source =
    #|(module
    #|  (type $arr (array i32))
    #|  (func (export "test") (result i32)
    #|    (array.get $arr
    #|      (array.new $arr (i32.const 42) (i32.const 5))
    #|      (i32.const 2)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.new_default" {
  let source =
    #|(module
    #|  (type $arr (array i32))
    #|  (func (export "test") (result i32)
    #|    (array.get $arr
    #|      (array.new_default $arr (i32.const 3))
    #|      (i32.const 1)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.new_fixed" {
  let source =
    #|(module
    #|  (type $arr (array i32))
    #|  (func (export "test") (result i32)
    #|    (array.get $arr
    #|      (array.new_fixed $arr 3 (i32.const 10) (i32.const 20) (i32.const 30))
    #|      (i32.const 1)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.set" {
  let source =
    #|(module
    #|  (type $arr (array (mut i32)))
    #|  (func (export "test") (result i32)
    #|    (local $a (ref $arr))
    #|    (local.set $a (array.new $arr (i32.const 0) (i32.const 5)))
    #|    (array.set $arr (local.get $a) (i32.const 2) (i32.const 99))
    #|    (array.get $arr (local.get $a) (i32.const 2))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: array.fill" {
  let source =
    #|(module
    #|  (type $arr (array (mut i32)))
    #|  (func (export "test") (result i32)
    #|    (local $a (ref $arr))
    #|    (local.set $a (array.new $arr (i32.const 0) (i32.const 5)))
    #|    (array.fill $arr (local.get $a) (i32.const 1) (i32.const 42) (i32.const 3))
    #|    (i32.add
    #|      (array.get $arr (local.get $a) (i32.const 0))
    #|      (i32.add
    #|        (array.get $arr (local.get $a) (i32.const 1))
    #|        (i32.add
    #|          (array.get $arr (local.get $a) (i32.const 2))
    #|          (array.get $arr (local.get $a) (i32.const 3))
    #|        )
    #|      )
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: ref.eq same struct" {
  let source =
    #|(module
    #|  (type $point (struct (field i32)))
    #|  (func (export "test") (result i32)
    #|    (local $p (ref $point))
    #|    (local.set $p (struct.new $point (i32.const 10)))
    #|    (ref.eq (local.get $p) (local.get $p))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: ref.eq different structs" {
  let source =
    #|(module
    #|  (type $point (struct (field i32)))
    #|  (func (export "test") (result i32)
    #|    (ref.eq
    #|      (struct.new $point (i32.const 10))
    #|      (struct.new $point (i32.const 10))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: null struct arg is_null" {
  // Test that null GC args are encoded correctly (P1 fix)
  let source =
    #|(module
    #|  (type $point (struct (field i32)))
    #|  (func (export "test") (param (ref null $point)) (result i32)
    #|    (ref.is_null (local.get 0))
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [Null])
  inspect(result, content="matched")
}

///|
test "gc jit: ref.eq null refs" {
  let source =
    #|(module
    #|  (func (export "test") (result i32)
    #|    (ref.eq
    #|      (ref.null none)
    #|      (ref.null none)
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: ref.func + struct.new with deep live stack values" {
  let prefix =
    #|(module
    #|  (type $closure (struct (field (ref func))))
    #|  (type $arr (array (ref $closure)))
    #|  (type $out (struct (field (ref $arr)) (field i32)))
  let lines = [prefix]
  for i in 0..<128 {
    lines.push("  (func $f\{i} (result i32) i32.const \{i})")
  }
  lines.push(
    "  (elem declare func $f117 $f118 $f119 $f120 $f121 $f122 $f123 $f124 $f125 $f126 $f127)",
  )
  lines.push("  (func (export \"test\") (result i64)")
  for i in 1..<81 {
    lines.push("    i64.const \{i}")
  }
  for _ in 0..<3 {
    lines.push("    ref.func $f127")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f126")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f125")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f124")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f123")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f122")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f121")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f120")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f119")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f118")
    lines.push("    struct.new $closure")
    lines.push("    ref.func $f117")
    lines.push("    struct.new $closure")
    lines.push("    array.new_fixed $arr 11")
    lines.push("    i32.const 11")
    lines.push("    struct.new $out")
    lines.push("    drop")
  }
  for _ in 0..<79 {
    lines.push("    i64.add")
  }
  lines.push("  )")
  lines.push(")")
  let source = lines.join("\n")
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}

///|
test "gc jit: nested call restores caller safepoint table" {
  let source =
    #|(module
    #|  (type $box (struct (field i32)))
    #|  (type $arr (array (ref $box)))
    #|  (func $callee
    #|    (drop (struct.new_default $box))
    #|  )
    #|  (func (export "test") (result i32)
    #|    (local $x (ref $box))
    #|    (call $callee)
    #|    (local.set $x (struct.new $box (i32.const 42)))
    #|    (array.len
    #|      (array.new $arr (local.get $x) (i32.const 1))
    #|    )
    #|  )
    #|)
  let result = @testsuite.compare_jit_interp(source, "test", [])
  inspect(result, content="matched")
}
