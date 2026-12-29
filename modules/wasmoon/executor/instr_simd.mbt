///|
/// SIMD (V128) instruction execution for WebAssembly interpreter

///|
fn ExecContext::exec_simd(
  self : ExecContext,
  instr : @types.Instruction,
) -> Unit raise {
  match instr {
    V128Const(bytes) => self.stack.push(V128(@types.v128_from_bytes(bytes)))

    // Splat operations - broadcast scalar to all lanes
    I8x16Splat => {
      let v = self.stack.pop_i32()
      self.stack.push(V128(@simd.i8x16_splat(v.to_byte())))
    }
    I16x8Splat => {
      let v = self.stack.pop_i32()
      self.stack.push(V128(@simd.i16x8_splat(v.to_uint16())))
    }
    I32x4Splat => {
      let v = self.stack.pop_i32()
      self.stack.push(V128(@simd.i32x4_splat(v.reinterpret_as_uint())))
    }
    I64x2Splat => {
      let v = self.stack.pop_i64()
      self.stack.push(V128(@simd.i64x2_splat(v.reinterpret_as_uint64())))
    }
    F32x4Splat => {
      let f = self.stack.pop_f32()
      self.stack.push(V128(@simd.f32x4_splat(f)))
    }
    F64x2Splat => {
      let f = self.stack.pop_f64()
      self.stack.push(V128(@simd.f64x2_splat(f)))
    }

    // Extract lane operations
    I8x16ExtractLaneS(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I32(@simd.i8x16_extract_lane_s(v, lane).reinterpret_as_int()),
      )
    }
    I8x16ExtractLaneU(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I32(@simd.i8x16_extract_lane_u(v, lane).reinterpret_as_int()),
      )
    }
    I16x8ExtractLaneS(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I32(@simd.i16x8_extract_lane_s(v, lane).reinterpret_as_int()),
      )
    }
    I16x8ExtractLaneU(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I32(@simd.i16x8_extract_lane_u(v, lane).reinterpret_as_int()),
      )
    }
    I32x4ExtractLane(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I32(@simd.i32x4_extract_lane(v, lane).reinterpret_as_int()),
      )
    }
    I64x2ExtractLane(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(
        I64(@simd.i64x2_extract_lane(v, lane).reinterpret_as_int64()),
      )
    }
    F32x4ExtractLane(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(F32(@simd.f32x4_extract_lane(v, lane)))
    }
    F64x2ExtractLane(lane) => {
      let v = self.stack.pop_v128()
      self.stack.push(F64(@simd.f64x2_extract_lane(v, lane)))
    }

    // Replace lane operations
    I8x16ReplaceLane(lane) => {
      let val = self.stack.pop_i32()
      let v = self.stack.pop_v128()
      self.stack.push(
        V128(@simd.i8x16_replace_lane(v, val.reinterpret_as_uint(), lane)),
      )
    }
    I16x8ReplaceLane(lane) => {
      let val = self.stack.pop_i32()
      let v = self.stack.pop_v128()
      self.stack.push(
        V128(@simd.i16x8_replace_lane(v, val.reinterpret_as_uint(), lane)),
      )
    }
    I32x4ReplaceLane(lane) => {
      let val = self.stack.pop_i32()
      let v = self.stack.pop_v128()
      self.stack.push(
        V128(@simd.i32x4_replace_lane(v, val.reinterpret_as_uint(), lane)),
      )
    }
    I64x2ReplaceLane(lane) => {
      let val = self.stack.pop_i64()
      let v = self.stack.pop_v128()
      self.stack.push(
        V128(@simd.i64x2_replace_lane(v, val.reinterpret_as_uint64(), lane)),
      )
    }
    F32x4ReplaceLane(lane) => {
      let f = self.stack.pop_f32()
      let v = self.stack.pop_v128()
      self.stack.push(V128(@simd.f32x4_replace_lane(v, f, lane)))
    }
    F64x2ReplaceLane(lane) => {
      let f = self.stack.pop_f64()
      let v = self.stack.pop_v128()
      self.stack.push(V128(@simd.f64x2_replace_lane(v, f, lane)))
    }

    // Bitwise operations
    V128Not => self.exec_v128_unop(@simd.v128_not)
    V128And => self.exec_v128_binop(@simd.v128_and_)
    V128AndNot => self.exec_v128_binop(@simd.v128_andnot)
    V128Or => self.exec_v128_binop(@simd.v128_or_)
    V128Xor => self.exec_v128_binop(@simd.v128_xor)
    V128Bitselect => self.exec_v128_ternop(@simd.v128_bitselect)
    V128AnyTrue => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(if @simd.v128_any_true(v) { 1 } else { 0 }))
    }

    // i8x16 comparisons
    I8x16Eq => self.exec_v128_binop(@simd.i8x16_eq)
    I8x16Ne => self.exec_v128_binop(@simd.i8x16_ne)
    I8x16LtS => self.exec_v128_binop(@simd.i8x16_lt_s)
    I8x16LtU => self.exec_v128_binop(@simd.i8x16_lt_u)
    I8x16GtS => self.exec_v128_binop(@simd.i8x16_gt_s)
    I8x16GtU => self.exec_v128_binop(@simd.i8x16_gt_u)
    I8x16LeS => self.exec_v128_binop(@simd.i8x16_le_s)
    I8x16LeU => self.exec_v128_binop(@simd.i8x16_le_u)
    I8x16GeS => self.exec_v128_binop(@simd.i8x16_ge_s)
    I8x16GeU => self.exec_v128_binop(@simd.i8x16_ge_u)

    // i8x16 arithmetic
    I8x16Add => self.exec_v128_binop(@simd.i8x16_add)
    I8x16Sub => self.exec_v128_binop(@simd.i8x16_sub)
    I8x16AddSatS => self.exec_v128_binop(@simd.i8x16_add_sat_s)
    I8x16AddSatU => self.exec_v128_binop(@simd.i8x16_add_sat_u)
    I8x16SubSatS => self.exec_v128_binop(@simd.i8x16_sub_sat_s)
    I8x16SubSatU => self.exec_v128_binop(@simd.i8x16_sub_sat_u)
    I8x16MinS => self.exec_v128_binop(@simd.i8x16_min_s)
    I8x16MinU => self.exec_v128_binop(@simd.i8x16_min_u)
    I8x16MaxS => self.exec_v128_binop(@simd.i8x16_max_s)
    I8x16MaxU => self.exec_v128_binop(@simd.i8x16_max_u)
    I8x16AvgrU => self.exec_v128_binop(@simd.i8x16_avgr_u)
    I8x16Abs => self.exec_v128_unop(@simd.i8x16_abs)
    I8x16Neg => self.exec_v128_unop(@simd.i8x16_neg)
    I8x16Popcnt => self.exec_v128_unop(@simd.i8x16_popcnt)
    I8x16AllTrue => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(if @simd.i8x16_all_true(v) { 1 } else { 0 }))
    }
    I8x16Bitmask => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(@simd.i8x16_bitmask(v)))
    }
    I8x16Shl => self.exec_v128_shift(@simd.i8x16_shl)
    I8x16ShrS => self.exec_v128_shift(@simd.i8x16_shr_s)
    I8x16ShrU => self.exec_v128_shift(@simd.i8x16_shr_u)
    I8x16NarrowI16x8S => self.exec_v128_binop(@simd.i8x16_narrow_i16x8_s)
    I8x16NarrowI16x8U => self.exec_v128_binop(@simd.i8x16_narrow_i16x8_u)

    // i16x8 comparisons
    I16x8Eq => self.exec_v128_binop(@simd.i16x8_eq)
    I16x8Ne => self.exec_v128_binop(@simd.i16x8_ne)
    I16x8LtS => self.exec_v128_binop(@simd.i16x8_lt_s)
    I16x8LtU => self.exec_v128_binop(@simd.i16x8_lt_u)
    I16x8GtS => self.exec_v128_binop(@simd.i16x8_gt_s)
    I16x8GtU => self.exec_v128_binop(@simd.i16x8_gt_u)
    I16x8LeS => self.exec_v128_binop(@simd.i16x8_le_s)
    I16x8LeU => self.exec_v128_binop(@simd.i16x8_le_u)
    I16x8GeS => self.exec_v128_binop(@simd.i16x8_ge_s)
    I16x8GeU => self.exec_v128_binop(@simd.i16x8_ge_u)

    // i16x8 arithmetic
    I16x8Add => self.exec_v128_binop(@simd.i16x8_add)
    I16x8Sub => self.exec_v128_binop(@simd.i16x8_sub)
    I16x8Mul => self.exec_v128_binop(@simd.i16x8_mul)
    I16x8AddSatS => self.exec_v128_binop(@simd.i16x8_add_sat_s)
    I16x8AddSatU => self.exec_v128_binop(@simd.i16x8_add_sat_u)
    I16x8SubSatS => self.exec_v128_binop(@simd.i16x8_sub_sat_s)
    I16x8SubSatU => self.exec_v128_binop(@simd.i16x8_sub_sat_u)
    I16x8MinS => self.exec_v128_binop(@simd.i16x8_min_s)
    I16x8MinU => self.exec_v128_binop(@simd.i16x8_min_u)
    I16x8MaxS => self.exec_v128_binop(@simd.i16x8_max_s)
    I16x8MaxU => self.exec_v128_binop(@simd.i16x8_max_u)
    I16x8AvgrU => self.exec_v128_binop(@simd.i16x8_avgr_u)
    I16x8Abs => self.exec_v128_unop(@simd.i16x8_abs)
    I16x8Neg => self.exec_v128_unop(@simd.i16x8_neg)
    I16x8Q15MulrSatS => self.exec_v128_binop(@simd.i16x8_q15mulr_sat_s)
    I16x8AllTrue => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(if @simd.i16x8_all_true(v) { 1 } else { 0 }))
    }
    I16x8Bitmask => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(@simd.i16x8_bitmask(v)))
    }
    I16x8Shl => self.exec_v128_shift(@simd.i16x8_shl)
    I16x8ShrS => self.exec_v128_shift(@simd.i16x8_shr_s)
    I16x8ShrU => self.exec_v128_shift(@simd.i16x8_shr_u)
    I16x8NarrowI32x4S => self.exec_v128_binop(@simd.i16x8_narrow_i32x4_s)
    I16x8NarrowI32x4U => self.exec_v128_binop(@simd.i16x8_narrow_i32x4_u)
    I16x8ExtendLowI8x16S => self.exec_v128_unop(@simd.i16x8_extend_low_i8x16_s)
    I16x8ExtendHighI8x16S =>
      self.exec_v128_unop(@simd.i16x8_extend_high_i8x16_s)
    I16x8ExtendLowI8x16U => self.exec_v128_unop(@simd.i16x8_extend_low_i8x16_u)
    I16x8ExtendHighI8x16U =>
      self.exec_v128_unop(@simd.i16x8_extend_high_i8x16_u)
    I16x8ExtAddPairwiseI8x16S =>
      self.exec_v128_unop(@simd.i16x8_extadd_pairwise_i8x16_s)
    I16x8ExtAddPairwiseI8x16U =>
      self.exec_v128_unop(@simd.i16x8_extadd_pairwise_i8x16_u)
    I16x8ExtMulLowI8x16S => self.exec_v128_binop(@simd.i16x8_extmul_low_i8x16_s)
    I16x8ExtMulHighI8x16S =>
      self.exec_v128_binop(@simd.i16x8_extmul_high_i8x16_s)
    I16x8ExtMulLowI8x16U => self.exec_v128_binop(@simd.i16x8_extmul_low_i8x16_u)
    I16x8ExtMulHighI8x16U =>
      self.exec_v128_binop(@simd.i16x8_extmul_high_i8x16_u)

    // i32x4 comparisons
    I32x4Eq => self.exec_v128_binop(@simd.i32x4_eq)
    I32x4Ne => self.exec_v128_binop(@simd.i32x4_ne)
    I32x4LtS => self.exec_v128_binop(@simd.i32x4_lt_s)
    I32x4LtU => self.exec_v128_binop(@simd.i32x4_lt_u)
    I32x4GtS => self.exec_v128_binop(@simd.i32x4_gt_s)
    I32x4GtU => self.exec_v128_binop(@simd.i32x4_gt_u)
    I32x4LeS => self.exec_v128_binop(@simd.i32x4_le_s)
    I32x4LeU => self.exec_v128_binop(@simd.i32x4_le_u)
    I32x4GeS => self.exec_v128_binop(@simd.i32x4_ge_s)
    I32x4GeU => self.exec_v128_binop(@simd.i32x4_ge_u)

    // i32x4 arithmetic
    I32x4Add => self.exec_v128_binop(@simd.i32x4_add)
    I32x4Sub => self.exec_v128_binop(@simd.i32x4_sub)
    I32x4Mul => self.exec_v128_binop(@simd.i32x4_mul)
    I32x4MinS => self.exec_v128_binop(@simd.i32x4_min_s)
    I32x4MinU => self.exec_v128_binop(@simd.i32x4_min_u)
    I32x4MaxS => self.exec_v128_binop(@simd.i32x4_max_s)
    I32x4MaxU => self.exec_v128_binop(@simd.i32x4_max_u)
    I32x4Abs => self.exec_v128_unop(@simd.i32x4_abs)
    I32x4Neg => self.exec_v128_unop(@simd.i32x4_neg)
    I32x4AllTrue => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(if @simd.i32x4_all_true(v) { 1 } else { 0 }))
    }
    I32x4Bitmask => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(@simd.i32x4_bitmask(v)))
    }
    I32x4Shl => self.exec_v128_shift(@simd.i32x4_shl)
    I32x4ShrS => self.exec_v128_shift(@simd.i32x4_shr_s)
    I32x4ShrU => self.exec_v128_shift(@simd.i32x4_shr_u)
    I32x4ExtendLowI16x8S => self.exec_v128_unop(@simd.i32x4_extend_low_i16x8_s)
    I32x4ExtendHighI16x8S =>
      self.exec_v128_unop(@simd.i32x4_extend_high_i16x8_s)
    I32x4ExtendLowI16x8U => self.exec_v128_unop(@simd.i32x4_extend_low_i16x8_u)
    I32x4ExtendHighI16x8U =>
      self.exec_v128_unop(@simd.i32x4_extend_high_i16x8_u)
    I32x4ExtAddPairwiseI16x8S =>
      self.exec_v128_unop(@simd.i32x4_extadd_pairwise_i16x8_s)
    I32x4ExtAddPairwiseI16x8U =>
      self.exec_v128_unop(@simd.i32x4_extadd_pairwise_i16x8_u)
    I32x4ExtMulLowI16x8S => self.exec_v128_binop(@simd.i32x4_extmul_low_i16x8_s)
    I32x4ExtMulHighI16x8S =>
      self.exec_v128_binop(@simd.i32x4_extmul_high_i16x8_s)
    I32x4ExtMulLowI16x8U => self.exec_v128_binop(@simd.i32x4_extmul_low_i16x8_u)
    I32x4ExtMulHighI16x8U =>
      self.exec_v128_binop(@simd.i32x4_extmul_high_i16x8_u)
    I32x4DotI16x8S => self.exec_v128_binop(@simd.i32x4_dot_i16x8_s)

    // i64x2 comparisons
    I64x2Eq => self.exec_v128_binop(@simd.i64x2_eq)
    I64x2Ne => self.exec_v128_binop(@simd.i64x2_ne)
    I64x2LtS => self.exec_v128_binop(@simd.i64x2_lt_s)
    I64x2GtS => self.exec_v128_binop(@simd.i64x2_gt_s)
    I64x2LeS => self.exec_v128_binop(@simd.i64x2_le_s)
    I64x2GeS => self.exec_v128_binop(@simd.i64x2_ge_s)

    // i64x2 arithmetic
    I64x2Add => self.exec_v128_binop(@simd.i64x2_add)
    I64x2Sub => self.exec_v128_binop(@simd.i64x2_sub)
    I64x2Mul => self.exec_v128_binop(@simd.i64x2_mul)
    I64x2Abs => self.exec_v128_unop(@simd.i64x2_abs)
    I64x2Neg => self.exec_v128_unop(@simd.i64x2_neg)
    I64x2AllTrue => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(if @simd.i64x2_all_true(v) { 1 } else { 0 }))
    }
    I64x2Bitmask => {
      let v = self.stack.pop_v128()
      self.stack.push(I32(@simd.i64x2_bitmask(v)))
    }
    I64x2Shl => self.exec_v128_shift(@simd.i64x2_shl)
    I64x2ShrS => self.exec_v128_shift(@simd.i64x2_shr_s)
    I64x2ShrU => self.exec_v128_shift(@simd.i64x2_shr_u)
    I64x2ExtendLowI32x4S => self.exec_v128_unop(@simd.i64x2_extend_low_i32x4_s)
    I64x2ExtendHighI32x4S =>
      self.exec_v128_unop(@simd.i64x2_extend_high_i32x4_s)
    I64x2ExtendLowI32x4U => self.exec_v128_unop(@simd.i64x2_extend_low_i32x4_u)
    I64x2ExtendHighI32x4U =>
      self.exec_v128_unop(@simd.i64x2_extend_high_i32x4_u)
    I64x2ExtMulLowI32x4S => self.exec_v128_binop(@simd.i64x2_extmul_low_i32x4_s)
    I64x2ExtMulHighI32x4S =>
      self.exec_v128_binop(@simd.i64x2_extmul_high_i32x4_s)
    I64x2ExtMulLowI32x4U => self.exec_v128_binop(@simd.i64x2_extmul_low_i32x4_u)
    I64x2ExtMulHighI32x4U =>
      self.exec_v128_binop(@simd.i64x2_extmul_high_i32x4_u)

    // f32x4 comparisons
    F32x4Eq => self.exec_v128_binop(@simd.f32x4_eq)
    F32x4Ne => self.exec_v128_binop(@simd.f32x4_ne)
    F32x4Lt => self.exec_v128_binop(@simd.f32x4_lt)
    F32x4Gt => self.exec_v128_binop(@simd.f32x4_gt)
    F32x4Le => self.exec_v128_binop(@simd.f32x4_le)
    F32x4Ge => self.exec_v128_binop(@simd.f32x4_ge)

    // f32x4 arithmetic
    F32x4Add => self.exec_v128_binop(@simd.f32x4_add)
    F32x4Sub => self.exec_v128_binop(@simd.f32x4_sub)
    F32x4Mul => self.exec_v128_binop(@simd.f32x4_mul)
    F32x4Div => self.exec_v128_binop(@simd.f32x4_div)
    F32x4Min =>
      self.exec_v128_binop(fn(a, b) { quiet_f32x4_nans(@simd.f32x4_min(a, b)) })
    F32x4Max =>
      self.exec_v128_binop(fn(a, b) { quiet_f32x4_nans(@simd.f32x4_max(a, b)) })
    F32x4Pmin => self.exec_v128_binop(@simd.f32x4_pmin)
    F32x4Pmax => self.exec_v128_binop(@simd.f32x4_pmax)
    F32x4Abs => self.exec_v128_unop(@simd.f32x4_abs)
    F32x4Neg => self.exec_v128_unop(@simd.f32x4_neg)
    F32x4Sqrt => self.exec_v128_unop(@simd.f32x4_sqrt)
    F32x4Ceil =>
      self.exec_v128_unop(fn(a) { quiet_f32x4_nans(@simd.f32x4_ceil(a)) })
    F32x4Floor =>
      self.exec_v128_unop(fn(a) { quiet_f32x4_nans(@simd.f32x4_floor(a)) })
    F32x4Trunc =>
      self.exec_v128_unop(fn(a) { quiet_f32x4_nans(@simd.f32x4_trunc(a)) })
    F32x4Nearest =>
      self.exec_v128_unop(fn(a) { quiet_f32x4_nans(@simd.f32x4_nearest(a)) })

    // f64x2 comparisons
    F64x2Eq => self.exec_v128_binop(@simd.f64x2_eq)
    F64x2Ne => self.exec_v128_binop(@simd.f64x2_ne)
    F64x2Lt => self.exec_v128_binop(@simd.f64x2_lt)
    F64x2Gt => self.exec_v128_binop(@simd.f64x2_gt)
    F64x2Le => self.exec_v128_binop(@simd.f64x2_le)
    F64x2Ge => self.exec_v128_binop(@simd.f64x2_ge)

    // f64x2 arithmetic
    F64x2Add => self.exec_v128_binop(@simd.f64x2_add)
    F64x2Sub => self.exec_v128_binop(@simd.f64x2_sub)
    F64x2Mul => self.exec_v128_binop(@simd.f64x2_mul)
    F64x2Div => self.exec_v128_binop(@simd.f64x2_div)
    F64x2Min =>
      self.exec_v128_binop(fn(a, b) { quiet_f64x2_nans(@simd.f64x2_min(a, b)) })
    F64x2Max =>
      self.exec_v128_binop(fn(a, b) { quiet_f64x2_nans(@simd.f64x2_max(a, b)) })
    F64x2Pmin => self.exec_v128_binop(@simd.f64x2_pmin)
    F64x2Pmax => self.exec_v128_binop(@simd.f64x2_pmax)
    F64x2Abs => self.exec_v128_unop(@simd.f64x2_abs)
    F64x2Neg => self.exec_v128_unop(@simd.f64x2_neg)
    F64x2Sqrt => self.exec_v128_unop(@simd.f64x2_sqrt)
    F64x2Ceil =>
      self.exec_v128_unop(fn(a) { quiet_f64x2_nans(@simd.f64x2_ceil(a)) })
    F64x2Floor =>
      self.exec_v128_unop(fn(a) { quiet_f64x2_nans(@simd.f64x2_floor(a)) })
    F64x2Trunc =>
      self.exec_v128_unop(fn(a) { quiet_f64x2_nans(@simd.f64x2_trunc(a)) })
    F64x2Nearest =>
      self.exec_v128_unop(fn(a) { quiet_f64x2_nans(@simd.f64x2_nearest(a)) })

    // Conversions
    I32x4TruncSatF32x4S => self.exec_v128_unop(@simd.i32x4_trunc_sat_f32x4_s)
    I32x4TruncSatF32x4U => self.exec_v128_unop(@simd.i32x4_trunc_sat_f32x4_u)
    F32x4ConvertI32x4S => self.exec_v128_unop(@simd.f32x4_convert_i32x4_s)
    F32x4ConvertI32x4U => self.exec_v128_unop(@simd.f32x4_convert_i32x4_u)
    I32x4TruncSatF64x2SZero =>
      self.exec_v128_unop(@simd.i32x4_trunc_sat_f64x2_s_zero)
    I32x4TruncSatF64x2UZero =>
      self.exec_v128_unop(@simd.i32x4_trunc_sat_f64x2_u_zero)
    F64x2ConvertLowI32x4S =>
      self.exec_v128_unop(@simd.f64x2_convert_low_i32x4_s)
    F64x2ConvertLowI32x4U =>
      self.exec_v128_unop(@simd.f64x2_convert_low_i32x4_u)
    F32x4DemoteF64x2Zero => self.exec_v128_unop(@simd.f32x4_demote_f64x2_zero)
    F64x2PromoteLowF32x4 => self.exec_v128_unop(@simd.f64x2_promote_low_f32x4)

    // Shuffle and Swizzle
    I8x16Shuffle(lanes) => {
      let b = @types.v128_to_bytes(self.stack.pop_v128())
      let a = @types.v128_to_bytes(self.stack.pop_v128())
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<16 {
        let lane = lanes[i]
        if lane < 16 {
          buf.write_byte(a[lane])
        } else {
          buf.write_byte(b[lane - 16])
        }
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    I8x16Swizzle => self.exec_v128_binop(@simd.i8x16_swizzle)

    // Memory operations
    V128Load(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 16L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<16 {
        buf.write_byte(mem.load_byte_at(effective_addr + i.to_int64()))
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Store(memidx, _align, offset) => {
      let v = @types.v128_to_bytes(self.stack.pop_v128())
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 16L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      for i in 0..<16 {
        mem.store_byte_at(effective_addr + i.to_int64(), v[i])
      }
    }
    V128Load8Splat(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 1L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let b = mem.load_byte_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for _ in 0..<16 {
        buf.write_byte(b)
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load16Splat(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 2L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = mem.load_i32_16u_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for _ in 0..<8 {
        buf.write_byte(v.to_byte())
        buf.write_byte((v >> 8).to_byte())
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load32Splat(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 4L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = mem.load_i32_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for _ in 0..<4 {
        buf.write_int_le(v)
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load64Splat(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = mem.load_i64_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for _ in 0..<2 {
        buf.write_int64_le(v)
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load32Zero(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 4L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = mem.load_i32_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      buf.write_int_le(v)
      for _ in 0..<12 {
        buf.write_byte(b'\x00')
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load64Zero(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = mem.load_i64_at(effective_addr)
      let buf : @buffer.Buffer = Buffer(capacity=16)
      buf.write_int64_le(v)
      for _ in 0..<8 {
        buf.write_byte(b'\x00')
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load8x8S(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<8 {
        let b = mem.load_byte_at(effective_addr + i.to_int64())
        let v = sign_i8(b.to_int())
        buf.write_byte((v & 0xFF).to_byte())
        buf.write_byte(((v >> 8) & 0xFF).to_byte())
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load8x8U(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<8 {
        let b = mem.load_byte_at(effective_addr + i.to_int64())
        buf.write_byte(b)
        buf.write_byte(b'\x00')
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load16x4S(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<4 {
        let h = mem.load_i32_16s_at(effective_addr + i.to_int64() * 2L)
        buf.write_int_le(h)
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load16x4U(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<4 {
        let h = mem.load_i32_16u_at(effective_addr + i.to_int64() * 2L)
        buf.write_int_le(h)
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load32x2S(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<2 {
        let w = mem.load_i32_at(effective_addr + i.to_int64() * 4L)
        buf.write_int64_le(w.to_int64())
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load32x2U(memidx, _align, offset) => {
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let buf : @buffer.Buffer = Buffer(capacity=16)
      for i in 0..<2 {
        let w = mem.load_i32_at(effective_addr + i.to_int64() * 4L)
        buf.write_int64_le(w.reinterpret_as_uint().to_int64())
      }
      self.stack.push(V128(@types.v128_from_bytes(buf.contents())))
    }
    V128Load8Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 1L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let b = mem.load_byte_at(effective_addr)
      self.stack.push(V128(@simd.i8x16_replace_lane(v128, b.to_uint(), lane)))
    }
    V128Load16Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 2L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let h = mem.load_i32_16u_at(effective_addr)
      self.stack.push(
        V128(@simd.i16x8_replace_lane(v128, h.reinterpret_as_uint(), lane)),
      )
    }
    V128Load32Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 4L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let w = mem.load_i32_at(effective_addr)
      self.stack.push(
        V128(@simd.i32x4_replace_lane(v128, w.reinterpret_as_uint(), lane)),
      )
    }
    V128Load64Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let d = mem.load_i64_at(effective_addr)
      self.stack.push(
        V128(@simd.i64x2_replace_lane(v128, d.reinterpret_as_uint64(), lane)),
      )
    }
    V128Store8Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 1L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      mem.store_byte_at(
        effective_addr,
        @simd.i8x16_extract_lane_u(v128, lane).to_byte(),
      )
    }
    V128Store16Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 2L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = @simd.i16x8_extract_lane_u(v128, lane).reinterpret_as_int()
      mem.store_i32_16_at(effective_addr, v)
    }
    V128Store32Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 4L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = @simd.i32x4_extract_lane(v128, lane).reinterpret_as_int()
      mem.store_i32_at(effective_addr, v)
    }
    V128Store64Lane(memidx, _align, offset, lane) => {
      let v128 = self.stack.pop_v128()
      let mem_addr = self.instance.mem_addrs[memidx]
      let mem = self.store.get_mem(mem_addr)
      let base_addr = self.pop_mem_addr(mem)
      let effective_addr = compute_effective_addr(
        base_addr,
        offset,
        mem.is_memory64(),
      )
      if is_mem_oob(effective_addr, 8L, mem) {
        raise @runtime.RuntimeError::OutOfBoundsMemoryAccess
      }
      let v = @simd.i64x2_extract_lane(v128, lane).reinterpret_as_int64()
      mem.store_i64_at(effective_addr, v)
    }

    // =========================================
    // Relaxed SIMD instructions
    // =========================================

    I8x16RelaxedSwizzle => self.exec_v128_binop(@simd.i8x16_relaxed_swizzle)
    I32x4RelaxedTruncF32x4S =>
      self.exec_v128_unop(@simd.i32x4_relaxed_trunc_f32x4_s)
    I32x4RelaxedTruncF32x4U =>
      self.exec_v128_unop(@simd.i32x4_relaxed_trunc_f32x4_u)
    I32x4RelaxedTruncF64x2SZero =>
      self.exec_v128_unop(@simd.i32x4_relaxed_trunc_f64x2_s_zero)
    I32x4RelaxedTruncF64x2UZero =>
      self.exec_v128_unop(@simd.i32x4_relaxed_trunc_f64x2_u_zero)
    F32x4RelaxedMadd => self.exec_v128_ternop(@simd.f32x4_relaxed_madd)
    F32x4RelaxedNmadd => self.exec_v128_ternop(@simd.f32x4_relaxed_nmadd)
    F64x2RelaxedMadd => self.exec_v128_ternop(@simd.f64x2_relaxed_madd)
    F64x2RelaxedNmadd => self.exec_v128_ternop(@simd.f64x2_relaxed_nmadd)
    I8x16RelaxedLaneselect =>
      self.exec_v128_ternop(@simd.i8x16_relaxed_laneselect)
    I16x8RelaxedLaneselect =>
      self.exec_v128_ternop(@simd.i16x8_relaxed_laneselect)
    I32x4RelaxedLaneselect =>
      self.exec_v128_ternop(@simd.i32x4_relaxed_laneselect)
    I64x2RelaxedLaneselect =>
      self.exec_v128_ternop(@simd.i64x2_relaxed_laneselect)
    F32x4RelaxedMin => self.exec_v128_binop(@simd.f32x4_relaxed_min)
    F32x4RelaxedMax => self.exec_v128_binop(@simd.f32x4_relaxed_max)
    F64x2RelaxedMin => self.exec_v128_binop(@simd.f64x2_relaxed_min)
    F64x2RelaxedMax => self.exec_v128_binop(@simd.f64x2_relaxed_max)
    I16x8RelaxedQ15mulrS => self.exec_v128_binop(@simd.i16x8_relaxed_q15mulr_s)
    I16x8RelaxedDotI8x16I7x16S =>
      self.exec_v128_binop(@simd.i16x8_relaxed_dot_i8x16_i7x16_s)
    I32x4RelaxedDotI8x16I7x16AddS =>
      self.exec_v128_ternop(@simd.i32x4_relaxed_dot_i8x16_i7x16_add_s)

    // All remaining instructions handled
    _ => abort("SIMD instruction not yet implemented: \{instr}")
  }
}
