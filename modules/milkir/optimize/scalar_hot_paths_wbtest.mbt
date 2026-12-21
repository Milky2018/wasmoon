///|
fn contains_scalar_op(f : @milkir.Function, op : @milkir.ScalarOp) -> Bool {
  f.blocks.any(block => {
    block
    .instruction_ids()
    .any(id => f.instruction_by_id(id).unwrap().opcode == Scalar(op))
  })
}

///|
test "constant folding handles signed remainder when the quotient overflows" {
  for ty in ([I32, I64] : Array[@milkir.Type]) {
    let min = if ty == I32 { -2147483648L } else { -9223372036854775808L }
    let f = @milkir.FunctionBuilder("minimum_remainder")
    f.add_result(ty)
    f.return_([f.srem(f.iconst(ty, min), f.iconst(ty, -1L))])
    let func = f.finalize()
    cleanup(func) |> ignore
    func.verify()
    assert_false(contains_scalar_op(func, IntBinary(SignedRem)))
    assert_eq(migration_eval(func, []), 0L)
  }
}

///|
test "complementary dynamic counts rotate modulo operand width" {
  for ty in ([I32, I64] : Array[@milkir.Type]) {
    let width = if ty == I32 { 32L } else { 64L }
    for base in [0L, width, width + 1L] {
      for left in [true, false] {
        let f = @milkir.FunctionBuilder("dynamic_rotate")
        let x = f.add_param(ty)
        let n = f.add_param(ty)
        f.add_result(ty)
        let m = f.isub(f.iconst(ty, base), n)
        let v = if left {
          f.bor(f.ishl(x, n), f.ushr(x, m))
        } else {
          f.bor(f.ishl(x, m), f.ushr(x, n))
        }
        f.return_([v])
        let func = f.finalize()
        let counts = [0L, 1L, -1L, width, width + 1L]
        let expected = counts.map(n => migration_eval(func, [-315034269L, n]))
        optimize(func) |> ignore
        func.verify()
        assert_eq(
          contains_scalar_op(
            func,
            IntBinary(if left { RotateLeft } else { RotateRight }),
          ),
          base != width + 1L,
        )
        assert_eq(
          counts.map(n => migration_eval(func, [-315034269L, n])),
          expected,
        )
      }
    }
  }
}

///|
test "single-use signed divisibility tests preserve negative inputs and observable remainders" {
  for ty in ([I32, I64] : Array[@milkir.Type]) {
    let min = if ty == I32 { -2147483648L } else { -9223372036854775808L }
    for divisor in [8L, -8L, min, 3L, 0L] {
      for extra_use in [false, true] {
        let f = @milkir.FunctionBuilder("divisibility")
        let x = f.add_param(ty)
        let r = f.srem(x, f.iconst(ty, divisor))
        let zero = f.iconst(ty, 0L)
        let condition = f.icmp_ne(zero, r)
        f.add_result(I32)
        if extra_use {
          f.add_result(ty)
          f.return_([condition, r])
        } else {
          f.return_([condition])
        }
        let func = f.finalize()
        optimize(func) |> ignore
        func.verify()
        if divisor == 0L {
          assert_true(contains_scalar_op(func, IntBinary(SignedRem)))
        } else if !extra_use && divisor != 3L {
          assert_true(contains_scalar_op(func, IntBinary(And)))
          assert_false(contains_scalar_op(func, IntBinary(SignedShiftRight)))
          for x in [min, min + 1L, -9L, -8L, -1L, 0L, 8L] {
            assert_eq(
              migration_eval(func, [x]),
              if x % divisor == 0L {
                0L
              } else {
                1L
              },
            )
          }
        } else if extra_use && divisor == 8L {
          assert_true(contains_scalar_op(func, IntBinary(SignedShiftRight)))
        }
      }
    }
  }
}

///|
test "diamond selection preserves zero-branch polarity and keeps trapping arms conditional" {
  for trapping in [false, true] {
    let f = @milkir.FunctionBuilder("integer_diamond")
    let cond = f.add_param(I32)
    let x = f.add_param(I64)
    f.add_result(I32)
    let yes = f.create_block()
    let no = f.create_block()
    let join = f.create_block()
    let phi = f.add_block_param(join, I32)
    f.brz(cond, yes, no)
    f.switch_to_block(yes)
    f.jump(join, [f.iconst_i32(17)])
    f.switch_to_block(no)
    let v = if trapping { f.sdiv(cond, cond) } else { f.ireduce(I32, x) }
    f.jump(join, [v])
    f.switch_to_block(join)
    f.return_([phi])
    let func = f.finalize()
    optimize(func) |> ignore
    func.verify()
    assert_eq(contains_scalar_op(func, Select), !trapping)
    if !trapping {
      assert_eq(migration_eval(func, [0L, 31L]), 17L)
      assert_eq(migration_eval(func, [-1L, 31L]), 31L)
    }
  }
}

///|
test "packed selects bypass only sentinels disjoint from the payload range" {
  for signed in [true, false] {
    for reversed in [false, true] {
      for sentinel in [-1L, 0L, 4294967295L, 4294967296L] {
        let f = @milkir.FunctionBuilder("packed_select")
        let condition = f.add_param(I32)
        let x = f.add_param(I32)
        let fallback = f.add_param(I32)
        let k = f.iconst_i64(sentinel)
        let extended = if signed {
          f.sextend(I64, x)
        } else {
          f.uextend(I64, x)
        }
        let packed = if reversed {
          f.select(condition, extended, k)
        } else {
          f.select(condition, k, extended)
        }
        let truncated = f.ireduce(I32, packed)
        let answer = if reversed {
          f.select(f.icmp_ne(k, packed), truncated, fallback)
        } else {
          f.select(f.icmp_eq(packed, k), fallback, truncated)
        }
        f.add_result(I32)
        f.return_([answer])
        let func = f.finalize()
        let inputs = [
          [0L, -1L, 13L],
          [-7L, -1L, 13L],
          [0L, 0L, 13L],
          [1L, 0L, 13L],
        ]
        let expected = inputs.map(input => migration_eval(func, input))
        optimize(func) |> ignore
        func.verify()
        assert_eq(inputs.map(input => migration_eval(func, input)), expected)
        let disjoint = if signed {
          sentinel > 2147483647L
        } else {
          sentinel < 0L || sentinel > 4294967295L
        }
        if disjoint {
          assert_false(contains_scalar_op(func, Convert(IntReduce)))
        }
      }
    }
  }
}
