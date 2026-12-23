///|
fn build_constant_expression(
  name : String,
) -> @milkir.Function raise @milkir.VerifyError {
  let builder = @milkir.FunctionBuilder(name)
  builder.add_result(I32)
  let left = builder.iconst_i32(20)
  let right = builder.iconst_i32(22)
  let answer = builder.iadd(left, right)
  builder.return_([answer])
  builder.finalize()
}

///|
test "public default optimizer folds a constant expression" {
  let func = build_constant_expression("default_optimize")
  @optimize.optimize(func) |> ignore
  inspect(
    func.print(),
    content=(
      #|function default_optimize() -> i32 {
      #|block0:
      #|    v2:i32 = iconst 42
      #|    return v2
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "public cleanup is mandatory for large functions" {
  let builder = @milkir.FunctionBuilder("large_dead_function")
  for i in 0..<300 {
    builder.iconst_i32(i) |> ignore
  }
  builder.return_([])
  let func = builder.finalize()
  inspect(@optimize.instruction_count(func), content="300")
  @optimize.cleanup(func) |> ignore
  inspect(@optimize.instruction_count(func), content="0")
  inspect(
    func.print(),
    content=(
      #|function large_dead_function() {
      #|block0:
      #|    return
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "public cleanup folds a constant expression" {
  let builder = @milkir.FunctionBuilder("fold")
  builder.add_result(I32)
  let left = builder.iconst_i32(20)
  let right = builder.iconst_i32(22)
  let answer = builder.iadd(left, right)
  builder.return_([answer])
  let func = builder.finalize()
  @optimize.cleanup(func) |> ignore
  inspect(
    func.print(),
    content=(
      #|function fold() -> i32 {
      #|block0:
      #|    v2:i32 = iconst 42
      #|    return v2
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "public optimizer eliminates a duplicate expression" {
  let builder = @milkir.FunctionBuilder("common_subexpression")
  let left = builder.add_param(I32)
  let right = builder.add_param(I32)
  builder.add_result(I32)
  builder.iadd(left, right) |> ignore
  let result = builder.iadd(left, right)
  builder.return_([result])
  let func = builder.finalize()
  inspect(@optimize.instruction_count(func), content="2")
  @optimize.optimize(func) |> ignore
  inspect(@optimize.instruction_count(func), content="1")
  inspect(
    func.print(),
    content=(
      #|function common_subexpression(v0:i32, v1:i32) -> i32 {
      #|block0:
      #|    v3:i32 = iadd v0, v1
      #|    return v3
      #|}
      #|
    ),
  )
  func.verify()
}

///|
fn build_optimization_boundary_function(
  name : String,
  instruction_count : Int32,
) -> @milkir.Function raise @milkir.VerifyError {
  let builder = @milkir.FunctionBuilder(name)
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let effect = builder.get_function().declare_external_symbol("effect")
  for _ in 0..<(instruction_count - 2) {
    builder.call_symbol(effect, None, []) |> ignore
  }
  let eight = builder.iconst_i32(8)
  let product = builder.imul(value, eight)
  builder.return_([product])
  builder.finalize()
}

///|
test "public optimization quality is continuous across 300 instructions" {
  let optimized : Array[Bool] = []
  for count in [299, 300, 301] {
    let func = build_optimization_boundary_function("boundary_\{count}", count)
    inspect(@optimize.instruction_count(func), content="\{count}")
    @optimize.optimize(func) |> ignore
    let text = func.print()
    optimized.push(text.contains("ishl") && !text.contains("imul"))
    func.verify()
  }
  debug_inspect(optimized, content="[true, true, true]")
}

///|
test "public optimizer rewrites the complete reachable function" {
  let builder = @milkir.FunctionBuilder("rewrite_fairness")
  let value = builder.add_param(I32)
  let results : Array[@milkir.Value] = []
  builder.add_result(I32)
  let eight = builder.iconst_i32(8)
  results.push(builder.imul(value, eight))
  // Keep the intervening pure expressions live. Direct acyclic rewriting is
  // linear and must not stop when the precise-memory GVN budget is exhausted.
  for offset in 0..<300 {
    builder.add_result(I32)
    let constant = builder.iconst_i32(offset + 17)
    results.push(builder.iadd(value, constant))
  }
  builder.add_result(I32)
  results.push(builder.imul(value, eight))
  builder.return_(results)
  let func = builder.finalize()
  @optimize.optimize(func) |> ignore
  let text = func.print()
  inspect(text.contains("ishl"), content="true")
  inspect(text.contains("imul"), content="false")
  func.verify()
}

///|
test "public optimizer preserves local rewrites across a region boundary" {
  let builder = @milkir.FunctionBuilder("regional_context")
  let value = builder.add_param(I32)
  let results : Array[@milkir.Value] = []
  // 126 one-node definitions plus the constant and first shift put that shift
  // exactly at the 128-value boundary.
  for _ in 0..<126 {
    builder.add_result(I32)
    results.push(builder.bnot(value))
  }
  builder.add_result(I32)
  let one = builder.iconst_i32(1)
  let first = builder.ishl(value, one)
  let two = builder.iconst_i32(2)
  results.push(builder.ishl(first, two))
  builder.return_(results)
  let func = builder.finalize()
  @optimize.optimize(func) |> ignore
  let text = func.print()
  inspect(text.contains("ishl v128"), content="false")
  func.verify()
}

///|
test "public optimizer derives power-of-two strength-reduction constants" {
  let builder = @milkir.FunctionBuilder("strength_reduce")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let eight = builder.iconst_i32(8)
  let product = builder.imul(value, eight)
  let quotient = builder.udiv(value, eight)
  let remainder = builder.urem(value, eight)
  builder.return_([product, quotient, remainder])
  let func = builder.finalize()
  @optimize.optimize(func) |> ignore
  inspect(
    func.print(),
    content=(
      #|function strength_reduce(v0:i32) -> i32, i32, i32 {
      #|block0:
      #|    v5:i32 = iconst 3
      #|    v6:i32 = ishl v0, v5
      #|    v7:i32 = iconst 3
      #|    v8:i32 = ushr v0, v7
      #|    v9:i32 = iconst 7
      #|    v10:i32 = band v0, v9
      #|    return v6, v8, v10
      #|}
      #|
    ),
  )
  func.verify()
}

///|
test "public optimizer preserves observable and trapping operations" {
  let builder = @milkir.FunctionBuilder("effects")
  let address = builder.add_param(Ptr)
  let value = builder.add_param(I32)
  let offset = builder.add_param(I64)
  builder.load_ptr(I32, address, offset) |> ignore
  builder.store_ptr(I32, address, value, offset)
  let symbol = builder.get_function().declare_external_symbol("effect")
  builder.call_symbol(symbol, None, []) |> ignore
  builder.emit_void_ext_inst(ExtOp("demo", "effect", []), [])
  builder.return_([])
  let func = builder.finalize()
  @optimize.optimize(func) |> ignore
  debug_inspect(
    func.print(),
    content=(
      #|"function effects(v0:ptr, v1:i32, v2:i64) {\nblock0:\n    v3:i32 = load.i32 v0, v2\n    store.i32 v0, v1, v2\n    call effect()\n    ext.demo.effect \n    return\n}\n"
    ),
  )
  func.verify()
}

///|
test "use counts include repeated operands and every input of a select" {
  let b = @milkir.FunctionBuilder("count_uses")
  b.add_result(I32)
  let k = b.iconst_i32(1)
  let copy = b.copy(k)
  let sum = b.iadd(copy, copy)
  let chosen = b.select(k, sum, copy)
  b.return_([chosen])
  let counts = @optimize.compute_use_counts(b.finalize())
  debug_inspect(
    [counts[k.id], counts[copy.id], counts[sum.id], counts[chosen.id]],
    content="[2, 3, 1, 1]",
  )
}

///|
test "public cleanup masks negative shift counts using WebAssembly width semantics" {
  let builder = @milkir.FunctionBuilder("negative_shifts")
  builder.add_result(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  builder.add_result(I64)
  let one32 = builder.iconst_i32(1)
  let neg32 = builder.iconst_i32(-1)
  let top32 = builder.iconst_i32(-2147483648)
  let shl32 = builder.ishl(one32, neg32)
  let sshr32 = builder.sshr(top32, neg32)
  let ushr32 = builder.ushr(top32, neg32)
  let one64 = builder.iconst_i64(1L)
  let neg64 = builder.iconst_i64(-1L)
  let shl64 = builder.ishl(one64, neg64)
  builder.return_([shl32, sshr32, ushr32, shl64])
  let func = builder.finalize()
  @optimize.cleanup(func) |> ignore
  inspect(
    func.print(),
    content=(
      #|function negative_shifts() -> i32, i32, i32, i64 {
      #|block0:
      #|    v3:i32 = iconst -2147483648
      #|    v4:i32 = iconst -1
      #|    v5:i32 = iconst 1
      #|    v8:i64 = iconst -9223372036854775808
      #|    return v3, v4, v5, v8
      #|}
      #|
    ),
  )
  func.verify()
}
