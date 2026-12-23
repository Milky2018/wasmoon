// Bit-preserving float simplification. Arithmetic NaNs stay at runtime;
// sign operations work on bits and never quiet a signaling NaN.

///|
fn OptimizerSession::float_bits(
  self : OptimizerSession,
  value : @milkir.Value,
) -> UInt64? {
  match self.definition(value) {
    Some({ opcode: Scalar(FloatConst32(bits)), .. }) => Some(bits.to_uint64())
    Some({ opcode: Scalar(FloatConst64(bits)), .. }) => Some(bits)
    _ => None
  }
}

///|
fn OptimizerSession::replace_float_bits(
  _self : OptimizerSession,
  inst : @milkir.Inst,
  ty : @milkir.Type,
  bits : UInt64,
) -> Bool {
  inst.set_opcode(
    if ty == F32 {
      Scalar(FloatConst32(bits.to_uint()))
    } else {
      Scalar(FloatConst64(bits))
    },
  )
  inst.operands.clear()
  true
}

///|
fn nearest_even_float(value : Double) -> Double {
  if value.is_inf() || value == 0.0 || value.abs() >= 4503599627370496.0 {
    return value
  }
  let lower = value.floor()
  let fraction = value - lower
  let rounded = if fraction < 0.5 {
    lower
  } else if fraction > 0.5 {
    lower + 1.0
  } else if (lower.to_int64() & 1L) == 0L {
    lower
  } else {
    lower + 1.0
  }
  if rounded == 0.0 && value < 0.0 {
    -0.0
  } else {
    rounded
  }
}

///|
fn fold_float_unary_bits(
  op : @milkir.FloatUnaryOp,
  bits : UInt64,
  ty : @milkir.Type,
) -> UInt64? {
  let sign = if ty == F32 { 0x80000000UL } else { 0x8000000000000000UL }
  if op == Neg {
    return Some(bits ^ sign)
  }
  if op == Abs {
    return Some(bits & (sign - 1UL))
  }
  let value = if ty == F32 {
    Float::reinterpret_from_uint(bits.to_uint()).to_double()
  } else {
    bits.reinterpret_as_double()
  }
  if value.is_nan() {
    return None
  }
  let result = match op {
    Sqrt => value.sqrt()
    Ceil => value.ceil()
    Floor => value.floor()
    Trunc => value.trunc()
    Nearest => nearest_even_float(value)
    _ => return None
  }
  if result.is_nan() {
    return None
  }
  Some(
    if ty == F32 {
      Float::from_double(result).reinterpret_as_uint().to_uint64()
    } else {
      result.reinterpret_as_uint64()
    },
  )
}

///|
fn fold_float_binary_bits(
  op : @milkir.FloatBinaryOp,
  abits : UInt64,
  bbits : UInt64,
  ty : @milkir.Type,
) -> UInt64? {
  match op {
    Add | Sub | Mul | Div =>
      if ty == F32 {
        let va = Float::reinterpret_from_uint(abits.to_uint())
        let vb = Float::reinterpret_from_uint(bbits.to_uint())
        let value = match op {
          Add => va + vb
          Sub => va - vb
          Mul => va * vb
          Div => va / vb
          _ => return None
        }
        if value.is_nan() {
          None
        } else {
          Some(value.reinterpret_as_uint().to_uint64())
        }
      } else {
        let va = abits.reinterpret_as_double()
        let vb = bbits.reinterpret_as_double()
        let value = match op {
          Add => va + vb
          Sub => va - vb
          Mul => va * vb
          Div => va / vb
          _ => return None
        }
        if value.is_nan() {
          None
        } else {
          Some(value.reinterpret_as_uint64())
        }
      }
    Min | Max => {
      let av = if ty == F32 {
        Float::reinterpret_from_uint(abits.to_uint()).to_double()
      } else {
        abits.reinterpret_as_double()
      }
      let bv = if ty == F32 {
        Float::reinterpret_from_uint(bbits.to_uint()).to_double()
      } else {
        bbits.reinterpret_as_double()
      }
      if av.is_nan() || bv.is_nan() {
        return None
      }
      let bits = if av == 0.0 && bv == 0.0 {
        if op == Min {
          abits | bbits
        } else {
          abits & bbits
        }
      } else if (if op == Min { av < bv } else { av > bv }) {
        abits
      } else {
        bbits
      }
      Some(bits)
    }
  }
}

///|
fn OptimizerSession::rewrite_float_unary(
  self : OptimizerSession,
  inst : @milkir.Inst,
  op : @milkir.FloatUnaryOp,
) -> Bool {
  guard inst.operands is [source] else { return false }
  if self.float_bits(source) is Some(bits) {
    return match fold_float_unary_bits(op, bits, source.ty) {
      Some(result_bits) => self.replace_float_bits(inst, source.ty, result_bits)
      None => false
    }
  }
  guard self.definition(source) is Some(inner) &&
    inner.opcode is Scalar(FloatUnary(inner_op)) &&
    inner.operands is [original] else {
    return false
  }
  match (op, inner_op) {
    (Neg, Neg) => self.replace_with_alias(inst, original)
    (Abs, Abs) => self.replace_with_alias(inst, source)
    (Abs, Neg) => {
      inst.operands[0] = original
      true
    }
    _ => false
  }
}

///|
fn OptimizerSession::rewrite_float_binary(
  self : OptimizerSession,
  inst : @milkir.Inst,
  op : @milkir.FloatBinaryOp,
) -> Bool {
  guard inst.operands is [a, b] &&
    self.float_bits(a) is Some(abits) &&
    self.float_bits(b) is Some(bbits) &&
    fold_float_binary_bits(op, abits, bbits, a.ty) is Some(bits) else {
    return false
  }
  self.replace_float_bits(inst, a.ty, bits)
}
