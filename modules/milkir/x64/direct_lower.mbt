///|
/// Reusable lowering views for the common unconstrained VCode path. Checked
/// VCode construction consumes these arrays synchronously and stores normalized
/// operands, so the buffers can be cleared after every selected instruction.
priv struct DirectLoweringScratch {
  inputs : Array[@vcode.Input]
  outputs : Array[@vcode.Output]
  zero_extended_ids : Array[Bool]
  mut last_result_zero_extended : Bool
}

///|
fn DirectLoweringScratch::DirectLoweringScratch() -> DirectLoweringScratch {
  {
    inputs: [],
    outputs: [],
    zero_extended_ids: [],
    last_result_zero_extended: false,
  }
}

///|
fn DirectLoweringScratch::mark_zero_extended_id(
  self : DirectLoweringScratch,
  id : Int32,
) -> Unit {
  if id < 0 {
    return
  }
  while self.zero_extended_ids.length() <= id {
    self.zero_extended_ids.push(false)
  }
  self.zero_extended_ids[id] = true
}

///|
fn DirectLoweringScratch::is_operand_zero_extended(
  self : DirectLoweringScratch,
  operand_ids : ArrayView[Int32],
  index : Int32,
) -> Bool {
  if index < 0 || index >= operand_ids.length() {
    return false
  }
  let id = operand_ids[index]
  id >= 0 && id < self.zero_extended_ids.length() && self.zero_extended_ids[id]
}

///|
fn DirectLoweringScratch::any_inputs(
  self : DirectLoweringScratch,
  values : Array[@vcode.Value],
) -> Array[@vcode.Input] {
  self.inputs.clear()
  for value in values {
    self.inputs.push(@vcode.Input::any(value))
  }
  self.inputs
}

///|
fn DirectLoweringScratch::any_outputs(
  self : DirectLoweringScratch,
  types : Array[@native.ValueType],
) -> Array[@vcode.Output] {
  self.outputs.clear()
  for ty in types {
    self.outputs.push(@vcode.Output::any(ty))
  }
  self.outputs
}

///|
fn lower_direct_operation(
  context : LoweringContext,
  features : X64Features,
  builder : @vcode.CheckedBuilder[X64Inst],
  block : @vcode.Block,
  block_index : Int32,
  instruction_index : Int32,
  operation : @lowering.Operation,
  operands : Array[@vcode.Value],
  operand_ids : ArrayView[Int32],
  operand_types : Array[@native.ValueType],
  result_types : Array[@native.ValueType],
  roots : Array[@vcode.Value],
  source_location : @native.SourceLocation?,
  stack_map : @native.StackMapMetadata?,
  stack_object : (@native.StackObject) -> X64StackObject,
  scratch : DirectLoweringScratch,
  preserve_live_for~ : @native.ExternalSymbol? = None,
) -> ArrayView[@vcode.Value] raise X64LowerError {
  scratch.last_result_zero_extended = false
  let site = @vcode.DirectOperationSource(
    source_location,
    stack_map,
    roots,
    operation.semantics(),
  )
  if operation is StoreRepeated64(offset, count, bits) {
    append_body(
      builder,
      block,
      StoreRepeated64(offset, count, bits),
      [@vcode.Input::any(operands[0]).with_timing(Late)],
      [
        @vcode.Output::any(Ptr64).with_timing(Early),
        @vcode.Output::any(I64).with_timing(Early),
        @vcode.Output::any(I64).with_timing(Early),
      ],
      site.metadata(),
    )
    |> ignore
    return []
  }
  if operation is IntAddShiftedLeftImmediate(amount, disp) {
    guard optional_gpr_width(result_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    if amount >= 1 && amount <= 3 && disp != 0 {
      let inst = IntAddShiftedLeftImmediate(width, amount, disp)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let bit_width = if width == W32 { 32 } else { 64 }
    let sum_meta = if disp == 0 {
      site.metadata()
    } else {
      @vcode.InstructionMetadata::empty()
    }
    let (sum_inst, sum_values) = if amount == 0 {
      let inst = IntBinary(width, Add)
      (
        inst,
        append_body(
          builder,
          block,
          inst,
          [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
          scratch.any_outputs(result_types),
          sum_meta,
        ),
      )
    } else if amount >= 1 && amount <= 3 {
      let inst = IntAddShiftedLeft(width, amount)
      (
        inst,
        append_body(
          builder,
          block,
          inst,
          [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
          scratch.any_outputs(result_types),
          sum_meta,
        ),
      )
    } else {
      let shifted = if amount > 0 && amount < bit_width {
        append_body(
          builder,
          block,
          IntShiftImmediate(width, Lsl, amount),
          [@vcode.Input::any(operands[1])],
          scratch.any_outputs(result_types),
          @vcode.InstructionMetadata::empty(),
        )[0]
      } else {
        let constant = append_body(
            builder,
            block,
            LoadConstant(width, amount.to_uint64()),
            [],
            [@vcode.Output::any(result_types[0])],
            @vcode.InstructionMetadata::empty(),
          )[0]
        append_body(
          builder,
          block,
          IntBinary(width, Lsl),
          [@vcode.Input::any(operands[1]), @vcode.Input::any(constant)],
          scratch.any_outputs(result_types),
          @vcode.InstructionMetadata::empty(),
        )[0]
      }
      let inst = IntBinary(width, Add)
      (
        inst,
        append_body(
          builder,
          block,
          inst,
          [@vcode.Input::any(operands[0]), @vcode.Input::any(shifted)],
          scratch.any_outputs(result_types),
          sum_meta,
        ),
      )
    }
    if disp == 0 {
      scratch.last_result_zero_extended = sum_inst.produces_zero_extended_i32()
      return sum_values
    }
    let disp_bits = if width == W32 {
      disp.reinterpret_as_uint().to_uint64()
    } else {
      disp.to_int64().reinterpret_as_uint64()
    }
    let add_imm = IntBinaryImmediate(width, Add, disp_bits)
    scratch.last_result_zero_extended = add_imm.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      add_imm,
      [@vcode.Input::any(sum_values[0])],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is (IntAddShiftedLeft(amount) | IntAddShiftedRight(amount)) {
    guard optional_gpr_width(result_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let bit_width = if width == W32 { 32 } else { 64 }
    if amount == 0 {
      let inst = IntBinary(width, Add)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    if operation is IntAddShiftedLeft(_) && amount >= 1 && amount <= 3 {
      let inst = IntAddShiftedLeft(width, amount)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let shift_op = if operation is IntAddShiftedRight(_) { Lsr } else { Lsl }
    let shifted = if amount > 0 && amount < bit_width {
      append_body(
        builder,
        block,
        IntShiftImmediate(width, shift_op, amount),
        [@vcode.Input::any(operands[1])],
        scratch.any_outputs(result_types),
        @vcode.InstructionMetadata::empty(),
      )[0]
    } else {
      let constant = append_body(
          builder,
          block,
          LoadConstant(width, amount.to_uint64()),
          [],
          [@vcode.Output::any(result_types[0])],
          @vcode.InstructionMetadata::empty(),
        )[0]
      append_body(
        builder,
        block,
        IntBinary(width, shift_op),
        [@vcode.Input::any(operands[1]), @vcode.Input::any(constant)],
        scratch.any_outputs(result_types),
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    let inst = IntBinary(width, Add)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [@vcode.Input::any(operands[0]), @vcode.Input::any(shifted)],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is IntShiftImmediate(binary, amount) {
    guard optional_gpr_width(result_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let selected = match lower_binary(binary) {
      Some(selected) => selected
      None =>
        raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let inst = IntShiftImmediate(width, selected, amount)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [@vcode.Input::any(operands[0])],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is IntCompareImmediate(comparison, bits) {
    if operand_types.get(0) is Some(Ptr64 | GcRef64 as ref_ty) {
      guard comparison is (Equal | NotEqual) && bits == 0UL else {
        raise UnsupportedOperation(block_index~, instruction_index~, operation~)
      }
      let inst = ReferenceCompareSetImmediate(
        ref_ty,
        @vcode.select_condition(comparison),
      )
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    guard optional_gpr_width(operand_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
    let condition = @vcode.select_condition(comparison)
    if valid_int_compare_immediate(width, bits) {
      let inst = CompareSetImmediate(width, condition, bits)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let constant = append_body(
        builder,
        block,
        LoadConstant(width, bits),
        [],
        [@vcode.Output::any(operand_types[0])],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let inst = CompareSet(width, condition)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [@vcode.Input::any(operands[0]), @vcode.Input::any(constant)],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is IntCompareSelectImmediate(comparison, bits) {
    guard operand_types.get(0) is Some(input_ty) &&
      result_types.get(0) is Some(output_ty) &&
      output_ty is (I32 | I64 | Ptr64 | GcRef64) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let condition = @vcode.select_condition(comparison)
    if input_ty is (Ptr64 | GcRef64) {
      guard comparison is (Equal | NotEqual) && bits == 0UL else {
        raise UnsupportedOperation(block_index~, instruction_index~, operation~)
      }
      let inst = CompareSelectImmediate(input_ty, output_ty, condition, 0UL)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        scratch.any_inputs(operands),
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    guard gpr_width(input_ty) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
    if valid_int_compare_immediate(width, bits) {
      let inst = CompareSelectImmediate(input_ty, output_ty, condition, bits)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        scratch.any_inputs(operands),
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let constant = append_body(
        builder,
        block,
        LoadConstant(width, bits),
        [],
        [@vcode.Output::any(input_ty)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let inst = CompareSelect(input_ty, output_ty, condition)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [
        @vcode.Input::any(operands[0]),
        @vcode.Input::any(constant),
        @vcode.Input::any(operands[1]),
        @vcode.Input::any(operands[2]),
      ],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is IntBitTestSelectImmediate(nonzero, bits) {
    guard operand_types.get(0) is Some(I32 | I64 as input_ty) &&
      gpr_width(input_ty) is Some(width) &&
      result_types.get(0) is Some(output_ty) &&
      output_ty is (I32 | I64 | Ptr64 | GcRef64) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let condition : X64Condition = if nonzero { Ne } else { Eq }
    let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
    if valid_bit_test_immediate(width, bits) {
      let inst = TestSelectImmediate(input_ty, output_ty, condition, bits)
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        scratch.any_inputs(operands),
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let constant = append_body(
        builder,
        block,
        LoadConstant(width, bits),
        [],
        [@vcode.Output::any(input_ty)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let inst = TestSelect(input_ty, output_ty, condition)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [
        @vcode.Input::any(operands[0]),
        @vcode.Input::any(constant),
        @vcode.Input::any(operands[1]),
        @vcode.Input::any(operands[2]),
      ],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is IntBinaryImmediate(binary, bits) {
    guard optional_gpr_width(result_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
    let negated_bits = if width == W32 {
      (0UL - bits) & 0xFFFFFFFFUL
    } else {
      0UL - bits
    }
    let immediate_inst : X64Inst? = match binary {
      UnsignedRem if bits > 1UL && (bits & (bits - 1UL)) == 0UL =>
        if valid_int_binary_immediate(width, And, bits - 1UL) {
          Some(IntBinaryImmediate(width, And, bits - 1UL))
        } else {
          None
        }
      Mul if bits > 0UL && (bits & (bits - 1UL)) == 0UL =>
        Some(IntShiftImmediate(width, Lsl, bits.ctz()))
      _ =>
        match lower_binary(binary) {
          Some(lowered) if valid_int_binary_immediate(width, lowered, bits) =>
            Some(IntBinaryImmediate(width, lowered, bits))
          Some(Add) if valid_int_binary_immediate(width, Sub, negated_bits) =>
            Some(IntBinaryImmediate(width, Sub, negated_bits))
          Some(Sub) if valid_int_binary_immediate(width, Add, negated_bits) =>
            Some(IntBinaryImmediate(width, Add, negated_bits))
          _ => None
        }
    }
    if immediate_inst is Some(inst) {
      scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        inst,
        [@vcode.Input::any(operands[0])],
        scratch.any_outputs(result_types),
        site.metadata(),
      )
    }
    let (selected, selected_bits) = match binary {
      UnsignedRem if bits > 1UL && (bits & (bits - 1UL)) == 0UL =>
        (And, bits - 1UL)
      Sub => (Add, negated_bits)
      _ =>
        match lower_binary(binary) {
          Some(selected) => (selected, bits)
          None =>
            raise UnsupportedOperation(
              block_index~,
              instruction_index~,
              operation~,
            )
        }
    }
    let constant = append_body(
        builder,
        block,
        LoadConstant(width, selected_bits),
        [],
        [@vcode.Output::any(result_types[0])],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let inst = IntBinary(width, selected)
    scratch.last_result_zero_extended = inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      inst,
      [@vcode.Input::any(operands[0]), @vcode.Input::any(constant)],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  if operation is Call(call) {
    return lower_call(
      context,
      builder,
      block,
      call,
      operands,
      result_types,
      site.metadata(),
      preserve_live_for~,
    )
  }

  if operation is IntBinary(binary) &&
    binary is (SignedDiv | UnsignedDiv | SignedRem | UnsignedRem) {
    guard optional_gpr_width(result_types.get(0)) is Some(width) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    append_body(
      builder,
      block,
      TrapIfZero(width),
      [@vcode.Input::any(operands[1])],
      [],
      site.metadata(trap=IntegerDivisionByZero),
    )
    |> ignore
    if binary == SignedDiv {
      append_body(
        builder,
        block,
        TrapIfSignedDivOverflow(width),
        scratch.any_inputs(operands),
        [],
        site.metadata(trap=IntegerOverflow),
      )
      |> ignore
    }
    let selected = match binary {
      SignedDiv => IntBinary(width, Sdiv)
      UnsignedDiv => IntBinary(width, Udiv)
      SignedRem => IntRemainder(width, Signed)
      UnsignedRem => IntRemainder(width, Unsigned)
      _ => abort("matched checked integer arithmetic above")
    }
    let accumulator = @vcode.PhysicalReg(0, Int)
    let high = @vcode.PhysicalReg(2, Int)
    let divisor = @vcode.PhysicalReg(11, Int)
    let inputs = [
      @vcode.Input::fixed(operands[0], accumulator),
      @vcode.Input::fixed(operands[1], divisor),
    ]
    // Clobbers come from `X64Inst::mandatory_clobbers`; only the result
    // placement differs between division and remainder.
    let outputs = match selected {
      IntBinary(_, Sdiv | Udiv) =>
        [@vcode.Output::fixed(result_types[0], accumulator)]
      IntRemainder(_, _) => [@vcode.Output::fixed(result_types[0], high)]
      _ => abort("selected checked integer operation is not division")
    }
    scratch.last_result_zero_extended = selected.produces_zero_extended_i32()
    let results = append_body(
      builder,
      block,
      selected,
      inputs,
      outputs,
      site.metadata(),
    )
    return results
  }
  if operation is Convert(FloatToInt(source, result, signedness, mode)) {
    if mode == Trapping {
      builder.append_float_to_int_checks(
        block,
        operands[0],
        source,
        result,
        signedness,
        site,
        (ty, bits) => LoadFloatConstant(ty, bits),
        ty => TrapIfFloat(ty, Unordered),
        (ty, inclusive) => {
          TrapIfFloat(ty, if inclusive { LessOrEqual } else { LessThan })
        },
        ty => TrapIfFloat(ty, GreaterOrEqual),
      ) catch {
        error => raise BuildFailure(cause=error)
      }
    }
    let conv_inst = Convert(
      if mode == Saturating {
        FloatToIntSaturating(source, result, signedness)
      } else {
        FloatToInt(source, result, signedness)
      },
    )
    scratch.last_result_zero_extended = conv_inst.produces_zero_extended_i32()
    let results = append_body(
      builder,
      block,
      conv_inst,
      scratch.any_inputs(operands),
      scratch.any_outputs(result_types),
      site.metadata(),
    )
    return results
  }
  if operation is EnvironmentField(field, _) {
    let offsets = match context.environment_field_offsets(field) {
      Some(offsets) if !offsets.is_empty() => offsets
      _ =>
        raise UnsupportedAbi(
          message="embedding did not bind environment field '{field.name}'",
        )
    }
    let mut current = operands[0]
    for index, offset in offsets {
      if offset < 0 {
        raise UnsupportedAbi(
          message="environment field '{field.name}' has a negative offset",
        )
      }
      let last = index == offsets.length() - 1
      let ty = if last { result_types[0] } else { Ptr64 }
      guard scalar_access_width(ty) is Some(width) else {
        raise UnsupportedOperation(block_index~, instruction_index~, operation~)
      }
      current = append_body(
          builder,
          block,
          ScalarLoad(width, None, ty, offset.to_uint64()),
          [@vcode.Input::any(current)],
          [@vcode.Output::any(ty)],
          if last {
            site.metadata()
          } else {
            @vcode.InstructionMetadata::empty()
          },
        )[0]
    }
    return [current]
  }
  if operation is Vector(ReplaceLane(lane, index)) {
    let results = append_body(
      builder,
      block,
      VectorReplaceLane(lane, index),
      scratch.any_inputs(operands),
      [@vcode.Output::any(V128)],
      site.metadata(),
    )
    return [results[0]]
  }
  if operation is Vector(Relaxed(Dot8To32AddSigned)) {
    let low_products = append_body(
        builder,
        block,
        VectorIntBinary(I16x8, ExtendMultiply(Low, Signed)),
        [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let high_products = append_body(
        builder,
        block,
        VectorIntBinary(I16x8, ExtendMultiply(High, Signed)),
        [@vcode.Input::any(operands[0]), @vcode.Input::any(operands[1])],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let paired_products = append_body(
        builder,
        block,
        VectorPairwiseAddI16x8,
        [@vcode.Input::any(low_products), @vcode.Input::any(high_products)],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let dot_products = append_body(
        builder,
        block,
        VectorIntUnary(I32x4, ExtendAddPairwise(Signed)),
        [@vcode.Input::any(paired_products)],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let result = append_body(
        builder,
        block,
        VectorIntBinary(I32x4, Add),
        [@vcode.Input::any(dot_products), @vcode.Input::any(operands[2])],
        [@vcode.Output::any(V128)],
        site.metadata(),
      )[0]
    return [result]
  }
  if operation is LoadIndexed(spec, shift) {
    guard spec.endianness == Little else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let widened = if operand_types.get(1) == Some(I64) {
      operands[1]
    } else {
      let extend_inst = if scratch.is_operand_zero_extended(operand_ids, 1) {
        Convert(ZeroExtendKnownI32)
      } else {
        Convert(ExtendI32ToI64(Unsigned))
      }
      append_body(
        builder,
        block,
        extend_inst,
        [@vcode.Input::any(operands[1])],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    if valid_indexed_address(shift, spec.offset) {
      let load_inst = if spec.width == W128 {
        VectorLoad128Indexed(shift, spec.offset)
      } else {
        ScalarLoadIndexed(
          spec.width,
          spec.extension,
          spec.result_type,
          shift,
          spec.offset,
        )
      }
      scratch.last_result_zero_extended = load_inst.produces_zero_extended_i32()
      return append_body(
        builder,
        block,
        load_inst,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(widened)],
        scratch.any_outputs(result_types),
        site.metadata(trap?=spec.trap),
      )
    }
    let scaled = if shift == 0 {
      widened
    } else if shift > 0 && shift < 64 {
      append_body(
        builder,
        block,
        IntShiftImmediate(W64, Lsl, shift),
        [@vcode.Input::any(widened)],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    } else {
      let amount = append_body(
          builder,
          block,
          LoadConstant(W64, shift.to_uint64()),
          [],
          [@vcode.Output::any(I64)],
          @vcode.InstructionMetadata::empty(),
        )[0]
      append_body(
        builder,
        block,
        IntBinary(W64, Lsl),
        [@vcode.Input::any(widened), @vcode.Input::any(amount)],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    let address = append_body(
        builder,
        block,
        AddAddress,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(scaled)],
        [@vcode.Output::any(Ptr64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let load_inst = if spec.width == W128 {
      VectorLoad128(spec.offset)
    } else {
      ScalarLoad(spec.width, spec.extension, spec.result_type, spec.offset)
    }
    scratch.last_result_zero_extended = load_inst.produces_zero_extended_i32()
    return append_body(
      builder,
      block,
      load_inst,
      [@vcode.Input::any(address)],
      scratch.any_outputs(result_types),
      site.metadata(trap?=spec.trap),
    )
  }
  if operation is StoreIndexed(spec, shift) {
    guard spec.endianness == Little else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let widened = if operand_types.get(1) == Some(I64) {
      operands[1]
    } else {
      let extend_inst = if scratch.is_operand_zero_extended(operand_ids, 1) {
        Convert(ZeroExtendKnownI32)
      } else {
        Convert(ExtendI32ToI64(Unsigned))
      }
      append_body(
        builder,
        block,
        extend_inst,
        [@vcode.Input::any(operands[1])],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    if valid_indexed_address(shift, spec.offset) {
      let store_inst = if spec.width == W128 {
        VectorStore128Indexed(shift, spec.offset)
      } else {
        ScalarStoreIndexed(spec.width, spec.value_type, shift, spec.offset)
      }
      return append_body(
        builder,
        block,
        store_inst,
        [
          @vcode.Input::any(operands[0]),
          @vcode.Input::any(widened),
          @vcode.Input::any(operands[2]),
        ],
        [],
        site.metadata(trap?=spec.trap),
      )
    }
    let scaled = if shift == 0 {
      widened
    } else if shift > 0 && shift < 64 {
      append_body(
        builder,
        block,
        IntShiftImmediate(W64, Lsl, shift),
        [@vcode.Input::any(widened)],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    } else {
      let amount = append_body(
          builder,
          block,
          LoadConstant(W64, shift.to_uint64()),
          [],
          [@vcode.Output::any(I64)],
          @vcode.InstructionMetadata::empty(),
        )[0]
      append_body(
        builder,
        block,
        IntBinary(W64, Lsl),
        [@vcode.Input::any(widened), @vcode.Input::any(amount)],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    let address = append_body(
        builder,
        block,
        AddAddress,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(scaled)],
        [@vcode.Output::any(Ptr64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    return append_body(
      builder,
      block,
      if spec.width == W128 {
        VectorStore128(spec.offset)
      } else {
        ScalarStore(spec.width, spec.value_type, spec.offset)
      },
      [@vcode.Input::any(address), @vcode.Input::any(operands[2])],
      [],
      site.metadata(trap?=spec.trap),
    )
  }
  if operation is StoreIndexedImmediate(spec, shift, bits) {
    guard spec.endianness == Little && valid_store_immediate(spec.width, bits) else {
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
    }
    let widened = if operand_types.get(1) == Some(I64) {
      operands[1]
    } else {
      let extend_inst = if scratch.is_operand_zero_extended(operand_ids, 1) {
        Convert(ZeroExtendKnownI32)
      } else {
        Convert(ExtendI32ToI64(Unsigned))
      }
      append_body(
        builder,
        block,
        extend_inst,
        [@vcode.Input::any(operands[1])],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    if valid_indexed_address(shift, spec.offset) {
      return append_body(
        builder,
        block,
        ScalarStoreIndexedImmediate(
          spec.width,
          spec.value_type,
          shift,
          spec.offset,
          bits,
        ),
        [@vcode.Input::any(operands[0]), @vcode.Input::any(widened)],
        [],
        site.metadata(trap?=spec.trap),
      )
    }
    let scaled = if shift == 0 {
      widened
    } else if shift > 0 && shift < 64 {
      append_body(
        builder,
        block,
        IntShiftImmediate(W64, Lsl, shift),
        [@vcode.Input::any(widened)],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    } else {
      let amount = append_body(
          builder,
          block,
          LoadConstant(W64, shift.to_uint64()),
          [],
          [@vcode.Output::any(I64)],
          @vcode.InstructionMetadata::empty(),
        )[0]
      append_body(
        builder,
        block,
        IntBinary(W64, Lsl),
        [
          @vcode.Input::any(widened),
          @vcode.Input::any(amount).with_preference(int_physical(1)),
        ],
        [@vcode.Output::any(I64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    }
    let address = append_body(
        builder,
        block,
        AddAddress,
        [@vcode.Input::any(operands[0]), @vcode.Input::any(scaled)],
        [@vcode.Output::any(Ptr64)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    return append_body(
      builder,
      block,
      ScalarStoreImmediate(spec.width, spec.value_type, spec.offset, bits),
      [@vcode.Input::any(address)],
      [],
      site.metadata(trap?=spec.trap),
    )
  }
  if operation is Vector(Relaxed(FusedMultiplyAdd(lane, ternary))) &&
    !(features.fma && features.avx) {
    let first = if ternary
      is (FusedNegatedMultiplyAdd | FusedNegatedMultiplySubtract) {
      append_body(
        builder,
        block,
        VectorFloatUnary(lane, Negate),
        [@vcode.Input::any(operands[0])],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    } else {
      operands[0]
    }
    let product = append_body(
        builder,
        block,
        VectorFloatBinary(lane, Mul),
        [@vcode.Input::any(first), @vcode.Input::any(operands[1])],
        [@vcode.Output::any(V128)],
        @vcode.InstructionMetadata::empty(),
      )[0]
    let combine : @lowering.VectorFloatBinaryOp = if ternary
      is (FusedMultiplySubtract | FusedNegatedMultiplySubtract) {
      Sub
    } else {
      Add
    }
    return append_body(
      builder,
      block,
      VectorFloatBinary(lane, combine),
      [@vcode.Input::any(product), @vcode.Input::any(operands[2])],
      scratch.any_outputs(result_types),
      site.metadata(),
    )
  }
  let selected = match operation {
    I32Const(bits) => Some(LoadConstant(W32, bits.to_uint64()))
    I64Const(bits) => Some(LoadConstant(W64, bits))
    V128Const(low, high) => Some(LoadVectorConstant(low, high))
    NullPtr => Some(LoadNull(Ptr64))
    NullGcRef => Some(LoadNull(GcRef64))
    CodeAddress(symbol) => Some(LoadAddress(Code(symbol)))
    ExternalAddress(symbol) => Some(LoadAddress(External(symbol)))
    DataAddress(symbol) => Some(LoadAddress(Data(symbol)))
    StackAddress(object) => Some(StackAddress(stack_object(object)))
    F32Const(bits) => Some(LoadFloatConstant(F32, bits.to_uint64()))
    F64Const(bits) => Some(LoadFloatConstant(F64, bits))
    Copy if result_types.length() == 1 => Some(Move(result_types[0]))
    GcRefAddress => Some(CarrierMove(GcRef64, Ptr64))
    GcRefFromBits => Some(CarrierMove(I64, GcRef64))
    Select if result_types.get(0) is Some(V128) => Some(VectorSelect)
    Select if result_types.get(0) is Some(ty) => Some(Select(ty))
    SpectreGuard => Some(SpectreGuard)
    Vector(Splat(lane)) => Some(VectorSplat(lane))
    Vector(ExtractLane(lane, index, extension)) =>
      Some(VectorExtractLane(lane, index, extension))
    Vector(Shuffle(mask)) => Some(VectorShuffle(mask))
    Vector(Swizzle) => Some(VectorSwizzle)
    Vector(Bitwise(operation)) => Some(VectorBitwise(operation))
    Vector(IntUnary(lane, operation)) => Some(VectorIntUnary(lane, operation))
    Vector(IntBinary(lane, operation)) => Some(VectorIntBinary(lane, operation))
    Vector(IntShift(lane, operation)) => Some(VectorIntShift(lane, operation))
    Vector(IntShiftImmediate(lane, operation, amount)) => {
      let lane_bits = match lane {
        I8x16 => 8
        I16x8 => 16
        I32x4 => 32
        I64x2 => 64
        F32x4 | F64x2 => 0
      }
      if lane_bits > 0 && amount >= 0 && amount < lane_bits {
        Some(VectorIntShiftImmediate(lane, operation, amount))
      } else {
        None
      }
    }
    Vector(IntCompare(lane, comparison)) =>
      Some(VectorIntCompare(lane, comparison))
    Vector(Convert(operation)) =>
      @vcode.select_vector_conversion(operation).map(conversion => {
        VectorConvert(conversion)
      })
    Vector(Predicate(predicate)) => Some(VectorPredicate(predicate))
    Vector(FloatUnary(lane, operation)) =>
      Some(VectorFloatUnary(lane, operation))
    Vector(FloatBinary(lane, operation)) =>
      Some(VectorFloatBinary(lane, operation))
    Vector(FloatTernary(lane, operation)) =>
      if features.fma && features.avx {
        Some(VectorFloatTernary(lane, operation))
      } else {
        None
      }
    Vector(FloatCompare(lane, comparison)) =>
      Some(VectorFloatCompare(lane, comparison))
    Vector(Relaxed(FusedMultiplyAdd(lane, operation))) =>
      if features.fma && features.avx {
        Some(VectorFloatTernary(lane, operation))
      } else {
        None
      }
    Vector(Relaxed(FloatToInt(source, I32x4, Signed))) =>
      Some(VectorRelaxedTruncSigned(source))
    Vector(Relaxed(FloatToInt(source, I32x4, Unsigned))) =>
      Some(VectorConvert(FloatToInt(source, Unsigned)))
    Vector(Relaxed(Swizzle)) => Some(VectorSwizzle)
    Vector(Relaxed(LaneSelect(lane))) =>
      if lane is (I8x16 | I16x8 | I32x4 | I64x2) {
        Some(VectorRelaxedLaneSelect(lane))
      } else {
        None
      }
    Vector(Relaxed(Min(lane))) => Some(VectorFloatBinary(lane, PseudoMin))
    Vector(Relaxed(Max(lane))) => Some(VectorFloatBinary(lane, PseudoMax))
    Vector(Relaxed(Q15MultiplyRoundedSigned)) =>
      Some(VectorRelaxedQ15MulrSigned)
    Vector(Relaxed(Dot8To16Signed)) => Some(VectorRelaxedDot8To16)
    ReferenceCompare(comparison) => {
      let operand_type = operand_types.get(0)
      match operand_type {
        Some(Ptr64) =>
          Some(
            ReferenceCompareSet(
              Ptr64,
              @vcode.select_reference_condition(comparison),
            ),
          )
        Some(GcRef64) =>
          Some(
            ReferenceCompareSet(
              GcRef64,
              @vcode.select_reference_condition(comparison),
            ),
          )
        _ => None
      }
    }
    IntUnary(Neg) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntUnary(width, Neg))
        None => None
      }
    IntUnary(Not) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntUnary(width, Mvn))
        None => None
      }
    IntUnary(CountLeadingZeros) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntUnary(width, Clz))
        None => None
      }
    IntUnary(CountTrailingZeros) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(CountTrailingZeros(width))
        None => None
      }
    IntUnary(PopulationCount) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(PopulationCount(width))
        None => None
      }
    IntUnary(ReverseBytes) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntUnary(width, Rev))
        None => None
      }
    IntBinary(binary) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) if features.bmi2 && binary is ShiftLeft =>
          Some(IntShiftVariableBmi2(width, Shlx))
        Some(width) if features.bmi2 && binary is SignedShiftRight =>
          Some(IntShiftVariableBmi2(width, Sarx))
        Some(width) if features.bmi2 && binary is UnsignedShiftRight =>
          Some(IntShiftVariableBmi2(width, Shrx))
        Some(width) =>
          match lower_binary(binary) {
            Some(binary) => Some(IntBinary(width, binary))
            None => None
          }
        None => None
      }
    IntAndNot =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntBinary(width, AndNot))
        None => None
      }
    IntCompareSelect(comparison) =>
      match (operand_types.get(0), result_types.get(0)) {
        (Some(I32 | I64 as input), Some(I32 | I64 | Ptr64 | GcRef64 as output)) =>
          Some(
            CompareSelect(input, output, @vcode.select_condition(comparison)),
          )
        (
          Some(Ptr64 | GcRef64 as input),
          Some(I32 | I64 | Ptr64 | GcRef64 as output),
        ) if comparison is (Equal | NotEqual) =>
          Some(
            CompareSelect(input, output, @vcode.select_condition(comparison)),
          )
        _ => None
      }
    IntBitTestSelect(nonzero) =>
      match (operand_types.get(0), result_types.get(0)) {
        (Some(I32 | I64 as input), Some(I32 | I64 | Ptr64 | GcRef64 as output)) =>
          Some(TestSelect(input, output, if nonzero { Ne } else { Eq }))
        _ => None
      }
    IntCompare(comparison) => {
      let operand_type = operand_types.get(0)
      match optional_gpr_width(operand_type) {
        Some(width) =>
          Some(CompareSet(width, @vcode.select_condition(comparison)))
        None => None
      }
    }
    IntHighMultiply(signedness) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntHighMultiply(width, signedness))
        None => None
      }
    IntWideMultiply(signedness) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntWideMultiply(width, signedness))
        None => None
      }
    IntWithOverflow(operation) =>
      match optional_gpr_width(result_types.get(0)) {
        Some(width) => Some(IntWithOverflow(width, operation))
        None => None
      }
    FloatUnary(unary) =>
      match result_types.get(0) {
        Some(F32) => Some(FloatUnary(F32, unary))
        Some(F64) => Some(FloatUnary(F64, unary))
        _ => None
      }
    FloatBinary(binary) =>
      match result_types.get(0) {
        Some(F32) => Some(FloatBinary(F32, binary))
        Some(F64) => Some(FloatBinary(F64, binary))
        _ => None
      }
    FloatTernary(ternary) =>
      if features.fma && features.avx {
        match result_types.get(0) {
          Some(F32) => Some(FloatTernary(F32, ternary))
          Some(F64) => Some(FloatTernary(F64, ternary))
          _ => None
        }
      } else {
        None
      }
    FloatCompare(comparison) => {
      let operand_type = operand_types.get(0)
      match operand_type {
        Some(F32) => Some(FloatCompareSet(F32, comparison))
        Some(F64) => Some(FloatCompareSet(F64, comparison))
        _ => None
      }
    }
    Convert(conversion) =>
      if conversion is I64ExtendI32(Unsigned) &&
        scratch.is_operand_zero_extended(operand_ids, 0) {
        Some(Convert(ZeroExtendKnownI32))
      } else {
        match lower_conversion(conversion) {
          Some(conversion) => Some(Convert(conversion))
          None => None
        }
      }
    PointerOffset => Some(AddAddress)
    Load(spec) if spec.endianness == Little && spec.width == W128 =>
      Some(VectorLoad128(spec.offset))
    Load(spec) if spec.endianness == Little =>
      Some(
        ScalarLoad(spec.width, spec.extension, spec.result_type, spec.offset),
      )
    Store(spec) if spec.endianness == Little && spec.width == W128 =>
      Some(VectorStore128(spec.offset))
    Store(spec) if spec.endianness == Little =>
      Some(ScalarStore(spec.width, spec.value_type, spec.offset))
    StoreImmediate(spec, bits) if spec.endianness == Little &&
      valid_store_immediate(spec.width, bits) =>
      Some(ScalarStoreImmediate(spec.width, spec.value_type, spec.offset, bits))
    VectorLoad(spec) if spec.endianness == Little =>
      match spec.kind {
        Splat(lane) => Some(VectorLoadSplat(lane, spec.offset))
        Extend(lane, signedness) =>
          Some(VectorLoadExtend(lane, signedness, spec.offset))
        Zero(width) => Some(VectorLoadZero(width, spec.offset))
        Lane(lane, index) => Some(VectorLoadLane(lane, index, spec.offset))
      }
    VectorStoreLane(spec) if spec.endianness == Little =>
      Some(VectorStoreLane(spec.lane, spec.lane_index, spec.offset))
    AtomicLoad(spec) if spec.endianness == Little =>
      Some(AtomicLoad(spec.width, spec.value_type))
    AtomicStore(spec) if spec.endianness == Little =>
      Some(AtomicStore(spec.width, spec.value_type))
    AtomicRmw(spec, rmw_operation) if spec.endianness == Little =>
      Some(AtomicRmw(spec.width, spec.value_type, rmw_operation))
    AtomicCompareExchange(spec) if spec.endianness == Little =>
      Some(AtomicCompareExchange(spec.width, spec.value_type))
    AtomicFence => Some(AtomicFence)
    Safepoint(_) => Some(SafepointMarker)
    _ => None
  }
  let selected = match selected {
    Some(selected) => selected
    None =>
      raise UnsupportedOperation(block_index~, instruction_index~, operation~)
  }
  let selected_operands = builder.materialize_atomic_address(
    block,
    operation,
    operands,
    bits => LoadConstant(W64, bits),
    AddAddress,
  ) catch {
    error => raise BuildFailure(cause=error)
  }
  let accumulator = @vcode.PhysicalReg(0, Int)
  let high = @vcode.PhysicalReg(2, Int)
  let temp_reg = @vcode.PhysicalReg(11, Int)
  let inputs = match selected {
    IntHighMultiply(_, _) | IntWideMultiply(_, _) =>
      [
        @vcode.Input::fixed(selected_operands[0], accumulator),
        @vcode.Input::any(selected_operands[1]),
      ]
    IntWithOverflow(_, Mul(_)) =>
      [
        @vcode.Input::fixed(selected_operands[0], accumulator),
        @vcode.Input::fixed(selected_operands[1], temp_reg),
      ]
    AtomicCompareExchange(_, _) =>
      [
        // Loading the expected value into RAX must not overwrite the address
        // or replacement, even when their live ranges end at this instruction.
        @vcode.Input::fixed(selected_operands[0], temp_reg),
        @vcode.Input::fixed(selected_operands[1], accumulator),
        @vcode.Input::fixed(selected_operands[2], int_physical(10)),
      ]
    AtomicRmw(_, _, And | Or | Xor) =>
      [
        @vcode.Input::fixed(selected_operands[0], temp_reg),
        @vcode.Input::fixed(selected_operands[1], PhysicalReg(10, Int)),
      ]
    AtomicStore(_, _) =>
      [
        @vcode.Input::any(selected_operands[0]),
        @vcode.Input::fixed(selected_operands[1], PhysicalReg(10, Int)),
      ]
    IntBinary(_, Lsl | Asr | Lsr | Ror | Rol) =>
      [
        @vcode.Input::any(selected_operands[0]),
        @vcode.Input::any(selected_operands[1]).with_preference(int_physical(1)),
      ]
    _ => scratch.any_inputs(selected_operands)
  }
  let outputs = match selected {
    IntHighMultiply(_, _) => [@vcode.Output::fixed(result_types[0], high)]
    IntWideMultiply(_, _) =>
      [
        @vcode.Output::fixed(result_types[0], accumulator),
        @vcode.Output::fixed(result_types[1], high),
      ]
    IntWithOverflow(_, Mul(_)) =>
      [
        @vcode.Output::fixed(result_types[0], accumulator),
        @vcode.Output::any(result_types[1]),
      ]
    AtomicRmw(_, _, Add | Sub | Exchange) =>
      [@vcode.Output::any(result_types[0])]
    AtomicRmw(_, _, And | Or | Xor) =>
      [@vcode.Output::fixed(result_types[0], accumulator).with_timing(Early)]
    AtomicCompareExchange(_, _) =>
      [@vcode.Output::fixed(result_types[0], accumulator).with_timing(Early)]
    _ => scratch.any_outputs(result_types)
  }
  // Clobbers come from `X64Inst::mandatory_clobbers`.
  scratch.last_result_zero_extended = selected.produces_zero_extended_i32()
  let results = append_body(
    builder,
    block,
    selected,
    inputs,
    outputs,
    site.selected_metadata(operation),
  )
  results
}

///|
struct DirectLoweringSession {
  state : @vcode.DirectLoweringState[X64Inst, X64LowerError]
  scratch : DirectLoweringScratch
  features : X64Features
  preserve_live_for : @native.ExternalSymbol?
}

///|
fn append_placeholder(
  builder : @vcode.CheckedBuilder[X64Inst],
  block : @vcode.Block,
  ty : @native.ValueType,
) -> @vcode.Value {
  let instruction = match ty {
    I32 => LoadConstant(W32, 0UL)
    I64 => LoadConstant(W64, 0UL)
    F32 | F64 => LoadFloatConstant(ty, 0UL)
    V128 => LoadVectorConstant(0UL, 0UL)
    Ptr64 | GcRef64 => LoadNull(ty)
  }
  (append_body(
    builder,
    block,
    instruction,
    [],
    [@vcode.Output::any(ty)],
    @vcode.InstructionMetadata::empty(),
  ) catch {
    _ => abort("x64 direct lowering could not materialize an error placeholder")
  })[0]
}

///|
fn lower_direct_parameters(
  builder : @vcode.CheckedBuilder[X64Inst],
  context : LoweringContext,
  protocol : @native.CallProtocol,
  signature : @native.Signature,
) -> (Array[@vcode.Value], @vcode.Value?) raise X64LowerError {
  let (arguments, result_area) = match protocol {
    Platform => (platform_call_layout(signature.params).arguments, None)
    Internal => {
      let abi = context.internal_abi
      let plan = abi.call_plan(signature) catch {
        error => raise UnsupportedAbi(message=error.to_string())
      }
      let result_area = if plan.result_area_size > 0 {
        Some(abi.result_area_argument)
      } else {
        None
      }
      (plan.arguments, result_area)
    }
  }
  @vcode.materialize_entry_arguments(
    builder,
    signature.params,
    arguments,
    result_area,
    (ty, reg) => IncomingReg(ty, reg),
    (ty, offset) => IncomingStack(ty, offset),
    reg => IncomingResultArea(reg),
    is_allocatable,
  ) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
pub fn DirectLoweringSession::new(
  name : String,
  protocol : @native.CallProtocol,
  parameter_types : Array[@native.ValueType],
  result_types : Array[@native.ValueType],
  context : LoweringContext,
  features~ : X64Features = X64Features::baseline(),
  preserve_live_for? : @native.ExternalSymbol,
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
) -> DirectLoweringSession raise X64LowerError {
  on_event(TargetConstructionStarted)
  let signature = @native.Signature(parameter_types, result_types)
  let builder : @vcode.CheckedBuilder[X64Inst] = @vcode.CheckedBuilder::new_with_protocol(
    name,
    protocol,
    signature.params,
    signature.results,
  )
  let (values, result_area) = lower_direct_parameters(
    builder, context, protocol, signature,
  )
  {
    state: DirectLoweringState(
      builder, context, protocol, signature, values, result_area, on_event,
    ),
    scratch: DirectLoweringScratch(),
    features,
    preserve_live_for: if protocol is Internal {
      preserve_live_for
    } else {
      None
    },
  }
}

///|
fn DirectLoweringSession::emit(
  self : DirectLoweringSession,
  block_id : Int32,
  operation : @lowering.Operation,
  operand_ids : Array[Int32],
  result_types : Array[@native.ValueType],
  source : @native.SourceLocation?,
  root_ids : Array[Int32],
  stack_map : @native.StackMapMetadata?,
  result_ids : Array[Int32],
) -> Array[Int32] {
  let block = self.state.block(block_id)
  if operation is Convert(Bitcast(from, to)) &&
    self.state.alias_word_bitcast(operand_ids, result_types, from, to)
    is Some(id) {
    result_ids.clear()
    result_ids.push(id)
    return result_ids
  }
  let (operands, operand_types, roots) = self.state.instruction_operands(
    operand_ids, root_ids,
  )
  let results : ArrayView[@vcode.Value] = if self.state.first_error() is Some(_) {
    self.scratch.last_result_zero_extended = false
    result_types.map(ty => append_placeholder(self.state.builder, block, ty))
  } else {
    lower_direct_operation(
      self.state.context,
      self.features,
      self.state.builder,
      block,
      block_id,
      self.state.instruction_index(),
      operation,
      operands,
      operand_ids,
      operand_types,
      result_types,
      roots,
      source,
      stack_map,
      object => {
        let (size, alignment) = self.state.stack_object(object.id)
        SizedStackObject(object.id, size, alignment)
      },
      self.scratch,
      preserve_live_for=self.preserve_live_for,
    ) catch {
      error => {
        self.scratch.last_result_zero_extended = false
        self.state.record_error(error)
        result_types.map(ty => append_placeholder(self.state.builder, block, ty))
      }
    }
  }
  let recorded = self.state.record_result_view(
    results, result_types, result_ids,
  )
  if self.scratch.last_result_zero_extended {
    for id in recorded {
      self.scratch.mark_zero_extended_id(id)
    }
  }
  recorded
}

///|
fn DirectLoweringSession::lower_return_values(
  self : DirectLoweringSession,
  block : @vcode.Block,
  values : Array[@vcode.Value],
) -> Unit raise X64LowerError {
  self.state.materialize_return_values(
    block,
    values,
    platform_result_registers,
    (ty, reg) => OutgoingReg(ty, reg),
    (ty, offset) => OutgoingAreaResult(ty, offset),
  ) catch {
    UnsupportedAbi(message) => raise UnsupportedAbi(message~)
    BuildFailure(error) => raise BuildFailure(cause=error)
  }
}

///|
fn DirectLoweringSession::edge(
  self : DirectLoweringSession,
  block : @vcode.Block,
  target : Int32,
  ids : Array[Int32],
) -> @vcode.Edge raise X64LowerError {
  self.state.edge(block, target, ids, ty => Move(ty)) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
fn DirectLoweringSession::terminate(
  self : DirectLoweringSession,
  block_id : Int32,
  terminator : @lowering.TargetTerminator,
  metadata : @lowering.TargetTerminatorMetadata,
) -> Unit {
  let block = self.state.block(block_id)
  let ordinary_metadata = self.state.terminator_metadata(
    metadata.source,
    metadata.live_gc_roots,
  )
  let action : () -> Unit raise X64LowerError = fn() raise X64LowerError {
    match terminator {
      BranchBoundCounter(_, _, _, _) =>
        raise UnsupportedAbi(
          message="bound countdown convention requires AArch64",
        )
      Jump(target, arguments) =>
        set_terminator(
          self.state.builder,
          block,
          Jump,
          [],
          [self.edge(block, target, arguments)],
          ordinary_metadata,
        )
      Branch(
        condition,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) =>
        set_terminator(
          self.state.builder,
          block,
          BranchNonZero32,
          [@vcode.Input::any(self.state.target_value(condition))],
          [
            self.edge(block, true_target, true_arguments),
            self.edge(block, false_target, false_arguments),
          ],
          ordinary_metadata,
        )
      BranchIntCompare(
        comparison,
        left,
        right,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) => {
        let ty = self.state.value_type(left)
        let inst = if ty is (Ptr64 | GcRef64) {
          BranchReferenceCompare(ty, @vcode.select_condition(comparison))
        } else {
          let width : GprWidth = if ty == I32 { W32 } else { W64 }
          BranchCompare(width, @vcode.select_condition(comparison))
        }
        set_terminator(
          self.state.builder,
          block,
          inst,
          [
            @vcode.Input::any(self.state.target_value(left)),
            @vcode.Input::any(self.state.target_value(right)),
          ],
          [
            self.edge(block, true_target, true_arguments),
            self.edge(block, false_target, false_arguments),
          ],
          ordinary_metadata,
        )
      }
      BranchIntCompareImmediate(
        comparison,
        input,
        bits,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) => {
        let ty = self.state.value_type(input)
        let condition = @vcode.select_condition(comparison)
        if ty is (Ptr64 | GcRef64) {
          if bits != 0UL || !(condition is (Eq | Ne)) {
            raise UnsupportedAbi(
              message="reference branch immediate requires null equality",
            )
          }
          set_terminator(
            self.state.builder,
            block,
            BranchReferenceNull(ty, condition),
            [@vcode.Input::any(self.state.target_value(input))],
            [
              self.edge(block, true_target, true_arguments),
              self.edge(block, false_target, false_arguments),
            ],
            ordinary_metadata,
          )
        } else {
          let width : GprWidth = if ty == I32 { W32 } else { W64 }
          let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
          if valid_int_compare_immediate(width, bits) {
            set_terminator(
              self.state.builder,
              block,
              BranchCompareImmediate(width, condition, bits),
              [@vcode.Input::any(self.state.target_value(input))],
              [
                self.edge(block, true_target, true_arguments),
                self.edge(block, false_target, false_arguments),
              ],
              ordinary_metadata,
            )
          } else {
            let constant = append_body(
                self.state.builder,
                block,
                LoadConstant(width, bits),
                [],
                [@vcode.Output::any(ty)],
                @vcode.InstructionMetadata::empty(),
              )[0]
            set_terminator(
              self.state.builder,
              block,
              BranchCompare(width, condition),
              [
                @vcode.Input::any(self.state.target_value(input)),
                @vcode.Input::any(constant),
              ],
              [
                self.edge(block, true_target, true_arguments),
                self.edge(block, false_target, false_arguments),
              ],
              ordinary_metadata,
            )
          }
        }
      }
      BranchFloatCompare(
        comparison,
        left,
        right,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) =>
        set_terminator(
          self.state.builder,
          block,
          BranchFloatCompare(self.state.value_type(left), comparison),
          [
            @vcode.Input::any(self.state.target_value(left)),
            @vcode.Input::any(self.state.target_value(right)),
          ],
          [
            self.edge(block, true_target, true_arguments),
            self.edge(block, false_target, false_arguments),
          ],
          ordinary_metadata,
        )
      BranchBitTest(
        branch_when_nonzero,
        left,
        right,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) => {
        let width : GprWidth = if self.state.value_type(left) == I32 {
          W32
        } else {
          W64
        }
        let condition : X64Condition = if branch_when_nonzero { Ne } else { Eq }
        set_terminator(
          self.state.builder,
          block,
          BranchTest(width, condition),
          [
            @vcode.Input::any(self.state.target_value(left)),
            @vcode.Input::any(self.state.target_value(right)),
          ],
          [
            self.edge(block, true_target, true_arguments),
            self.edge(block, false_target, false_arguments),
          ],
          ordinary_metadata,
        )
      }
      BranchBitTestImmediate(
        branch_when_nonzero,
        input,
        bits,
        true_target,
        true_arguments,
        false_target,
        false_arguments,
      ) => {
        let ty = self.state.value_type(input)
        let width : GprWidth = if ty == I32 { W32 } else { W64 }
        let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
        let condition : X64Condition = if branch_when_nonzero { Ne } else { Eq }
        if valid_bit_test_immediate(width, bits) {
          set_terminator(
            self.state.builder,
            block,
            BranchTestImmediate(width, condition, bits),
            [@vcode.Input::any(self.state.target_value(input))],
            [
              self.edge(block, true_target, true_arguments),
              self.edge(block, false_target, false_arguments),
            ],
            ordinary_metadata,
          )
        } else {
          let constant = append_body(
              self.state.builder,
              block,
              LoadConstant(width, bits),
              [],
              [@vcode.Output::any(ty)],
              @vcode.InstructionMetadata::empty(),
            )[0]
          set_terminator(
            self.state.builder,
            block,
            BranchTest(width, condition),
            [
              @vcode.Input::any(self.state.target_value(input)),
              @vcode.Input::any(constant),
            ],
            [
              self.edge(block, true_target, true_arguments),
              self.edge(block, false_target, false_arguments),
            ],
            ordinary_metadata,
          )
        }
      }
      Switch(index, cases, default_target, default_arguments) => {
        let width : GprWidth = if self.state.value_type(index) == I32 {
          W32
        } else {
          W64
        }
        let (keys, successors) = self.state.switch_targets(
          block,
          cases,
          default_target,
          default_arguments,
          ty => Move(ty),
        ) catch {
          error => raise BuildFailure(cause=error)
        }
        set_terminator(
          self.state.builder,
          block,
          Switch(width, keys),
          [@vcode.Input::any(self.state.target_value(index))],
          successors,
          ordinary_metadata,
        )
      }
      Return(values) => {
        self.lower_return_values(block, self.state.target_values(values))
        set_terminator(
          self.state.builder,
          block,
          Return,
          [],
          [],
          ordinary_metadata,
        )
      }
      TailCall(call, operands) =>
        self.state.emit_tail_call(
          block,
          call,
          self.state.target_values(operands),
          ordinary_metadata,
          ty => Move(ty),
          is_allocatable,
          plan => {
            let target = match call.callee {
              Internal(symbol) => TailCallDirect(symbol, call.signature, plan)
              Indirect => TailCallIndirect(call.signature, plan)
              External(_) => abort("external tail call rejected above")
            }
            // Tail argument setup writes the hidden result-area register too.
            (target, internal_call_clobbers(plan))
          },
        ) catch {
          UnsupportedAbi(message) => raise UnsupportedAbi(message~)
          BuildFailure(cause) => raise BuildFailure(cause~)
        }
      NoReturnCall(call, operands) => {
        let operands = self.state.target_values(operands)
        let call_metadata = direct_source_metadata(
          metadata.source,
          None,
          ordinary_metadata.live_gc_roots,
          call.behavior.semantics(),
        )
        lower_call(
          self.state.context,
          self.state.builder,
          block,
          call,
          operands,
          [],
          call_metadata,
          preserve_live_for=self.preserve_live_for,
        )
        |> ignore
        set_terminator(
          self.state.builder,
          block,
          Trap(Unreachable),
          [],
          [],
          InstructionMetadata(source?=metadata.source, trap=Unreachable),
        )
      }
      Trap(reason) =>
        set_terminator(
          self.state.builder,
          block,
          Trap(reason),
          [],
          [],
          InstructionMetadata(source?=metadata.source, trap=reason),
        )
    }
  }
  action() catch {
    error => {
      self.state.record_error(error)
      set_terminator(
        self.state.builder,
        block,
        Trap(Unreachable),
        [],
        [],
        InstructionMetadata(source?=metadata.source, trap=Unreachable),
      ) catch {
        _ => abort("x64 direct lowering could not seal an error block")
      }
    }
  }
}

///|
pub fn DirectLoweringSession::sink(
  self : DirectLoweringSession,
) -> @lowering.TargetSink {
  let result_ids = []
  TargetSink(
    fn() { Array::makei(self.state.signature.params.length(), index => index) },
    fn() { 0 },
    fn(types) { self.state.create_block(types) },
    fn(size, alignment) { self.state.create_stack_object(size, alignment) },
    fn(block) { self.state.switch_to_block(block) },
    fn(block, operation, operands, results, source, roots, stack_map) {
      self.emit(
        block, operation, operands, results, source, roots, stack_map, result_ids,
      )
    },
    fn(block, terminator, metadata) {
      self.terminate(block, terminator, metadata)
    },
    fn() { self.state.finish_construction(error => BuildFailure(cause=error)) },
    borrows_emit_ids=true,
    borrows_result_types=true,
    supports_shifted_add=true,
    supports_shifted_add_immediate=true,
    supports_indexed_memory=true,
    supports_wide_multiply=true,
    supports_and_not=self.features.bmi1,
    folds_unsigned_index_into_memory=false,
    supports_store_immediate=valid_store_immediate,
    supports_arbitrary_address_scale=true,
    supports_i64_indexed_memory=true,
    supports_int_neg=true,
    supports_reference_compare_fusion=true,
    supports_float_branch_compare=true,
    supports_bit_test_branch=true,
    supports_bit_test_select=true,
    supports_vector_shift_immediate=true,
    supports_int_binary_immediate=fn(operation, ty, bits) {
      guard optional_gpr_width(Some(ty)) is Some(width) else { return false }
      let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
      match operation {
        Mul =>
          (bits > 0UL && (bits & (bits - 1UL)) == 0UL) ||
          valid_int_binary_immediate(width, Mul, bits)
        UnsignedRem =>
          bits > 1UL &&
          (bits & (bits - 1UL)) == 0UL &&
          valid_int_binary_immediate(width, And, bits - 1UL)
        _ => {
          guard lower_binary(operation) is Some(binary) else { return false }
          let negated = if width == W32 {
            (0UL - bits) & 0xFFFFFFFFUL
          } else {
            0UL - bits
          }
          valid_int_binary_immediate(width, binary, bits) ||
          (binary == Add && valid_int_binary_immediate(width, Sub, negated)) ||
          (binary == Sub && valid_int_binary_immediate(width, Add, negated))
        }
      }
    },
    supports_int_compare_immediate=fn(ty, bits) {
      if ty is (Ptr64 | GcRef64) {
        return bits == 0UL
      }
      guard optional_gpr_width(Some(ty)) is Some(width) else { return false }
      let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
      valid_int_compare_immediate(width, bits)
    },
    supports_bit_test_immediate=fn(ty, bits) {
      guard optional_gpr_width(Some(ty)) is Some(width) else { return false }
      let bits = if width == W32 { bits & 0xFFFFFFFFUL } else { bits }
      valid_bit_test_immediate(width, bits)
    },
  )
}

///|
/// Finish direct selection and return the VCode consumed by target compilation.
///
/// `verify_selected=false` is reserved for compiler-owned construction paths
/// covered by strict validation in CI. Public callers should keep the default.
pub fn DirectLoweringSession::finish_selected(
  self : DirectLoweringSession,
  verify_selected~ : Bool = true,
) -> SelectedFunction raise X64LowerError {
  self.state.finish_construction(error => BuildFailure(cause=error))
  if self.state.first_error() is Some(error) {
    raise error
  }
  guard self.state.constructed_function() is Some(function) else {
    raise UnsupportedAbi(message="direct lowering did not construct VCode")
  }
  let constructed : ConstructedFunction = { function, }
  if verify_selected {
    validate_constructed(constructed, self.state.on_event)
  }
  (self.state.on_event)(TargetSealingStarted)
  (self.state.on_event)(TargetSelectionFinished)
  { constructed, }
}
