///|
test "Nova distinguishes arithmetic and logical right shifts" {
  let wat =
    #|(module (func (export "run") (param i64 i64) (result i64 i64 i32 i32)
    #|  local.get 0 local.get 1 i64.shr_s
    #|  local.get 0 local.get 1 i64.shr_u
    #|  local.get 0 i32.wrap_i64 local.get 1 i32.wrap_i64 i32.shr_s
    #|  local.get 0 i32.wrap_i64 local.get 1 i32.wrap_i64 i32.shr_u))
  for
    (value, count) in [
      (-1L, 63L),
      (-2097153L, 21L),
      (-4294967296L, 32L),
      (-3L, 65L),
    ] {
    inspect(
      @testsuite.compare_jit_interp(
        wat,
        "run",
        [I64(value), I64(count)],
        nova=true,
      ),
      content="matched",
    )
  }
}

///|
test "Nova reuses integer operands across spills, shifts and local writes" {
  for ty in ["i32", "i64"] {
    for
      op in [
        "add", "sub", "mul", "and", "or", "xor", "shl", "shr_u", "shr_s", "rotl",
        "rotr",
      ] {
      // The first expression reuses the right register for its result.
      // Keep three results live to force a spill in the last expression.
      let wat =
        $|(module (func (export "run") (result \{ty} \{ty} \{ty} \{ty}) (local \{ty})
        $|  \{ty}.const -71 \{ty}.const 1 \{ty}.const 2 \{ty}.add \{ty}.\{op}
        $|  \{ty}.const 17 \{ty}.const 5 \{ty}.mul \{ty}.const 3 \{ty}.\{op}
        $|  \{ty}.const -9 \{ty}.const 7 \{ty}.sub
        $|  \{ty}.const 65 \{ty}.const 2 \{ty}.add \{ty}.\{op}
        $|  local.get 0 \{ty}.const 9 \{ty}.const 4 \{ty}.mul local.tee 0 \{ty}.sub
        $|  local.get 0 \{ty}.xor))
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [], nova=true),
        content="matched",
      )
    }
  }
}

///|
test "Nova distinguishes signed and unsigned division, remainder and comparisons" {
  for ty in ["i32", "i64"] {
    for op in ["div", "rem", "lt", "le", "gt", "ge"] {
      let result = if op == "div" || op == "rem" { ty } else { "i32" }
      let wat =
        $|(module (func (export "run") (result \{result} \{result})
        $|  \{ty}.const -7 \{ty}.const 3 \{ty}.\{op}_s
        $|  \{ty}.const -7 \{ty}.const 3 \{ty}.\{op}_u))
      let comparison = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
      guard comparison.matched() else { fail("\{ty}.\{op}: \{comparison}") }
    }
  }
}

///|
test "Nova recursive call" {
  let wat =
    #|(module
    #|  (func $fac (export "run") (param i64) (result i64)
    #|    local.get 0 i64.eqz
    #|    if (result i64)
    #|      i64.const 1
    #|    else
    #|      local.get 0 local.get 0 i64.const 1 i64.sub call $fac i64.mul
    #|    end))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I64(12L)], nova=true),
    content="matched",
  )
}

///|
test "Nova preserves aliased locals and branch operands" {
  let wat =
    #|(module (func (export "run") (param i32) (result i32) (local i32)
    #|  local.get 0
    #|  loop
    #|    local.get 0 local.get 1 i32.add local.set 1
    #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|  end
    #|  local.get 1 i32.add))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I32(42)], nova=true),
    content="matched",
  )
}

///|
test "Nova memory32 checks the exclusive end across the immediate limit" {
  for offset in [1, 4093, 4094] {
    let wat =
      #|(module (memory 1)
      #|  (func (export "run") (param i32) (result i64)
      $|    local.get 0 i64.const -12345 i64.store16 offset=\{offset}
      $|    local.get 0 i64.load16_s offset=\{offset}))
    let last = 65536 - offset - 2
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(last)], nova=true),
      content="matched",
    )
    let trap = @testsuite.compare_jit_interp(
      wat,
      "run",
      [I32(last + 1)],
      nova=true,
    )
    assert_true(@testsuite.compare_result_errors_contain(trap, "out of bounds"))
  }
}

///|
test "Nova memory growth, globals, table calls and start use one instance" {
  let wat =
    #|(module (type $t (func (param i32) (result i32)))
    #|  (global $g (mut i32) (i32.const 0))
    #|  (memory 1 2)
    #|  (table 1 funcref) (elem (i32.const 0) $add)
    #|  (func $init i32.const 1 memory.grow drop memory.size global.set $g)
    #|  (start $init)
    #|  (func $add (type $t) local.get 0 global.get $g i32.add)
    #|  (func (export "run") (result i32)
    #|    i32.const 65536 i32.const 40 i32.const 20 memory.fill
    #|    i32.const 65538 i32.load8_u i32.const 0 call_indirect (type $t)))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova lazy bridge preserves scalar arguments, stack arguments and multivalue results" {
  let wat =
    #|(module
    #|  (func $f (param f64 f32 i64 i64 i64 i64 i64 i64 i64 i64 i64) (result f64 f32 i64)
    #|    local.get 0 f64.sqrt f64.const 2 f64.add
    #|    local.get 1 f32.const 2.5 f32.mul
    #|    local.get 2 local.get 9 i64.add local.get 10 i64.add)
    #|  (func (export "run") (result f64 f32 i64 i32 i64)
    #|    f64.const 9 f32.const 2 i64.const 1 i64.const 2 i64.const 3 i64.const 4
    #|    i64.const 5 i64.const 6 i64.const 7 i64.const 8 i64.const 9 call $f
    #|    i32.const -3 i32.popcnt i64.const -2 i64.ctz))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova traps before wrapping a memory32 address" {
  let wat =
    #|(module (memory 1)
    #|  (func (export "run") (result i32) i32.const -1 i32.load offset=1))
  let result = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
  assert_true(@testsuite.compare_result_errors_contain(result, "out of bounds"))
}

///|
test "Nova tail calls cycle through different stack argument areas" {
  let wat =
    #|(module
    #|  (func $small (export "run") (param i32) (result i32)
    #|    local.get 0 i32.eqz if i32.const 42 return end
    #|    i32.const 1 i32.const 2 i32.const 3 i32.const 4
    #|    i32.const 5 i32.const 6 i32.const 7 i32.const 8
    #|    local.get 0 return_call $large)
    #|  (func $large (param i32 i32 i32 i32 i32 i32 i32 i32 i32) (result i32)
    #|    local.get 8 i32.const 1 i32.sub return_call $small))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I32(100000)], nova=true),
    content="matched",
  )
}

///|
test "Nova passes the result area through the lazy resolver" {
  let wat =
    #|(module
    #|  (func $values (result i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
    #|    i32.const 1 i32.const 2 i32.const 3 i32.const 4 i32.const 5
    #|    i32.const 6 i32.const 7 i32.const 8 i32.const 9 i32.const 10)
    #|  (func (export "run") (result i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
    #|    call $values))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova floating min and max preserve signed zero and propagate NaN" {
  for (ty, bits) in [("f32", "i32"), ("f64", "i64")] {
    for op in ["min", "max"] {
      let wat =
        $|(module (func (export "run") (result \{bits} \{bits} \{ty} \{ty} i32 i32)
        $|  \{ty}.const 0 \{ty}.const -0 \{ty}.\{op} \{bits}.reinterpret_\{ty}
        $|  \{ty}.const -0 \{ty}.const 0 \{ty}.\{op} \{bits}.reinterpret_\{ty}
        $|  \{ty}.const -4 \{ty}.const 3 \{ty}.\{op}
        $|  \{ty}.const inf \{ty}.const -inf \{ty}.\{op}
        $|  \{ty}.const nan \{ty}.const 1 \{ty}.\{op} \{ty}.const 1 \{ty}.ne
        $|  \{ty}.const 1 \{ty}.const nan \{ty}.\{op} \{ty}.const 1 \{ty}.ne))
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [], nova=true),
        content="matched",
      )
    }
  }
}
