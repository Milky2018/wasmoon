///|
/// Encode a physical vector operation without creating a function or allocating
/// virtual registers. Inputs use vectors 0..2 or integer register 0. Results
/// use vector 3 or integer register 0. Target scratch registers must be free.
pub fn vector_encoder(
  code : Array[Byte],
) -> (@lowering.VectorOp) -> Unit raise Error {
  let buffer = CodeBuffer(code~)
  let a = @vcode.PhysicalReg(0, FpVector)
  let b = @vcode.PhysicalReg(1, FpVector)
  let c = @vcode.PhysicalReg(2, FpVector)
  let dst = @vcode.PhysicalReg(3, FpVector)
  let gpr = @vcode.PhysicalReg(0, Int)
  fn(op) raise {
    match op {
      Splat(lane) =>
        emit_vector_splat(
          buffer,
          lane,
          if lane.is_integer() {
            gpr
          } else {
            a
          },
          dst,
        )
      ExtractLane(lane, i, ext) =>
        emit_vector_extract_lane(
          buffer,
          lane,
          i,
          ext,
          a,
          if lane.is_integer() {
            gpr
          } else {
            dst
          },
        )
      ReplaceLane(lane, i) => {
        emit_move(buffer, V128, dst, a)
        emit_vector_replace_lane(
          buffer,
          lane,
          i,
          if lane.is_integer() {
            gpr
          } else {
            b
          },
          dst,
        )
      }
      Shuffle(mask) => emit_vector_shuffle(buffer, mask, a, b, dst)
      Swizzle => emit_vector_table_lookup(buffer, a, b, dst)
      Predicate(test_) => emit_vector_predicate(buffer, test_, a, gpr)
      Bitwise(kind) => emit_vector_bitwise(buffer, kind, a, b, c, dst)
      IntUnary(lane, kind) => emit_vector_int_unary(buffer, lane, kind, a, dst)
      IntBinary(lane, kind) =>
        emit_vector_int_binary(buffer, lane, kind, a, b, dst)
      IntCompare(lane, kind) =>
        emit_vector_int_compare(buffer, lane, kind, a, b, dst)
      IntShift(lane, kind) =>
        emit_vector_int_shift(buffer, lane, kind, a, gpr, dst)
      FloatUnary(lane, kind) =>
        emit_vector_float_unary(buffer, lane, kind, a, dst)
      FloatBinary(lane, kind) =>
        emit_vector_float_binary(buffer, lane, kind, a, b, dst)
      FloatCompare(lane, kind) =>
        emit_vector_float_compare(buffer, lane, kind, a, b, dst)
      FloatTernary(lane, kind) => {
        // Relaxed multiply-add permits two roundings on CPUs without FMA.
        emit_vector_float_binary(buffer, lane, Mul, a, b, dst)
        match kind {
          FusedMultiplyAdd =>
            emit_vector_float_binary(buffer, lane, Add, c, dst, dst)
          FusedNegatedMultiplyAdd =>
            emit_vector_float_binary(buffer, lane, Sub, c, dst, dst)
          _ => raise X64EmitError::InvalidVectorInstruction
        }
      }
      Convert(ExtendLow(lane, s)) =>
        emit_vector_extension(buffer, lane, false, s, a, dst)
      Convert(ExtendHigh(lane, s)) =>
        emit_vector_extension(buffer, lane, true, s, a, dst)
      Convert(Narrow(lane, s)) => emit_vector_narrow(buffer, lane, s, a, b, dst)
      Convert(kind) => {
        guard @vcode.select_vector_conversion(kind) is Some(conv) else {
          raise X64EmitError::InvalidVectorInstruction
        }
        emit_vector_conversion(buffer, conv, a, dst)
      }
      Relaxed(Dot8To16Signed) =>
        emit_vector_relaxed_dot8_to16(buffer, a, b, dst)
      Relaxed(Dot8To32AddSigned) => {
        let tmp = @vcode.PhysicalReg(4, FpVector)
        emit_vector_relaxed_dot8_to16(buffer, a, b, tmp)
        emit_vector_int_unary(
          buffer,
          I32x4,
          ExtendAddPairwise(Signed),
          tmp,
          dst,
        )
        emit_vector_int_binary(buffer, I32x4, Add, dst, c, dst)
      }
      _ => raise X64EmitError::InvalidVectorInstruction
    }
  }
}
