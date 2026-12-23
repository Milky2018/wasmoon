///|
fn fold_pure_integer_binary(
  op : @milkir.IntBinaryOp,
  a : Int64,
  b : Int64,
  width : Int32,
) -> Int64? {
  let a = sign_extend_integer(a, width)
  let b = sign_extend_integer(b, width)
  let amount = normalized_shift(b, width)
  let mask = integer_mask(width).reinterpret_as_uint64()
  let unsigned = a.reinterpret_as_uint64() & mask
  let unsigned_b = b.reinterpret_as_uint64() & mask
  let result = match op {
    Add => a + b
    Sub => a - b
    Mul => a * b
    And => a & b
    Or => a | b
    Xor => a ^ b
    ShiftLeft => a << amount
    SignedShiftRight => a >> amount
    UnsignedShiftRight => (unsigned >> amount).reinterpret_as_int64()
    RotateLeft =>
      if amount == 0 {
        a
      } else {
        ((unsigned << amount) | (unsigned >> (width - amount))).reinterpret_as_int64()
      }
    RotateRight =>
      if amount == 0 {
        a
      } else {
        ((unsigned >> amount) | (unsigned << (width - amount))).reinterpret_as_int64()
      }
    SignedDiv =>
      if width == 32 {
        let a32 = a.to_int()
        let b32 = b.to_int()
        if b32 == 0 || (a32 == -2147483648 && b32 == -1) {
          return None
        }
        (a32 / b32).to_int64()
      } else {
        if b == 0L || (a == -9223372036854775808L && b == -1L) {
          return None
        }
        a / b
      }
    UnsignedDiv => {
      if unsigned_b == 0UL {
        return None
      }
      (unsigned / unsigned_b).reinterpret_as_int64()
    }
    SignedRem =>
      if width == 32 {
        let a32 = a.to_int()
        let b32 = b.to_int()
        if b32 == 0 {
          return None
        } else if b32 == -1 {
          0L
        } else {
          (a32 % b32).to_int64()
        }
      } else if b == 0L {
        return None
      } else if b == -1L {
        0L
      } else {
        a % b
      }
    UnsignedRem => {
      if unsigned_b == 0UL {
        return None
      }
      (unsigned % unsigned_b).reinterpret_as_int64()
    }
    UnsignedMulHigh | SignedMulHigh => return None
  }
  Some(sign_extend_integer(result, width))
}

///|
fn fold_integer_compare(
  cc : @milkir.IntCC,
  a : Int64,
  b : Int64,
  width : Int32,
) -> Int64 {
  let a = sign_extend_integer(a, width)
  let b = sign_extend_integer(b, width)
  let mask = integer_mask(width).reinterpret_as_uint64()
  let ua = a.reinterpret_as_uint64() & mask
  let ub = b.reinterpret_as_uint64() & mask
  let matched = match cc {
    Eq => a == b
    Ne => a != b
    Slt => a < b
    Sle => a <= b
    Sgt => a > b
    Sge => a >= b
    Ult => ua < ub
    Ule => ua <= ub
    Ugt => ua > ub
    Uge => ua >= ub
  }
  if matched {
    1L
  } else {
    0L
  }
}

///|
fn reverse_integer_bytes(a : UInt64, width : Int32) -> Int64 {
  let byte_count = width / 8
  let mut result = 0UL
  for i in 0..<byte_count {
    let byte = (a >> (i * 8)) & 0xFFUL
    result = result | (byte << ((byte_count - 1 - i) * 8))
  }
  sign_extend_integer(result.reinterpret_as_int64(), width)
}

///|
fn fold_integer_unary(
  op : @milkir.IntUnaryOp,
  a : Int64,
  width : Int32,
) -> Int64 {
  let a = a.reinterpret_as_uint64() &
    integer_mask(width).reinterpret_as_uint64()
  match op {
    Not =>
      sign_extend_integer(
        (a ^ integer_mask(width).reinterpret_as_uint64()).reinterpret_as_int64(),
        width,
      )
    CountLeadingZeros => (a.clz() - (64 - width)).to_int64()
    CountTrailingZeros => (if a == 0UL { width } else { a.ctz() }).to_int64()
    PopulationCount => a.popcnt().to_int64()
    ReverseBytes => reverse_integer_bytes(a, width)
  }
}

///|
/// Linear constant-folding pass sharing the exact integer and float rules of
/// the acyclic optimizer. Also records whether any `Scalar(Copy)` exists.
pub fn fold_linear_constants(
  func : @milkir.Function,
  has_copy : Ref[Bool],
) -> Bool {
  let known = FixedArray::make(func.next_value_id, false)
  let bits = FixedArray::make(func.next_value_id, 0UL)
  let mut changed = false
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      match inst.opcode {
        Scalar(Copy) => {
          has_copy.val = true
          continue
        }
        Scalar(IntConst(v)) => {
          if inst.first_result() is Some(r) && integer_width(r.ty) is Some(w) {
            known[r.id] = true
            bits[r.id] = sign_extend_integer(v, w).reinterpret_as_uint64()
          }
          continue
        }
        Scalar(FloatConst32(v)) => {
          if inst.first_result() is Some(r) {
            known[r.id] = true
            bits[r.id] = v.to_uint64()
          }
          continue
        }
        Scalar(FloatConst64(v)) => {
          if inst.first_result() is Some(r) {
            known[r.id] = true
            bits[r.id] = v
          }
          continue
        }
        _ => ()
      }
      guard inst.first_result() is Some(res) else { continue }
      let folded : (@milkir.Opcode, UInt64)? = match inst.opcode {
        Scalar(IntBinary(op)) =>
          if inst.operands is [a, b] &&
            known[a.id] &&
            known[b.id] &&
            integer_width(a.ty) is Some(w) &&
            fold_pure_integer_binary(
              op,
              bits[a.id].reinterpret_as_int64(),
              bits[b.id].reinterpret_as_int64(),
              w,
            )
            is Some(v) {
            Some((Scalar(IntConst(v)), v.reinterpret_as_uint64()))
          } else {
            None
          }
        Scalar(IntUnary(op)) =>
          if inst.operands is [a] &&
            known[a.id] &&
            integer_width(a.ty) is Some(w) {
            let v = fold_integer_unary(op, bits[a.id].reinterpret_as_int64(), w)
            Some((Scalar(IntConst(v)), v.reinterpret_as_uint64()))
          } else {
            None
          }
        Scalar(IntCompare(cc)) =>
          if inst.operands is [a, b] &&
            known[a.id] &&
            known[b.id] &&
            integer_width(a.ty) is Some(w) {
            let v = fold_integer_compare(
              cc,
              bits[a.id].reinterpret_as_int64(),
              bits[b.id].reinterpret_as_int64(),
              w,
            )
            Some((Scalar(IntConst(v)), v.reinterpret_as_uint64()))
          } else {
            None
          }
        Scalar(FloatBinary(op)) =>
          if inst.operands is [a, b] &&
            known[a.id] &&
            known[b.id] &&
            fold_float_binary_bits(op, bits[a.id], bits[b.id], a.ty) is Some(fb) {
            let op_const : @milkir.Opcode = if res.ty == F32 {
              Scalar(FloatConst32(fb.to_uint()))
            } else {
              Scalar(FloatConst64(fb))
            }
            Some((op_const, fb))
          } else {
            None
          }
        Scalar(FloatUnary(op)) =>
          if inst.operands is [a] &&
            known[a.id] &&
            fold_float_unary_bits(op, bits[a.id], a.ty) is Some(fb) {
            let op_const : @milkir.Opcode = if res.ty == F32 {
              Scalar(FloatConst32(fb.to_uint()))
            } else {
              Scalar(FloatConst64(fb))
            }
            Some((op_const, fb))
          } else {
            None
          }
        _ => None
      }
      if folded is Some((new_op, raw_bits)) {
        known[res.id] = true
        bits[res.id] = raw_bits
        inst.set_opcode(new_op)
        inst.operands.clear()
        changed = true
      }
    }
  }
  changed
}

///|
fn OptimizerSession::rewrite_integer_unary(
  self : OptimizerSession,
  inst : @milkir.Inst,
  op : @milkir.IntUnaryOp,
  prefix : Array[@milkir.Inst],
) -> Bool {
  guard inst.operands is [source] && integer_width(source.ty) is Some(width) else {
    return false
  }
  if self.int_constant(source) is Some(value) {
    return self.replace_with_constant(
      inst,
      fold_integer_unary(op, value, width),
    )
  }
  if op == ReverseBytes {
    if self.definition(source) is Some(inner) &&
      inner.opcode is Scalar(IntUnary(ReverseBytes)) &&
      inner.operands is [original] {
      return self.replace_with_alias(inst, original)
    }
    return false
  }
  if op != Not {
    return false
  }
  guard self.definition(source) is Some(inner) else { return false }
  if inner.opcode is Scalar(IntUnary(Not)) && inner.operands is [original] {
    return self.replace_with_alias(inst, original)
  }
  if inner.operands is [a, b] &&
    self.int_constant(b) is Some(c) &&
    (
      (inner.opcode is Scalar(IntBinary(Sub)) && c == 1L) ||
      (inner.opcode is Scalar(IntBinary(Add)) && c == -1L)
    ) {
    let marker = self.begin_candidates()
    if self.stage_pure_candidate(Scalar(IntConst(0L)), [], source.ty)
      is Some(zero) {
      self.commit_candidates(marker, prefix)
      return self.replace_binary(inst, Sub, zero, a)
    }
    self.discard_candidates(marker)
  }
  false
}
