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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
        mode=Nova,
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
        @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [I64(-44L), I64(70L)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
      let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
      let comparison = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
    @testsuite.compare_jit_interp(wat, "run", [I64(12L)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [I64(47L)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [I32(42)], mode=Nova),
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
      @testsuite.compare_jit_interp(wat, "run", [I32(last)], mode=Nova),
      content="matched",
    )
    let trap = @testsuite.compare_jit_interp(
      wat,
      "run",
      [I32(last + 1)],
      mode=Nova,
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
      mode=Nova,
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
    @testsuite.compare_jit_interp(wat, "run", [I64(4295032824L)], mode=Nova),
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
    let trap = @testsuite.compare_jit_interp(wat, "run", [I32(0)], mode=Nova)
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
    @testsuite.compare_jit_interp(wat, "run", [I32(65527)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
  let result = @testsuite.compare_jit_interp(wat, "trap", [], mode=Nova)
  assert_true(@testsuite.compare_result_errors_contain(result, "out of bounds"))
}

///|
test "Nova traps when a memory64 offset plus the access width wraps to a positive end" {
  let wat =
    #|(module (memory i64 1)
    #|  (func (export "run") (result i32)
    #|    i64.const 1 i32.load offset=18446744073709551615))
  let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova traps before wrapping a memory32 address" {
  let wat =
    #|(module (memory 1)
    #|  (func (export "run") (result i32) i32.const -1 i32.load offset=1))
  let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
    @testsuite.compare_jit_interp(wat, "run", [I32(100000)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
        @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
        @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
          @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova checks wait sharing and effective address alignment" {
  for (addr, expected) in [("0", "non-shared"), ("65535", "unaligned")] {
    let wat =
      $|(module (memory 1) (func (export "run") (result i32)
      $| i32.const \{addr} i32.const 0 i64.const 0 memory.atomic.wait32))
    let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
    let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Nova)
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
      @testsuite.compare_jit_interp(wat, "run", [I32(n)], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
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
    for mode in [@testsuite.Nova, Jit, Osr] {
      let result = @testsuite.compare_jit_interp(wat, "run", [I32(5)], mode~)
      if !result.matched() {
        fail("seed=\{seed} mode=\{@debug.to_string(mode)}: \{result}")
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
  let result = @testsuite.compare_jit_interp(wat, "run", [], mode=Osr)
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
    @testsuite.compare_jit_interp(wat, "run", [], mode=Osr),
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
      @testsuite.compare_jit_interp(wat, "run", [I32(cond)], mode=Osr),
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
    @testsuite.compare_jit_interp(wat, "run", [I32(100)], mode=Osr),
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
    @testsuite.compare_jit_interp(wat, "run", [I32(20)], mode=Osr),
    content="matched",
  )
}

///|
test "Nova and OSR preserve high-slot integer and float cached locals across post-increment aliases and nested branches" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (func (export "run") (param $n i32) (result i64 f64 f32)
    #|    (local $pad0 i64) (local $pad1 i64) (local $pad2 i64) (local $pad3 i64)
    #|    (local $pad4 i64) (local $pad5 i64) (local $p i32) (local $acc i64)
    #|    (local $dacc f64) (local $facc f32)
    #|    i32.const 0 local.set $p
    #|    i64.const 11 local.set $acc
    #|    f64.const 1.25 local.set $dacc
    #|    f32.const 0.5 local.set $facc
    #|    (loop $init
    #|      ;; Post-increment store: old `$p` remains live on the stack across `local.set $p`!
    #|      local.get $p
    #|      local.get $p i32.const 8 i32.add local.set $p
    #|      local.get $p i64.extend_i32_u i64.store
    #|      local.get $p i32.const 512 i32.lt_u br_if $init)
    #|    i32.const 0 local.set $p
    #|    (loop $outer
    #|      (block $step
    #|        local.get $p
    #|        local.get $p i32.const 8 i32.add i32.const 504 i32.and local.set $p
    #|        i64.load
    #|        local.get $acc i64.add local.set $acc
    #|        local.get $n i32.const 1 i32.and
    #|        (if (result f64)
    #|          (then
    #|            local.get $dacc
    #|            local.get $dacc f64.const 1.5 f64.add local.set $dacc)
    #|          (else
    #|            local.get $dacc f64.const 0.25 f64.sub local.tee $dacc))
    #|        f32.demote_f64
    #|        local.get $facc f32.add local.set $facc
    #|        local.get $n i32.const 1 i32.sub local.tee $n
    #|        i32.eqz br_if $step
    #|        br $outer))
    #|    local.get $acc local.get $dacc local.get $facc))
  for mode in [@testsuite.Nova, Jit, Osr] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(120)], mode~),
      content="matched",
    )
  }
}

///|
test "Nova guarded memory 0 prevents 32-bit address+offset wraparound and traps at exact boundary" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (data (i32.const 16) "\2a\00\00\00")
    #|  (func (export "read_off32") (param i32) (result i32)
    #|    local.get 0 i32.load offset=32)
    #|  (func (export "store_off32") (param i32 i32)
    #|    local.get 0 local.get 1 i32.store offset=32)
    #|  (func (export "f64_off16") (param i32) (result f64)
    #|    local.get 0 f64.load offset=16))
  // Valid boundary reads/writes right up to 65536.
  inspect(
    @testsuite.compare_jit_interp(wat, "read_off32", [I32(65500)], mode=Nova),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(
      wat,
      "store_off32",
      [I32(65500), I32(99)],
      mode=Nova,
    ),
    content="matched",
  )
  inspect(
    @testsuite.compare_jit_interp(wat, "f64_off16", [I32(65512)], mode=Nova),
    content="matched",
  )
  // 1 byte past end (65501 + 32 + 4 = 65537) must trap in the guard page.
  let oob1 = @testsuite.compare_jit_interp(
    wat,
    "read_off32",
    [I32(65501)],
    mode=Nova,
  )
  assert_true(@testsuite.compare_result_errors_contain(oob1, "out of bounds"))
  // 0xFFFF_FFF0 + 32 would wrap to 16 (where 42 lives!) in 32-bit arithmetic;
  // 64-bit zero-extended base+offset reaches 0x1_0000_0010 in the 4+ GiB guard region and traps!
  let wrap_read = @testsuite.compare_jit_interp(
    wat,
    "read_off32",
    [I32(-16)],
    mode=Nova,
  )
  assert_true(
    @testsuite.compare_result_errors_contain(wrap_read, "out of bounds"),
  )
  let wrap_store = @testsuite.compare_jit_interp(
    wat,
    "store_off32",
    [I32(-16), I32(77)],
    mode=Nova,
  )
  assert_true(
    @testsuite.compare_result_errors_contain(wrap_store, "out of bounds"),
  )
  let oob_f64 = @testsuite.compare_jit_interp(
    wat,
    "f64_off16",
    [I32(65513)],
    mode=Nova,
  )
  assert_true(
    @testsuite.compare_result_errors_contain(oob_f64, "out of bounds"),
  )
}

///|
test "Nova restores pinned callee-saved registers across asymmetric tail calls and exception unwinding" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (global $g (mut i64) (i64.const 100))
    #|  (tag $boom (param i64))
    #|  ;; Pins VMContext, memory0_base, and extended GPRs (has loop + >=4 locals), then tail-calls $unpinned_big!
    #|  (func $pinned_small (param $n i32) (result i64)
    #|    (local i64 i64 i64 i64 i64)
    #|    i32.const 0 i32.const 0 i64.load i64.const 1 i64.add i64.store
    #|    global.get $g i64.const 2 i64.add global.set $g
    #|    (loop $t
    #|      local.get 1 i64.const 1 i64.add local.set 1
    #|      i32.const 0 br_if $t)
    #|    local.get $n i32.eqz
    #|    (if
    #|      (then
    #|        i32.const 0 i64.load global.get $g i64.add return))
    #|    i64.const 1 i64.const 2 i64.const 3 i64.const 4
    #|    i64.const 5 i64.const 6 i64.const 7 i64.const 8
    #|    local.get $n i32.const 1 i32.sub
    #|    return_call $unpinned_big)
    #|  ;; Pure scalar leaf with 9 args (stack args!) and no VMContext/memory0 pins, tail-calling back to $pinned_small!
    #|  (func $unpinned_big
    #|    (param i64 i64 i64 i64 i64 i64 i64 i64 i32) (result i64)
    #|    local.get 8 return_call $pinned_small)
    #|  ;; Pins VMContext + memory0_base, mutates memory/global, then throws `$boom`!
    #|  (func $pinned_thrower (param i64) (result i64)
    #|    (local i64 i64 i64 i64)
    #|    i32.const 8 local.get 0 i64.store
    #|    i32.const 8 i64.load global.get $g i64.add
    #|    throw $boom)
    #|  ;; Outer caller holds pinned memory0_base, VMContext, and cached high-slot locals across both calls.
    #|  (func (export "run") (param $steps i32) (result i64)
    #|    (local $a i64) (local $b i64) (local $c i64) (local $d i64)
    #|    (local $e i64) (local $f i64) (local $h i64)
    #|    i32.const 16 i64.const 777 i64.store
    #|    i64.const 10 local.set $e
    #|    i64.const 20 local.set $f
    #|    i64.const 30 local.set $h
    #|    local.get $steps call $pinned_small local.set $a
    #|    (block $caught (result i64)
    #|      (try_table (catch $boom $caught)
    #|        i64.const 55 call $pinned_thrower return)
    #|      i64.const 0)
    #|    local.set $b
    #|    ;; Verify caller's pinned memory0_base, VMContext, and locals are intact after tail-call + unwind!
    #|    i32.const 16 i64.load
    #|    global.get $g i64.add
    #|    local.get $a i64.add
    #|    local.get $b i64.add
    #|    local.get $e i64.add
    #|    local.get $f i64.add
    #|    local.get $h i64.add))
  for mode in [@testsuite.Nova, Jit] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(250)], mode~),
      content="matched",
    )
  }
}

///|
test "Nova forwards unspilled v128 parameter and local slots directly to register call arguments" {
  let wat =
    #|(module
    #|  (global $g0 (mut v128) (v128.const i32x4 0 0 0 0))
    #|  (global $g1 (mut v128) (v128.const i32x4 0 0 0 0))
    #|  (global $g2 (mut v128) (v128.const i32x4 0 0 0 0))
    #|  (func $set_g0 (param v128) local.get 0 global.set $g0)
    #|  (func $set_g1_g2 (param v128 v128)
    #|    local.get 0 global.set $g1
    #|    local.get 1 global.set $g2)
    #|  (func $forward (param v128 v128 v128)
    #|    local.get 0 call $set_g0
    #|    local.get 1 local.get 2 call $set_g1_g2)
    #|  (func (export "run") (result i32 i32 i32)
    #|    v128.const i32x4 11 12 13 14
    #|    v128.const i32x4 21 22 23 24
    #|    v128.const i32x4 31 32 33 34
    #|    call $forward
    #|    global.get $g0 i32x4.extract_lane 0
    #|    global.get $g1 i32x4.extract_lane 1
    #|    global.get $g2 i32x4.extract_lane 3))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova invalidates AArch64 cached_memory across atomic cmpxchg before unguarded secondary memory access" {
  let wat =
    #|(module
    #|  (memory 1 1 shared)
    #|  (memory 1)
    #|  (func (export "run") (param $addr i32) (result i32 i32)
    #|    ;; Populate `cached_memory = 1` in X16/X17 via a dynamic unguarded load.
    #|    (i32.store 1 (i32.const 16) (i32.const 999))
    #|    (drop (i32.load 1 (local.get $addr)))
    #|    ;; `cmpxchg` on memory 0 overwrites X16 with the expected operand (`0x12345678`).
    #|    (i32.atomic.store 0 (i32.const 0) (i32.const 0x12345678))
    #|    (i32.atomic.rmw.cmpxchg 0 (i32.const 0) (i32.const 0x12345678) (i32.const 42))
    #|    ;; Proven-in-bounds constant load on memory 1 (`check=false`) must NOT reuse stale X16!
    #|    (i32.load 1 (i32.const 16))))
  for mode in [@testsuite.Nova, Jit] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(16)], mode~),
      content="matched",
    )
  }
}

///|
test "Nova reconciles outer block and if local snapshots on branches and catches out of try_table" {
  let wat =
    #|(module
    #|  (tag $e (param i64))
    #|  (func $may_throw (param i32)
    #|    local.get 0 if i64.const 500 throw $e end)
    #|  ;; Case 1: outer `block $out` adopts a non-empty `join_snap` from an early outer `br_if`,
    #|  ;; then an inner `try_table` branches or catches to `$out`.
    #|  (func (export "early_outer_snap") (param $mode i32) (result i64 f64)
    #|    (local $a i64) (local $b i64) (local $c i64) (local $d i64)
    #|    (local $x i64) (local $f f64)
    #|    i64.const 77 local.set $x
    #|    f64.const 3.5 local.set $f
    #|    (block $out (result i64)
    #|      i64.const 10
    #|      local.get $mode i32.eqz br_if $out
    #|      drop
    #|      (try_table (catch $e $out)
    #|        local.get $mode i32.const 1 i32.eq
    #|        if
    #|          i64.const 20 br $out
    #|        end
    #|        local.get $mode i32.const 2 i32.eq call $may_throw)
    #|      i64.const 88 local.set $x
    #|      f64.const 7.25 local.set $f
    #|      i64.const 30)
    #|    local.get $x i64.add
    #|    local.get $f)
    #|  ;; Case 2: first incoming edge to `$out` comes from inside `try_table`, while fallthrough
    #|  ;; modifies cached high-slot GPR/FPR locals before reaching `end`.
    #|  (func (export "try_first_snap") (param $mode i32) (result i64 f64)
    #|    (local $pad0 i64) (local $pad1 i64) (local $pad2 i64) (local $pad3 i64)
    #|    (local $x i64) (local $f f64)
    #|    i64.const 41 local.set $x
    #|    f64.const 2.25 local.set $f
    #|    (block $out
    #|      (try_table (catch_all $out)
    #|        local.get $mode i32.const 1 i32.eq br_if $out
    #|        local.get $mode i32.const 2 i32.eq call $may_throw)
    #|      local.get $x i64.const 9 i64.add local.set $x
    #|      local.get $f f64.const 1.75 f64.add local.set $f)
    #|    local.get $x local.get $f)
    #|  ;; Case 3: outer `if` without `else` (adopts entry snapshot on false jump) wrapping `try_table (br 1)`.
    #|  (func (export "if_no_else_try_br") (param $cond i32) (param $brk i32) (result i64 f64)
    #|    (local $x i64) (local $f f64)
    #|    i64.const 123 local.set $x
    #|    f64.const 4.5 local.set $f
    #|    local.get $cond
    #|    (if
    #|      (then
    #|        (try_table
    #|          local.get $brk br_if 1)
    #|        i64.const 456 local.set $x
    #|        f64.const 9.5 local.set $f))
    #|    local.get $x local.get $f))
  for mode in [@testsuite.Nova, Jit] {
    for m in [0, 1, 2, 3] {
      inspect(
        @testsuite.compare_jit_interp(wat, "early_outer_snap", [I32(m)], mode~),
        content="matched",
      )
      inspect(
        @testsuite.compare_jit_interp(wat, "try_first_snap", [I32(m)], mode~),
        content="matched",
      )
    }
    for cond in [0, 1] {
      for brk in [0, 1] {
        inspect(
          @testsuite.compare_jit_interp(
            wat,
            "if_no_else_try_br",
            [I32(cond), I32(brk)],
            mode~,
          ),
          content="matched",
        )
      }
    }
  }
}

///|
test "Nova preserves x64 rcx register parameter across rep stosq when preceded by stack-passed float and v128 parameters" {
  let wat =
    #|(module
    #|  (func $callee
    #|    (param f64 f64 f64 f64 f64 f64 f64 f64 f64 v128 i64 i64 i64 i64)
    #|    (result f64 i64 i64)
    #|    (local i64 i64 i64 i64 i64 i64 i64 i64 i64 i64)
    #|    ;; Param 8 (`f64`) and param 9 (`v128`) are passed on the stack on x64,
    #|    ;; while param 12 (`i64`) arrives in `rcx` alongside 10 zeroed locals (`> 8`).
    #|    local.get 0 local.get 8 f64.add
    #|    local.get 9 i64x2.extract_lane 1
    #|    local.get 10 i64.add local.get 11 i64.add
    #|    local.get 12 i64.const 100 i64.mul i64.add
    #|    local.get 13 i64.add
    #|    local.get 14 local.get 23 i64.add)
    #|  (func (export "run") (result f64 i64 i64)
    #|    f64.const 1 f64.const 2 f64.const 3 f64.const 4
    #|    f64.const 5 f64.const 6 f64.const 7 f64.const 8 f64.const 9.5
    #|    v128.const i64x2 11 22
    #|    i64.const 101 i64.const 202 i64.const 303 i64.const 404
    #|    call $callee))
  for mode in [@testsuite.Nova, Jit] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [], mode~),
      content="matched",
    )
  }
}

///|
test "Nova executes direct FPR float neg, abs, copysign, select, globals, unguarded memory, and vector lane extracts" {
  let wat =
    #|(module
    #|  (memory 0)
    #|  (memory 1)
    #|  (global $gf64 (mut f64) (f64.const -3.25))
    #|  (global $gf32 (mut f32) (f32.const -1.5))
    #|  (func (export "run") (param $c i32) (result f64 f32 i64 i32)
    #|    (local $d f64) (local $s f32)
    #|    global.get $gf64 f64.abs f64.neg
    #|    f64.const 2.0 f64.copysign
    #|    f64.const -9.75
    #|    local.get $c i32.const 0 i32.gt_s
    #|    (select (result f64))
    #|    local.tee $d
    #|    global.set $gf64
    #|    i32.const 24 global.get $gf64 f64.store 1
    #|    global.get $gf32 f32.abs f32.neg
    #|    f32.const -5.0 f32.copysign
    #|    f32.const 4.25
    #|    local.get $c
    #|    select
    #|    local.tee $s
    #|    global.set $gf32
    #|    i32.const 12 global.get $gf32 f32.store 1
    #|    i32.const 24 f64.load 1
    #|    v128.const f64x2 1.5 -2.5 f64x2.extract_lane 1 f64.copysign
    #|    i32.const 12 f32.load 1
    #|    v128.const f32x4 1.0 -2.0 3.0 -4.0 f32x4.extract_lane 3 f32.add
    #|    local.get $d i64.trunc_sat_f64_s
    #|    local.get $s i32.trunc_f32_s))
  for mode in [@testsuite.Nova, Jit] {
    for c in [-1, 0, 1] {
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [I32(c)], mode~),
        content="matched",
      )
    }
  }
}

///|
test "Nova indexes dense branches and transfers results to different stack heights" {
  let wat =
    #|(module (func (export "run") (param i32) (result i32)
    #|  block $outer (result i32)
    #|    i32.const 100
    #|    block $inner (result i32)
    #|      i32.const 7 local.get 0
    #|      br_table $inner $outer 2 $inner $outer 2 $inner $outer 2 $inner $outer 2 $outer
    #|    end
    #|    i32.add
    #|  end
    #|  i32.const 1 i32.add))
  for index in [0, 1, 2, 9, 10, 11, 12, -1, -2147483648] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(index)], mode=Nova),
      content="matched",
    )
  }
}

///|
test "Nova dense branches share a loop backedge and preserve OSR" {
  let wat =
    #|(module (func (export "run") (param i32) (result i32)
    #|  block $done
    #|    loop $again
    #|      local.get 0 i32.const 1 i32.sub local.tee 0
    #|      br_table $done 0 0 0 0 0 0 0 0 0 0 0 $again
    #|    end
    #|  end local.get 0))
  for mode in [@testsuite.Nova, Osr] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(17)], mode~),
      content="matched",
    )
  }
}

///|
test "Nova floating comparisons feed selects and branches on ordered and unordered inputs" {
  for op in ["eq", "ne", "lt", "le", "gt", "ge"] {
    let wat =
      #|(module (func (export "run") (param f64) (result i32)
      #|  i32.const 11 i32.const 22
      $|  local.get 0 f64.const 1 f64.\{op} select
      $|  local.get 0 f64.const 1 f64.\{op} br_if 0
      #|  i32.const 5 i32.add))
    for x in [0.0, 1.0, 2.0, 0.0 / 0.0] {
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [F64(x)], mode=Nova),
        content="matched",
      )
    }
  }
}

///|
test "Nova reduces power-of-two arithmetic at the operand width" {
  for (ty, high) in [("i32", "-2147483648"), ("i64", "-9223372036854775808")] {
    for n in ["1", "256", high, "17", "-65536"] {
      let wat =
        $|(module (func (export "run") (param \{ty}) (result \{ty} \{ty} \{ty} \{ty} \{ty})
        $|  local.get 0 \{ty}.const \{n} \{ty}.mul
        $|  local.get 0 \{ty}.const \{n} \{ty}.div_u
        $|  local.get 0 \{ty}.const \{n} \{ty}.rem_u
        $|  local.get 0 \{ty}.const \{n} \{ty}.div_s
        $|  local.get 0 \{ty}.const \{n} \{ty}.rem_s))
      let arg : @types.Value = if ty == "i32" { I32(-37) } else { I64(-37L) }
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [arg], mode=Nova),
        content="matched",
      )
    }
  }
}

///|
test "Nova initializes untouched slots around entry assignments and reads" {
  let wat =
    #|(module
    #| (func $f (param i32) (result i64 f64 i32 i32) (local i64 f64 i32 i32)
    #|   i64.const 101 local.set 1
    #|   f64.const 3.5 local.set 2
    #|   local.get 1 local.get 2 local.get 3
    #|   i32.const 9 local.set 3
    #|   local.get 4 local.get 0 local.set 4)
    #| (func (export "run") (result i64 f64 i32 i32)
    #|   i32.const 45 call $f drop drop drop drop
    #|   i32.const 42 call $f))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova preserves call effects, roots and late local reads when discarding results" {
  for padding in ["", "nop ".repeat(70)] {
    let wat =
      #|(module
      #| (global $g (mut i32) i32.const 0)
      #| (func $next (result i32)
      #|   global.get $g i32.const 1 i32.add global.set $g global.get $g)
      #| (func (export "run") (result i32 i32 i32) (local i32 i32 funcref)
      #|   call $next local.set 0
      #|   call $next local.set 1
      #|   call $next drop
      $|   \{padding}
      #|   i32.const 1 if (result i32) local.get 0 else i32.const 99 end
      #|   global.get $g local.get 2 ref.is_null))
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
      content="matched",
    )
  }
}

///|
test "Nova keeps loop locals through nested calls, stack arguments and multi-value returns" {
  let wat =
    #|(module
    #| (func $last (param i32 i32 i32 i32 i32 i32 i32 i32) (result i32)
    #|   local.get 7)
    #| (func $step (param i32) (result i32 i32) (local i32 i32)
    #|   i32.const 3 local.set 1
    #|   loop
    #|     local.get 2
    #|     i32.const 1 i32.const 2 i32.const 3 i32.const 4
    #|     i32.const 5 i32.const 6 i32.const 7 local.get 0 call $last
    #|     i32.add local.set 2
    #|     local.get 1 i32.const 1 i32.sub local.tee 1 br_if 0
    #|   end local.get 0 local.get 2)
    #| (func (export "run") (result i32 i32) (local i32 i32 i32)
    #|   i32.const 8 local.set 0
    #|   i32.const 9 local.set 1
    #|   i32.const 10 local.set 2
    #|   loop
    #|     local.get 1 local.get 0 call $step i32.add i32.add local.set 1
    #|     local.get 2 local.get 1 i32.xor local.set 2
    #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|   end local.get 1 local.get 2))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova writes back loop locals for catch entries and retains operands across void calls" {
  let wat =
    #|(module
    #| (tag $err)
    #| (func $fail throw $err)
    #| (func $noop)
    #| (func (export "run") (result i32) (local i32)
    #|   block $caught
    #|     loop
    #|       try_table (catch_all $caught)
    #|         i32.const 41 local.set 0
    #|         call $fail
    #|       end
    #|       unreachable
    #|     end
    #|   end
    #|   local.get 0 call $noop i32.const 1 i32.add))
  inspect(
    @testsuite.compare_jit_interp(wat, "run", [], mode=Nova),
    content="matched",
  )
}

///|
test "Nova keeps branch results and else inputs across nested return joins" {
  let wat =
    #|(module
    #|  (func (export "run") (param i32) (result i32) (local i32)
    #|    local.get 0 i32.const 10 i32.add local.set 1
    #|    block (result i32)
    #|      local.get 0 if (result i32)
    #|        local.get 1 i32.const 7 i32.mul local.tee 1
    #|        local.get 0 i32.const 1 i32.and br_if 1
    #|        drop local.get 1 i32.const 3 i32.add
    #|      else
    #|        local.get 1
    #|      end
    #|    end))
  for i in [0, 1, 2] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(i)], mode=Nova),
      content="matched",
    )
  }
}

///|
test "Nova join liveness preserves values read only on the taken edge" {
  let wat =
    #|(module
    #|  (func $mix (param i32) (result i32) local.get 0 i32.const 3 i32.mul)
    #|  (func (export "run") (param i32) (result i32) (local v128 i32 f64)
    #|    local.get 0 i32.const 17 i32.add local.set 2
    #|    local.get 0 f64.convert_i32_u local.set 3
    #|    block $out
    #|      local.get 0 i32.const 1 i32.and if
    #|        local.get 2 call $mix local.set 2
    #|        local.get 3 f64.const 9 f64.add local.set 3
    #|      end
    #|      local.get 0 i32.const 2 i32.and br_if $out
    #|      i32.const 12 local.tee 2 f64.convert_i32_u local.set 3
    #|    end
    #|    local.get 2 local.get 3 i32.trunc_f64_u i32.add))
  for i in [0, 1, 2, 3] {
    inspect(
      @testsuite.compare_jit_interp(wat, "run", [I32(i)], mode=Nova),
      content="matched",
    )
  }
}

///|
test "Nova resolves a deferred outer join from a nested branch" {
  // The first edge has no dirty locals. The second arrives from inside
  // the if, and the continuation can read its new value via $read.
  for depth in [0, 40] {
    let wat =
      $|(module
      $|  (func (export "run") (param i32) (result i32) (local i32)
      $|    block $read
      $|      \{"block ".repeat(depth)}
      $|      block $merge
      $|        local.get 0 i32.const 1 i32.and br_if $merge
      $|        local.get 0 i32.const 2 i32.and if
      $|          local.get 0 i32.const 17 i32.add local.set 1
      $|          br $merge
      $|        end
      $|        i32.const 23 local.set 1
      $|      end
      $|      \{"end ".repeat(depth)}
      $|      local.get 0 i32.const 4 i32.and br_if $read
      $|      i32.const 99 local.set 1
      $|    end
      $|    local.get 1))
    for i in [0, 2, 4, 5, 6] {
      inspect(
        @testsuite.compare_jit_interp(wat, "run", [I32(i)], mode=Nova),
        content="matched",
      )
    }
  }
}
