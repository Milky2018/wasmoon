///|
fn contains_scalar_op(f : @milkir.Function, op : @milkir.ScalarOp) -> Bool {
  f.blocks.any(block => {
    block
    .instruction_ids()
    .any(id => f.instruction_by_id(id).unwrap().opcode == Scalar(op))
  })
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
