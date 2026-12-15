///|
test "acyclic rewrite recognizes a value and its complement" {
  let builder = @milkir.FunctionBuilder("xor_complement")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let complement = builder.bnot(value)
  let result = builder.bxor(value, complement)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function xor_complement(v0:i32) -> i32 {
      #|block0:
      #|    v2:i32 = iconst -1
      #|    return v2
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite applies bitwise absorption" {
  let builder = @milkir.FunctionBuilder("bitwise_absorption")
  let left = builder.add_param(I64)
  let right = builder.add_param(I64)
  builder.add_result(I64)
  let intersection = builder.band(left, right)
  let result = builder.bor(intersection, left)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function bitwise_absorption(v0:i64, v1:i64) -> i64 {
      #|block0:
      #|    return v0
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite cancels a nested xor operand" {
  let builder = @milkir.FunctionBuilder("xor_cancel")
  let left = builder.add_param(I32)
  let right = builder.add_param(I32)
  builder.add_result(I32)
  let inner = builder.bxor(left, right)
  let result = builder.bxor(inner, right)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function xor_cancel(v0:i32, v1:i32) -> i32 {
      #|block0:
      #|    return v0
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite cancels opposite rotations" {
  let builder = @milkir.FunctionBuilder("rotate_cancel")
  let value = builder.add_param(I64)
  let amount = builder.add_param(I64)
  builder.add_result(I64)
  let inner = builder.rotr(value, amount)
  let result = builder.rotl(inner, amount)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function rotate_cancel(v0:i64, v1:i64) -> i64 {
      #|block0:
      #|    return v0
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite combines constant rotations" {
  let builder = @milkir.FunctionBuilder("rotate_combine")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let five = builder.iconst_i32(5)
  let inner = builder.rotl(value, five)
  let seven = builder.iconst_i32(7)
  let result = builder.rotl(inner, seven)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function rotate_combine(v0:i32) -> i32 {
      #|block0:
      #|    v5:i32 = iconst 12
      #|    v6:i32 = rotl v0, v5
      #|    return v6
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite folds overflowing constant shifts" {
  let builder = @milkir.FunctionBuilder("shift_overflow")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let twenty = builder.iconst_i32(20)
  let inner = builder.ishl(value, twenty)
  let result = builder.ishl(inner, twenty)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function shift_overflow(v0:i32) -> i32 {
      #|block0:
      #|    v3:i32 = iconst 0
      #|    return v3
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite replaces a shift round trip with a mask" {
  let builder = @milkir.FunctionBuilder("shift_mask")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let eight = builder.iconst_i32(8)
  let inner = builder.ushr(value, eight)
  let result = builder.ishl(inner, eight)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function shift_mask(v0:i32) -> i32 {
      #|block0:
      #|    v4:i32 = iconst -256
      #|    v5:i32 = band v0, v4
      #|    return v5
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite masks high bits after a left-shift round trip" {
  let builder = @milkir.FunctionBuilder("shift_low_mask")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let eight = builder.iconst_i32(8)
  let inner = builder.ishl(value, eight)
  let result = builder.ushr(inner, eight)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function shift_low_mask(v0:i32) -> i32 {
      #|block0:
      #|    v4:i32 = iconst 16777215
      #|    v5:i32 = band v0, v4
      #|    return v5
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite saturates combined signed shifts at the sign bit" {
  let builder = @milkir.FunctionBuilder("signed_shift_combine")
  let value = builder.add_param(I32)
  builder.add_result(I32)
  let twenty = builder.iconst_i32(20)
  let inner = builder.sshr(value, twenty)
  let result = builder.sshr(inner, twenty)
  builder.return_([result])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function signed_shift_combine(v0:i32) -> i32 {
      #|block0:
      #|    v4:i32 = iconst 31
      #|    v5:i32 = sshr v0, v4
      #|    return v5
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")
}

///|
test "acyclic rewrite recognizes 32-bit and rotate-assisted byte swaps" {
  let builder = @milkir.FunctionBuilder("bswap32_shift_mask")
  let x = builder.add_param(I32)
  builder.add_result(I32)
  let c8 = builder.iconst_i32(8)
  let c24 = builder.iconst_i32(24)
  let m1 = builder.iconst_i32(0x0000_FF00)
  let m2 = builder.iconst_i32(0x00FF_0000)
  let b3 = builder.ishl(x, c24)
  let b2 = builder.band(builder.ishl(x, c8), m2)
  let b1 = builder.band(builder.ushr(x, c8), m1)
  let b0 = builder.ushr(x, c24)
  let swapped = builder.bor(builder.bor(b3, b2), builder.bor(b1, b0))
  builder.return_([swapped])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function bswap32_shift_mask(v0:i32) -> i32 {
      #|block0:
      #|    v13:i32 = bswap v0
      #|    return v13
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")

  let rot_builder = @milkir.FunctionBuilder("bswap32_rotate_pair")
  let y = rot_builder.add_param(I32)
  rot_builder.add_result(I32)
  let r8 = rot_builder.iconst_i32(8)
  let r16 = rot_builder.iconst_i32(16)
  let hi_mask = rot_builder.iconst_i32(-16711936) // 0xFF00FF00
  let lo_mask = rot_builder.iconst_i32(0x00FF_00FF)
  let pair_swap = rot_builder.bor(
    rot_builder.ushr(rot_builder.band(y, hi_mask), r8),
    rot_builder.ishl(rot_builder.band(y, lo_mask), r8),
  )
  let rot_swapped = rot_builder.rotr(pair_swap, r16)
  rot_builder.return_([rot_swapped])
  let rot_func = rot_builder.get_function()
  optimize_with_level(rot_func, O2) |> ignore
  inspect(
    rot_func.print(),
    content=(
      #|function bswap32_rotate_pair(v0:i32) -> i32 {
      #|block0:
      #|    v10:i32 = bswap v0
      #|    return v10
      #|}
      #|
    ),
  )
  inspect(rot_func.verify(), content="()")
}

///|
test "acyclic rewrite recognizes 64-bit byte swap and skips unmasked add-xor-rotate DAGs" {
  let builder = @milkir.FunctionBuilder("bswap64_add_xor")
  let x = builder.add_param(I64)
  builder.add_result(I64)
  let mut acc : @milkir.Value? = None
  for lane in 0..<8 {
    let target_lane = 7 - lane
    let mask = builder.iconst_i64(0xFFL << (lane * 8))
    let masked = builder.band(x, mask)
    let term = if target_lane > lane {
      builder.ishl(
        masked,
        builder.iconst_i64(((target_lane - lane) * 8).to_int64()),
      )
    } else {
      builder.ushr(
        masked,
        builder.iconst_i64(((lane - target_lane) * 8).to_int64()),
      )
    }
    acc = match acc {
      None => Some(term)
      Some(prev) =>
        Some(
          if lane % 2 == 0 {
            builder.iadd(prev, term)
          } else {
            builder.bxor(prev, term)
          },
        )
    }
  }
  builder.return_([acc.unwrap()])
  let func = builder.get_function()
  optimize_with_level(func, O2) |> ignore
  inspect(
    func.print(),
    content=(
      #|function bswap64_add_xor(v0:i64) -> i64 {
      #|block0:
      #|    v39:i64 = bswap v0
      #|    return v39
      #|}
      #|
    ),
  )
  inspect(func.verify(), content="()")

  // Deep BLAKE2b-like mixing DAG of add/xor/rotr(32, 24, 16, 63) has no byte masks
  // or logical byte shifts and must stay untouched without superlinear scans.
  let mix = @milkir.FunctionBuilder("blake2b_mix_dag")
  let mut a = mix.add_param(I64)
  let mut b = mix.add_param(I64)
  let mut c = mix.add_param(I64)
  let mut d = mix.add_param(I64)
  mix.add_result(I64)
  let r32 = mix.iconst_i64(32L)
  let r24 = mix.iconst_i64(24L)
  let r16 = mix.iconst_i64(16L)
  let r63 = mix.iconst_i64(63L)
  for _ in 0..<12 {
    a = mix.iadd(a, b)
    d = mix.rotr(mix.bxor(d, a), r32)
    c = mix.iadd(c, d)
    b = mix.rotr(mix.bxor(b, c), r24)
    a = mix.iadd(a, b)
    d = mix.rotr(mix.bxor(d, a), r16)
    c = mix.iadd(c, d)
    b = mix.rotr(mix.bxor(b, c), r63)
  }
  mix.return_([mix.bxor(mix.bxor(a, b), mix.bxor(c, d))])
  let mix_func = mix.get_function()
  optimize_with_level(mix_func, O2) |> ignore
  assert_false(mix_func.print().contains("bswap"))
  inspect(mix_func.verify(), content="()")
}
