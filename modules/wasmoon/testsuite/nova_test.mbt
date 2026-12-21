///|
test "Nova clears the last local when reusing a large frame" {
  let wat =
    #|(module
    $|  (func $swap (param i32) (result i32) (local \{"i32 ".repeat(4096)})
    #|    local.get 4096 local.get 0 local.set 4096)
    #|  (func (export "run") (result i32)
    #|    i32.const 37 call $swap drop
    #|    i32.const 42 call $swap))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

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
test "Nova keeps cached inputs live across destructive and three-register operations" {
  let wat =
    #|(module (func (export "run") (param i64 i64) (result i64 i64 i64 i64 i64 i64)
    #|  local.get 0 i64.const 7 i64.add local.set 0
    #|  local.get 1 i64.const 3 i64.sub local.set 1
    #|  local.get 0 local.get 1 i64.rotl
    #|  local.get 1 local.get 1 i64.rotl
    #|  local.get 0 i64.const 63 i64.and
    #|  local.get 0 local.get 1 i64.const 5 i64.shr_u i64.sub
    #|  local.get 0 local.get 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I64(-44L), I64(70L)], nova=true),
    content="matched",
  )
}

///|
test "Nova preserves old local aliases and a live tee result across another write" {
  let wat =
    #|(module (func (export "run") (result i32 i32 i32) (local i32 i32 i32 i32 i32 i32)
    #|  i32.const 9 local.set 5
    #|  local.get 5
    #|  i32.const 40 i32.const 2 i32.add local.tee 5
    #|  local.get 5 i32.const 1 i32.add local.set 5
    #|  local.get 5))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova masks constant shift counts and preserves logical immediate widths" {
  for ty in ["i32", "i64"] {
    for op in ["shl", "shr_s", "shr_u", "rotl", "rotr", "and", "or", "xor"] {
      let large = if ty == "i32" { "0x81234567" } else { "0x12345678ffffffff" }
      let wat =
        $|(module (func (export "run") (result \{ty} \{ty} \{ty} \{ty} \{ty} \{ty} \{ty})
        $|  (local \{ty}) \{ty}.const -1234567 local.set 0
        $|  local.get 0 \{ty}.const 0 \{ty}.\{op}
        $|  local.get 0 \{ty}.const -1 \{ty}.\{op}
        $|  local.get 0 \{ty}.const 32 \{ty}.\{op}
        $|  local.get 0 \{ty}.const 65 \{ty}.\{op}
        $|  local.get 0 \{ty}.const 0xff00ff00 \{ty}.\{op}
        $|  local.get 0 \{ty}.const 0xffffffff \{ty}.\{op}
        $|  local.get 0 \{ty}.const \{large} \{ty}.\{op}))
      let result = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
      guard result.matched() else { fail("\{ty}.\{op}: \{result}") }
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
test "Nova forwards call operands across overlapping ABI registers and stack arguments" {
  // The fifth argument starts in R8 on x64, the fourth argument's destination.
  let wat =
    #|(module
    #|  (func $mix (param i64 i64 i64 i64 i64 i64 i64 i64) (result i64)
    #|    local.get 0 local.get 1 i64.sub local.get 2 i64.add
    #|    local.get 3 i64.sub local.get 4 i64.add local.get 7 i64.sub)
    #|  (func (export "run") (param i64) (result i64 i64)
    #|    local.get 0
    #|    local.get 0 i64.const 11 i64.add local.tee 0
    #|    i64.const 2 local.get 0 i64.const 4
    #|    local.get 0 i64.const 5 i64.mul
    #|    i64.const 6 i64.const 7 local.get 0 call $mix
    #|    i64.const 3 i64.rotl local.get 0 i64.add))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I64(47L)], nova=true),
    content="matched",
  )
}

///|
test "Nova publishes live roots while passing computed integers across a call" {
  let wat =
    #|(module
    #|  (type $s (struct (field i32)))
    #|  (func $make (param i32) (result i32)
    #|    local.get 0 struct.new $s struct.get $s 0)
    #|  (func (export "run") (result i32) (local i32)
    #|    i32.const 17 struct.new $s
    #|    i32.const 23 i32.const 4 i32.shl call $make
    #|    local.set 0 struct.get $s 0 local.get 0 i32.add))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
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
test "Nova checks uncovered memory32 ranges after changes to address or control flow" {
  for
    body in [
      "local.get 0 i32.load8_u drop local.get 0 i32.load16_u", "local.get 0 i32.load8_u drop local.get 0 i32.load8_u offset=1",
      "local.get 0 i32.load8_u drop i32.const 65536 local.tee 0 i32.load8_u", "local.get 0 i32.load8_u drop local.get 0 i32.load8_u 1",
      "i32.const 65536 local.set 0 i32.const 0 if local.get 0 i32.load8_u drop end local.get 0 i32.load8_u",
      "local.get 0 i32.load8_u drop block local.get 0 i32.const 1 i32.add local.tee 0 br_if 0 end local.get 0 i32.load8_u",
    ] {
    let wat =
      $|(module (memory 1) (memory 0)
      $|  (func (export "run") (param i32) (result i32) \{body}))
    let result = @testsuite.compare_jit_interp(
      wat,
      "run",
      [I32(65535)],
      nova=true,
    )
    assert_true(
      @testsuite.compare_result_errors_contain(result, "out of bounds"),
    )
  }
}

///|
test "Nova keeps indexed memory32 loads and stores correct across growth and calls" {
  let wat =
    #|(module (memory 1 2) (memory 1)
    #|  (func $grow i32.const 1 memory.grow drop)
    #|  (func (export "run") (param i64) (result i64 i64 i32 i32) (local i32)
    #|    local.get 0 i32.wrap_i64 local.tee 1
    #|    local.get 1 i64.load i64.const -128 i64.add i64.store
    #|    local.get 1 i64.load8_s
    #|    local.get 1 i64.load16_s
    #|    local.get 1 local.get 1 i32.store8 1
    #|    local.get 1 i32.load8_u 1
    #|    local.get 1 i32.load drop
    #|    call $grow
    #|    local.get 1 i32.const 8 i32.add local.tee 1
    #|    i32.const 42 i32.store
    #|    local.get 1 i32.load))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I64(4295032824L)], nova=true),
    content="matched",
  )
}

///|
test "Nova reloads memory bounds at control joins and after vector spills" {
  for
    setup in [
      // Only the skipped path loads the descriptor of memory 0.
      "local.get 0 i32.load 1 drop i32.const 0 if local.get 0 i32.load drop end",
      // The vector local in slot 3 needs X17 for its unaligned frame address.
       "local.get 0 i32.load drop v128.const i32x4 1 2 3 4 local.set 2",
    ] {
    let wat =
      $|(module (memory 1) (memory 2)
      $|  (func (export "run") (param i32) (result i32) (local i32 v128)
      $|    \{setup}
      $|    local.get 0 i32.const 65536 i32.add i32.load))
    let trap = @testsuite.compare_jit_interp(wat, "run", [I32(0)], nova=true)
    assert_true(@testsuite.compare_result_errors_contain(trap, "out of bounds"))
  }
}

///|
test "Nova folds scalar displacements and signed loads at the memory boundary" {
  let wat =
    #|(module (memory 1)
    #|  (func (export "run") (param i32) (result i64 i64 i64 i64 i64 i64 i64)
    #|    local.get 0 i64.const -128 i64.store offset=1
    #|    local.get 0 i64.load8_s offset=1
    #|    local.get 0 i64.load8_u offset=1
    #|    local.get 0 i64.load16_s offset=1
    #|    local.get 0 i64.load16_u offset=1
    #|    local.get 0 i64.load32_s offset=1
    #|    local.get 0 i64.load32_u offset=1
    #|    i32.const 65528 i64.load))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I32(65527)], nova=true),
    content="matched",
  )
}

///|
test "Nova uses byte-sized pages for constant bounds proofs and reloads after growth" {
  let wat =
    #|(module (memory 4 8 (pagesize 1))
    #|  (func (export "run") (result i32 i32)
    #|    i32.const 0 i32.const 123 i32.store
    #|    i32.const 4 memory.grow drop
    #|    i32.const 4 i32.const 456 i32.store
    #|    i32.const 0 i32.load i32.const 4 i32.load)
    #|  (func (export "trap") (result i32) i32.const 1 i32.load))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
  let result = @testsuite.compare_jit_interp(wat, "trap", [], nova=true)
  assert_true(@testsuite.compare_result_errors_contain(result, "out of bounds"))
}

///|
test "Nova traps when a memory64 offset plus the access width wraps to a positive end" {
  let wat =
    #|(module (memory i64 1)
    #|  (func (export "run") (result i32)
    #|    i64.const 1 i32.load offset=18446744073709551615))
  let result = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
  assert_true(@testsuite.compare_result_errors_contain(result, "out of bounds"))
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

///|
test "Nova rounds and converts across scalar widths" {
  for fp in ["f32", "f64"] {
    for op in ["ceil", "floor", "nearest", "trunc"] {
      let wat =
        $|(module (func (export "run") (result \{fp} \{fp})
        $| \{fp}.const -2.5 \{fp}.\{op} \{fp}.const 3.5 \{fp}.\{op}))
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [], nova=true),
        content="matched",
      )
    }
    for int in ["i32", "i64"] {
      for sign in ["s", "u"] {
        let wat =
          $|(module (func (export "run") (result \{fp} \{int} \{int} \{int} \{int})
          $| \{int}.const -1 \{fp}.convert_\{int}_\{sign}
          $| \{fp}.const 41.9 \{int}.trunc_\{fp}_\{sign}
          $| \{fp}.const nan \{int}.trunc_sat_\{fp}_\{sign}
          $| \{fp}.const inf \{int}.trunc_sat_\{fp}_\{sign}
          $| \{fp}.const -inf \{int}.trunc_sat_\{fp}_\{sign}))
        inspect(
          @testsuite.compare_jit_interp(wat, "run", [], nova=true),
          content="matched",
        )
      }
    }
  }
  let wat =
    #|(module (func (export "run") (result f64 i32 i32 i64)
    #| f64.const 1.3 f32.demote_f64 f64.promote_f32
    #| f64.const -2147483648.9 i32.trunc_f64_s
    #| f64.const -0.9 i32.trunc_f64_u
    #| f64.const 0x1.8p63 i64.trunc_f64_u))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova handles multiple memories and mixed address widths" {
  let wat =
    #|(module (memory 1) (memory i64 1 3)
    #| (func (export "run") (result i32 i64 i64)
    #|   i64.const 4 i32.const 42 i32.store 1 offset=12
    #|   i32.const 0 i64.const 16 i32.const 4 memory.copy 0 1
    #|   i32.const 0 i32.load
    #|   i64.const 1 memory.grow 1 memory.size 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova tables and callable references" {
  let wat =
    #|(module (type $t (func (result i32))) (table 1 4 funcref)
    #| (func $answer (type $t) i32.const 42) (elem declare func $answer)
    #| (func (export "run") (result i32 i32 i32 i32 i32)
    #|   ref.null func i32.const 1 table.grow table.size
    #|   i32.const 1 ref.func $answer table.set
    #|   i32.const 1 table.get ref.is_null
    #|   i32.const 1 call_indirect (type $t)
    #|   ref.func $answer call_ref $t))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova keeps i31 signs and nullable branch arguments" {
  let wat =
    #|(module (func (export "run") (result i32 i32)
    #|   (block (result (ref i31))
    #|     i32.const -7 ref.i31 br_on_non_null 0 unreachable)
    #|   i31.get_s
    #|   i32.const -1 ref.i31 i31.get_u))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova vector parameters survive lazy calls and branch merges" {
  let wat =
    #|(module (memory 1)
    #| (func $shuffle (param v128 v128) (result v128)
    #|   local.get 0 local.get 1
    #|   i8x16.shuffle 16 17 18 19 4 5 6 7 8 9 10 11 28 29 30 31)
    #| (func (export "run") (result i32 i32 i32 i64) (local v128)
    #|   block (result v128)
    #|     v128.const i32x4 1 2 3 4 i32.const 42 i32x4.splat
    #|     call $shuffle br 0
    #|   end local.tee 0 i32x4.extract_lane 3
    #|   i32.const 3 local.get 0 v128.store
    #|   i32.const 3 v128.load i32x4.extract_lane 1
    #|   local.get 0 i32.const 3 i32x4.shl i32x4.extract_lane 0
    #|   local.get 0 local.get 0 i32x4.add i64x2.extract_lane 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova atomic subword operations zero extend and compare truncated values" {
  let wat =
    #|(module (memory 1 1 shared)
    #| (func (export "run") (result i32 i64 i32 i64)
    #|   i32.const 8 i32.const -1 i32.atomic.store16
    #|   i32.const 8 i32.const 2 i32.atomic.rmw8.add_u
    #|   i32.const 8 i64.const -255 i64.const 5 i64.atomic.rmw8.cmpxchg_u
    #|   atomic.fence
    #|   i32.const 8 i32.atomic.load16_u
    #|   i32.const 8 i64.const 42 i64.atomic.rmw.xchg))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova preserves GC locals across nested allocations and casts" {
  let wat =
    #|(module (type $s (struct (field (mut i8)) (field i64)))
    #| (type $a (array (mut (ref null $s))))
    #| (func $make (result (ref $s)) i32.const 255 i64.const 42 struct.new $s)
    #| (func (export "run") (result i32 i64 i32 i32)
    #|  (local $arr (ref $a)) (local $s1 (ref $s))
    #|  call $make local.set $s1
    #|  local.get $s1 call $make array.new_fixed $a 2 local.set $arr
    #|  local.get $arr i32.const 0 array.get $a struct.get_s $s 0
    #|  local.get $arr i32.const 1 array.get $a ref.cast (ref $s) struct.get $s 1
    #|  local.get $arr array.len local.get $s1 ref.test (ref $s)))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova handles wide aggregate fields and array elements" {
  let wat =
    #|(module (type $s (struct (field i32) (field v128)))
    #| (type $a (array (mut v128)))
    #| (func (export "run") (result i32 i32)
    #|  (local $arr (ref $a))
    #|  i32.const 7 v128.const i32x4 1 2 3 4 struct.new $s struct.get $s 1
    #|  i32.const 3 array.new $a local.tee $arr
    #|  i32.const 2 array.get $a i32x4.extract_lane 3
    #|  local.get $arr i32.const 1 i32.const 42 i32x4.splat array.set $a
    #|  local.get $arr i32.const 1 array.get $a i32x4.extract_lane 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova catches and rethrows typed payloads across lazy calls" {
  let wat =
    #|(module (tag $e (param i32))
    #| (func $raise i32.const 37 throw $e)
    #| (func (export "run") (result i32) (local $x i32)
    #|   (block $caught (result i32)
    #|     (try_table (catch $e $caught)
    #|       (block $inner (result exnref)
    #|         (try_table (catch_all_ref $inner)
    #|           i32.const 5 local.set $x call $raise)
    #|         unreachable)
    #|       throw_ref)
    #|     unreachable)
    #|   local.get $x i32.add))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova checks wait sharing and effective address alignment" {
  for (addr, expected) in [("0", "non-shared"), ("65535", "unaligned")] {
    let wat =
      $|(module (memory 1) (func (export "run") (result i32)
      $| i32.const \{addr} i32.const 0 i64.const 0 memory.atomic.wait32))
    let result = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
    assert_true(@testsuite.compare_result_errors_contain(result, expected))
  }
}

///|
test "Nova distinguishes invalid conversions and truncation overflow" {
  for
    (value, message) in [("nan", "invalid conversion"), ("0x1p63", "overflow")] {
    let wat =
      $|(module (func (export "run") (result i64)
      $| f64.const \{value} i64.trunc_f64_s))
    let result = @testsuite.compare_jit_interp(wat, "run", [], nova=true)
    assert_true(@testsuite.compare_result_errors_contain(result, message))
  }
}

///|
test "Nova wide arithmetic preserves low and high words" {
  let wat =
    #|(module (func (export "run") (result i64 i64 i64 i64)
    #| i64.const -1 i64.const 4 i64.const 1 i64.const 6 i64.add128
    #| i64.const -2 i64.const 3 i64.mul_wide_s
    #| i64.const -2 i64.const 3 i64.mul_wide_u i64.sub128))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova restores loop locals after calls and preserves the untaken branch" {
  let wat =
    #|(module
    #| (func $step (param i32) (result i32) local.get 0 i32.const 1 i32.add)
    #| (func (export "run") (param i32) (result i32 i32 i32) (local i32 i32)
    #|  i32.const 7 local.set 1
    #|  local.get 1
    #|  loop
    #|    local.get 0 local.get 1 i32.add local.set 1
    #|    local.get 2 call $step local.set 2
    #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|  end
    #|  local.get 1 local.get 2))
  for n in [1, 7] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(n)], nova=true),
      content="matched",
    )
  }
}

///|
test "Nova transfers loop arguments across nested and multi-target backedges" {
  let wat =
    #|(module (func (export "run") (result i32 i32) (local i32 i32)
    #|  i32.const 5 local.set 0
    #|  i32.const 10
    #|  loop $again (param i32) (result i32)
    #|    local.get 0 i32.add
    #|    local.get 0 i32.const 1 i32.sub local.tee 0
    #|    i32.const 2 i32.gt_u br_if $again
    #|    local.get 1 i32.const 1 i32.add local.set 1
    #|    block $exit (param i32) (result i32)
    #|      local.get 0 br_table $exit $again
    #|    end
    #|  end local.get 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova spills older counter aliases and branches on wrapping i32 arithmetic" {
  let wat =
    #|(module (func (export "run") (result i32 i32) (local i32 i32)
    #|  i32.const -3 local.set 0
    #|  loop (result i32)
    #|    local.get 0
    #|    local.get 1 i32.const 1 i32.add local.set 1
    #|    local.get 0 i32.const 1 i32.add local.tee 0 br_if 0
    #|  end local.get 1))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Nova reloads the outer loop register after leaving a try" {
  let wat =
    #|(module (func (export "run") (result i32) (local i32)
    #|  i32.const 3 local.set 0
    #|  loop $again
    #|    try_table
    #|      local.get 0 i32.const 1 i32.sub local.tee 0 br_if $again
    #|    end
    #|  end local.get 0))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], nova=true),
    content="matched",
  )
}

///|
test "Tiered shuffles mixed register and stack values across loop calls" {
  for seed in 1..<25 {
    let mut state = seed
    let types = []
    let values = []
    let order = []
    // Keep enough live values to overflow both ABI register banks. Only
    // swap like-typed parameters so the result can feed the next iteration.
    for i in 0..<(16 + seed) {
      state = fuzz_next_state(state)
      let x = state % 10000
      let (ty, value) = match state / 10000 % 4 {
        0 => ("i32", "local.get 0 i32.const \{x} i32.add")
        1 => ("i64", "i64.const \{state} i64.const 33 i64.shl")
        2 => ("f64", "f64.const \{x} f64.const 0.5 f64.add")
        _ => ("v128", "v128.const i64x2 \{x} \{state}")
      }
      types.push(ty)
      values.push(value)
      order.push(i)
      let j = state % (i + 1)
      if types[j] == ty {
        order.swap(i, j)
      }
    }
    let signature = types.join(" ")
    let wat =
      $|(module (type $t (func (param \{signature}) (result \{signature})))
      $| (func $mix (type $t) \{order.map(i => "local.get \{i}").join(" ")})
      $| (func (export "run") (param i32) (result \{signature})
      $|   \{values.join(" ")}
      #|   loop (type $t)
      #|     call $mix
      #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|   end))
    for (nova, osr) in [(true, false), (false, false), (false, true)] {
      let result = @testsuite.compare_jit_interp_with_opt_level(
        wat,
        "run",
        [I32(5)],
        2,
        nova~,
        osr~,
      )
      if !result.matched() {
        fail("seed=\{seed} nova=\{nova} osr=\{osr}: \{result}")
      }
    }
  }
}

///|
test "OSR comparison excludes continuations installed by the start function" {
  let wat =
    #|(module
    #|  (func $start (local i32)
    #|    i32.const 10 local.set 0
    #|    loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end)
    #|  (start $start)
    #|  (func (export "run") (result i32) i32.const 42))
  let result = @testsuite.compare_jit_interp(wat, "run", [], osr=true)
  inspect(
    result,
    content=(
      #|JIT: Error: expected an OSR continuation
      #|Interpreter: I32(42)
      #|Result: MISMATCH
    ),
  )
}

///|
test "OSR discards temporaries from an unreachable else arm before a loop" {
  let wat =
    #|(module (func (export "run") (result i32) (local i32)
    #|  i32.const 1
    #|  if
    #|  else
    #|    i32.const 4 i32.const 5 unreachable
    #|  end
    #|  loop
    #|    local.get 0 i32.const 1 i32.add local.tee 0
    #|    i32.const 2 i32.lt_u br_if 0
    #|  end
    #|  local.get 0))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], osr=true),
    content="matched",
  )
}

///|
test "OSR keeps the stack prefix and if result after an else branch to end" {
  let wat =
    #|(module (func (export "run") (param i32) (result i32)
    #|  i32.const 37
    #|  local.get 0
    #|  if (result i32)
    #|    i32.const 3
    #|  else
    #|    i32.const 98 i32.const 99 i32.const 5 br 0
    #|  end
    #|  i32.const 2 local.set 0
    #|  loop
    #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|  end
    #|  i32.add))
  for cond in [0, 1] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(cond)], osr=true),
      content="matched",
    )
  }
}

///|
test "OSR preserves memory on a taken br_table" {
  let wat =
    #|(module (memory 1)
    #| (func (export "run") (param i32) (result i32)
    #|   i32.const 0 i32.const 7 i32.store
    #|   block $done
    #|     loop $again
    #|       i32.const 0 i32.const 0 i32.load local.get 0 i32.add i32.store
    #|       local.get 0 i32.const 1 i32.sub local.tee 0
    #|       br_table $done $again
    #|     end
    #|   end
    #|   i32.const 0 i32.load))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I32(100)], osr=true),
    content="matched",
  )
}

///|
test "OSR enters a deeply nested loop and exits to an enclosing block" {
  let wat = "(module (func (export \"run\") (param i32) (result i32) " +
    "i32.const 37 block $exit " +
    "loop ".repeat(32) +
    "local.get 0 i32.const 1 i32.sub local.tee 0 br_table $exit 0 " +
    "end ".repeat(32) +
    "end i32.const 5 i32.add))"
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [I32(20)], osr=true),
    content="matched",
  )
}
