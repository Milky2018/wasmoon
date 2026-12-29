///|
fn quiet_f32x4_nans(v : V128) -> V128 {
  let is_nan = @simd.f32x4_ne(v, v)
  let qbit = @simd.i32x4_splat(0x00400000U)
  @simd.v128_or_(v, @simd.v128_and_(is_nan, qbit))
}

///|
fn quiet_f64x2_nans(v : V128) -> V128 {
  let is_nan = @simd.f64x2_ne(v, v)
  let qbit = @simd.i64x2_splat(0x0008000000000000UL)
  @simd.v128_or_(v, @simd.v128_and_(is_nan, qbit))
}

///|
fn ExecContext::exec_v128_unop(
  self : ExecContext,
  op : (V128) -> V128,
) -> Unit raise {
  let a = self.stack.pop_v128()
  self.stack.push(V128(op(a)))
}

///|
fn ExecContext::exec_v128_binop(
  self : ExecContext,
  op : (V128, V128) -> V128,
) -> Unit raise {
  let b = self.stack.pop_v128()
  let a = self.stack.pop_v128()
  self.stack.push(V128(op(a, b)))
}

///|
fn ExecContext::exec_v128_ternop(
  self : ExecContext,
  op : (V128, V128, V128) -> V128,
) -> Unit raise {
  let c = self.stack.pop_v128()
  let b = self.stack.pop_v128()
  let a = self.stack.pop_v128()
  self.stack.push(V128(op(a, b, c)))
}

///|
fn ExecContext::exec_v128_shift(
  self : ExecContext,
  op : (V128, Int32) -> V128,
) -> Unit raise {
  let shift = self.stack.pop_i32()
  let a = self.stack.pop_v128()
  self.stack.push(V128(op(a, shift)))
}

///|
fn sign_i8(v : Int32) -> Int32 {
  if v >= 128 {
    v - 256
  } else {
    v
  }
}

///|

///|

///|

///|
fn sign_extend_i8(v : Int32) -> Int32 {
  if (v & 0x80) != 0 {
    v | 0xFFFFFF00
  } else {
    v & 0xFF
  }
}

///|
fn sign_extend_i16(v : Int32) -> Int32 {
  if (v & 0x8000) != 0 {
    v | 0xFFFF0000
  } else {
    v & 0xFFFF
  }
}

///|
/// Round with sign preservation (for -0.0)
fn f32_ceil_signed(a : Float) -> Float {
  if a.is_nan() {
    return Float::reinterpret_from_int(a.reinterpret_as_int() | 0x00400000)
  }
  let result = a.ceil()
  // If result is 0 but input was negative, preserve -0.0
  if result == 0.0 && a.reinterpret_as_uint() >= 0x80000000U {
    Float::reinterpret_from_uint(0x80000000U) // -0.0
  } else {
    result
  }
}

///|
fn f32_floor_signed(a : Float) -> Float {
  if a.is_nan() {
    return Float::reinterpret_from_int(a.reinterpret_as_int() | 0x00400000)
  }
  let result = a.floor()
  if result == 0.0 && a.reinterpret_as_uint() >= 0x80000000U {
    Float::reinterpret_from_uint(0x80000000U)
  } else {
    result
  }
}

///|
fn f32_trunc_signed(a : Float) -> Float {
  if a.is_nan() {
    return Float::reinterpret_from_int(a.reinterpret_as_int() | 0x00400000)
  }
  let result = a.trunc()
  if result == 0.0 && a.reinterpret_as_uint() >= 0x80000000U {
    Float::reinterpret_from_uint(0x80000000U)
  } else {
    result
  }
}

///|
fn f32_nearest_signed(a : Float) -> Float {
  if a.is_nan() {
    return Float::reinterpret_from_int(a.reinterpret_as_int() | 0x00400000)
  }
  // Values at this magnitude are already integral, including infinity.
  if a.abs() >= 8388608.0 {
    return a
  }
  // WebAssembly uses "round to nearest even" (banker's rounding)
  let d = a.to_double()
  let floor_val = d.floor()
  let ceil_val = d.ceil()
  let diff_floor = d - floor_val
  let diff_ceil = ceil_val - d
  let result : Float = if diff_floor < diff_ceil {
    Float::from_double(floor_val)
  } else if diff_floor > diff_ceil {
    Float::from_double(ceil_val)
  } else {
    // Exactly halfway - round to even
    let floor_int = floor_val.to_int()
    if floor_int % 2 == 0 {
      Float::from_double(floor_val)
    } else {
      Float::from_double(ceil_val)
    }
  }
  // Preserve -0.0 sign
  if result == 0.0 && a.reinterpret_as_uint() >= 0x80000000U {
    Float::reinterpret_from_uint(0x80000000U)
  } else {
    result
  }
}

///|
fn f64_ceil_signed(a : Double) -> Double {
  if a.is_nan() {
    return (a.reinterpret_as_int64() | 0x0008000000000000L).reinterpret_as_double()
  }
  let result = a.ceil()
  if result == 0.0 && a.reinterpret_as_uint64() >= 0x8000000000000000UL {
    0x8000000000000000UL.reinterpret_as_double() // -0.0
  } else {
    result
  }
}

///|
fn f64_floor_signed(a : Double) -> Double {
  if a.is_nan() {
    return (a.reinterpret_as_int64() | 0x0008000000000000L).reinterpret_as_double()
  }
  let result = a.floor()
  if result == 0.0 && a.reinterpret_as_uint64() >= 0x8000000000000000UL {
    0x8000000000000000UL.reinterpret_as_double()
  } else {
    result
  }
}

///|
fn f64_trunc_signed(a : Double) -> Double {
  if a.is_nan() {
    return (a.reinterpret_as_int64() | 0x0008000000000000L).reinterpret_as_double()
  }
  let result = a.trunc()
  if result == 0.0 && a.reinterpret_as_uint64() >= 0x8000000000000000UL {
    0x8000000000000000UL.reinterpret_as_double()
  } else {
    result
  }
}

///|
fn f64_nearest_signed(a : Double) -> Double {
  if a.is_nan() {
    return (a.reinterpret_as_int64() | 0x0008000000000000L).reinterpret_as_double()
  }
  // Values at this magnitude are already integral, including infinity.
  if a.abs() >= 4503599627370496.0 {
    return a
  }
  // WebAssembly uses "round to nearest even" (banker's rounding)
  let floor_val = a.floor()
  let ceil_val = a.ceil()
  let diff_floor = a - floor_val
  let diff_ceil = ceil_val - a
  let result = if diff_floor < diff_ceil {
    floor_val
  } else if diff_floor > diff_ceil {
    ceil_val
  } else {
    // Exactly halfway - round to even
    let floor_int = floor_val.to_int64()
    if floor_int % 2L == 0L {
      floor_val
    } else {
      ceil_val
    }
  }
  // Preserve -0.0 sign
  if result == 0.0 && a.reinterpret_as_uint64() >= 0x8000000000000000UL {
    0x8000000000000000UL.reinterpret_as_double()
  } else {
    result
  }
}
