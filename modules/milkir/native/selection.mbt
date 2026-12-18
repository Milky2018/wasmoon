///|
priv struct MemoryAddressMatch {
  base : @milkir.Value
  index : @milkir.Value?
  shift : Int32
  offset : UInt64
  consumed : ArrayView[@milkir.Value]
}

///|
priv enum ScalarSelection {
  CompareSelect(ComparisonSelection, @milkir.Value, @milkir.Value)
  BitTestSelect(
    @milkir.Value,
    @milkir.Value,
    Bool,
    @milkir.Value,
    @milkir.Value,
  )
  BitTestImmediateSelect(
    @milkir.Value,
    @milkir.Value,
    UInt64,
    Bool,
    @milkir.Value,
    @milkir.Value,
  )
  CompareImmediate(@milkir.Value, @lowering.IntComparison, UInt64)
  IntUnary(@milkir.Value, @lowering.IntUnaryOp)
  IntImmediate(@milkir.Value, @lowering.IntBinaryOp, UInt64)
  IntBinaryMask(@milkir.Value, UInt64)
  ShiftImmediate(@milkir.Value, @lowering.IntBinaryOp, Int32)
  MultiplyAccumulate(@milkir.Value, @milkir.Value, @milkir.Value, Bool)
  AddLow32Product(@milkir.Value, @milkir.Value, @milkir.Value, Int32)
  AddUnsignedI32(@milkir.Value, @milkir.Value)
  XorRotated(@milkir.Value, @milkir.Value, Int32)
  AddShifted(@milkir.Value, @milkir.Value, Int32, Bool)
  AddShiftedLeftImmediate(@milkir.Value, @milkir.Value, Int32, Int32)
  LowBitsShiftedLeft(@milkir.Value, Int32, Int32)
  AndNot(@milkir.Value, @milkir.Value)
}

///|
priv enum ComparisonSelection {
  Compare(@milkir.Value, @milkir.Value, @lowering.IntComparison)
  CompareImmediate(
    @milkir.Value,
    @milkir.Value,
    UInt64,
    @lowering.IntComparison,
  )
}

///|
priv enum BranchSelection {
  Int(ComparisonSelection)
  Float(@milkir.Value, @milkir.Value, @lowering.FloatComparison)
  BitTest(@milkir.Value, @milkir.Value, Bool)
  BitTestImmediate(@milkir.Value, @milkir.Value, UInt64, Bool)
}

///|
priv struct WideMultiplyPartner {
  signedness : @native_types.Signedness
  low_result : @milkir.Value
  high_result : @milkir.Value
}

///|
priv struct SelectionFacts {
  // Each emitter borrows the suffix it appends. Nested operand demands can
  // materialize instructions before the enclosing instruction is emitted.
  operand_buffer : Array[@lowering.Value]
  supports_int_binary_immediate : (
    @lowering.IntBinaryOp,
    @native_types.ValueType,
    UInt64,
  ) -> Bool
  supports_int_compare_immediate : (@native_types.ValueType, UInt64) -> Bool
  supports_bit_test_immediate : (@native_types.ValueType, UInt64) -> Bool
  supports_store_immediate : (@native_types.AccessWidth, UInt64) -> Bool
  supports_xor_rotate : Bool
  supports_multiply_accumulate : Bool
  supports_mul_low32 : Bool
  supports_bitfield_ops : Bool
  supports_shifted_add : Bool
  supports_shifted_add_immediate : Bool
  supports_unsigned_extend_add : Bool
  supports_indexed_memory : Bool
  supports_arbitrary_address_scale : Bool
  supports_i64_indexed_memory : Bool
  supports_and_not : Bool
  supports_int_neg : Bool
  supports_reference_compare_fusion : Bool
  supports_float_branch_compare : Bool
  supports_bit_test_branch : Bool
  supports_bit_test_select : Bool
  supports_vector_shift_immediate : Bool
  folds_unsigned_index_into_memory : Bool
  wide_multiply_partners : FixedArray[WideMultiplyPartner?]
  uses : FixedArray[Int32]
  consumers : FixedArray[Int32]
  branch_conditions : FixedArray[Bool]
  shared_consumers : FixedArray[Array[Int32]?]
  constants : FixedArray[UInt64?]
  definitions : FixedArray[@milkir.Inst?]
  function : @milkir.Function
  value_types : Array[@native_types.ValueType?]
  needs_gc_liveness : Bool
  instruction_blocks : FixedArray[Int32]
  deferred : FixedArray[Bool?]
  memory_consumers : FixedArray[Int32]
  memory_selection_computed : FixedArray[Bool]
  memory_selections : FixedArray[MemoryAddressMatch?]
}

///|
fn scalar_definition(
  definitions : FixedArray[@milkir.Inst?],
  value : @milkir.Value,
) -> @milkir.Inst? {
  definitions[value.id]
}

///|
fn unary_operand(instruction : @milkir.Inst) -> @milkir.Value? {
  match instruction.args {
    [operand] => Some(operand)
    _ => None
  }
}

///|
fn pointer_source(
  facts : SelectionFacts,
  value : @milkir.Value,
) -> @milkir.Value? {
  if value.ty is Ptr {
    return Some(value)
  }
  guard value.ty is I64 else { return None }
  guard scalar_definition(facts.definitions, value) is Some(instruction) else {
    return None
  }
  guard instruction.opcode is Scalar(Convert(Bitcast)) else { return None }
  guard unary_operand(instruction) is Some(pointer) && pointer.ty is Ptr else {
    return None
  }
  Some(pointer)
}

///|
fn extended_i32_source(
  facts : SelectionFacts,
  value : @milkir.Value,
) -> @milkir.Value? {
  guard scalar_definition(facts.definitions, value) is Some(instruction) else {
    return None
  }
  guard instruction.opcode is Scalar(Convert(UnsignedExtend)) else {
    return None
  }
  guard unary_operand(instruction) is Some(index) && index.ty is I32 else {
    return None
  }
  Some(index)
}

///|
fn single_use_extended_index(
  value : @milkir.Value,
  block : Int32,
  facts : SelectionFacts,
) -> @milkir.Value? {
  guard facts.uses[value.id] == 1 &&
    facts.definitions[value.id] is Some(definition) &&
    facts.instruction_blocks[definition.id] == block else {
    return None
  }
  extended_i32_source(facts, value)
}

///|
fn natural_memory_shift(width : @native_types.AccessWidth) -> Int32 {
  match width {
    W8 => 0
    W16 => 1
    W32 => 2
    W64 => 3
    W128 => 4
  }
}

///|
fn select_index_and_offset(
  facts : SelectionFacts,
  value : @milkir.Value,
  width : @native_types.AccessWidth,
) -> (@milkir.Value, Int32, UInt64, ArrayView[@milkir.Value])? {
  // Peel a single-use constant byte displacement before falling back to generic
  // I64 index matching so `(index_expr + disp)` keeps `disp` immediate.
  if facts.uses[value.id] == 1 &&
    scalar_definition(facts.definitions, value) is Some(instruction) &&
    instruction.opcode is Scalar(IntBinary(Add)) &&
    instruction.args is [left, right] {
    let selected = match facts.constants[right.id] {
      Some(offset) => Some((left, right, offset))
      None =>
        match facts.constants[left.id] {
          Some(offset) => Some((right, left, offset))
          None => None
        }
    }
    if selected is Some((extended, constant, offset)) &&
      select_pointer_index(facts, extended, width)
      is Some((index, shift, _, folded)) {
      let consumed = [value, constant, ..folded]
      return Some((index, shift, offset, consumed[:]))
    }
  }
  // Indexed addressing widens its i32 operand before shifting. Keep any
  // arithmetic inside the original i32 expression at its wrapping width.
  select_pointer_index(facts, value, width)
}

///|
fn allowed_address_shift(
  facts : SelectionFacts,
  width : @native_types.AccessWidth,
  shift : Int32,
) -> Bool {
  if facts.supports_arbitrary_address_scale {
    shift >= 1 && shift <= 3
  } else {
    shift > 0 && shift == natural_memory_shift(width)
  }
}

///|
fn select_pointer_index(
  facts : SelectionFacts,
  offset : @milkir.Value,
  width : @native_types.AccessWidth,
) -> (@milkir.Value, Int32, UInt64, ArrayView[@milkir.Value])? {
  if extended_i32_source(facts, offset) is Some(index) &&
    (facts.folds_unsigned_index_into_memory || facts.uses[offset.id] == 1) {
    return Some((index, 0, 0UL, [offset]))
  }
  if scalar_definition(facts.definitions, offset) is Some(inst) &&
    facts.wide_multiply_partners[inst.id] is None &&
    inst.args is [left, right] {
    let matched_scale : (@milkir.Value, @milkir.Value, Int32)? = match
      inst.opcode {
      Scalar(IntBinary(ShiftLeft)) =>
        match facts.constants[right.id] {
          Some(bits) if bits < 64UL &&
            allowed_address_shift(facts, width, bits.to_int()) =>
            Some((left, right, bits.to_int()))
          _ => None
        }
      Scalar(IntBinary(Mul)) =>
        match facts.constants[right.id] {
          Some(scale) if scale > 1UL &&
            (scale & (scale - 1UL)) == 0UL &&
            allowed_address_shift(facts, width, scale.ctz()) =>
            Some((left, right, scale.ctz()))
          _ =>
            match facts.constants[left.id] {
              Some(scale) if scale > 1UL &&
                (scale & (scale - 1UL)) == 0UL &&
                allowed_address_shift(facts, width, scale.ctz()) =>
                Some((right, left, scale.ctz()))
              _ => None
            }
        }
      _ => None
    }
    if matched_scale is Some((extended, scale_value, shift)) {
      if extended_i32_source(facts, extended) is Some(index) &&
        (facts.folds_unsigned_index_into_memory || facts.uses[extended.id] == 1) {
        return Some((index, shift, 0UL, [offset, extended, scale_value]))
      }
      if facts.supports_i64_indexed_memory &&
        extended.ty is I64 &&
        facts.constants[extended.id] is None {
        return Some((extended, shift, 0UL, [offset, scale_value]))
      }
    }
  }
  if facts.supports_i64_indexed_memory &&
    offset.ty is I64 &&
    facts.constants[offset.id] is None {
    return Some((offset, 0, 0UL, []))
  }
  None
}

///|
fn select_memory_address(
  facts : SelectionFacts,
  base : @milkir.Value,
  offset : @milkir.ScalarMemoryOffset,
  width : @native_types.AccessWidth,
) -> MemoryAddressMatch? {
  let (operand, static_offset) = match offset {
    Immediate(bytes) => (None, bytes.reinterpret_as_uint64())
    Operand(value) => {
      guard facts.constants[value.id] is Some(bytes) else {
        return if facts.supports_indexed_memory {
          select_dynamic_memory_address(facts, base, value, width)
        } else {
          None
        }
      }
      (Some(value), bytes)
    }
  }
  let selected : MemoryAddressMatch = if pointer_source(facts, base)
    is Some(pointer) {
    let consumed : ArrayView[@milkir.Value] = match operand {
      Some(v) => if pointer != base { [v, base] } else { [v] }
      None => if pointer != base { [base] } else { [] }
    }
    { base: pointer, index: None, shift: 0, offset: static_offset, consumed, }
  } else {
    guard scalar_definition(facts.definitions, base) is Some(add) else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    guard add.opcode is Scalar(IntBinary(Add)) else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    guard add.args is [left, right] else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    let const_disp = match
      (pointer_source(facts, left), facts.constants[right.id]) {
      (Some(pointer), Some(const_offset)) =>
        Some((pointer, left, right, const_offset))
      _ =>
        match (pointer_source(facts, right), facts.constants[left.id]) {
          (Some(pointer), Some(const_offset)) =>
            Some((pointer, right, left, const_offset))
          _ => None
        }
    }
    if const_disp is Some((pointer, pointer_bits, constant_val, const_offset)) {
      let consumed = [base, constant_val]
      if operand is Some(offset_val) {
        consumed.push(offset_val)
      }
      if pointer_bits != pointer {
        consumed.push(pointer_bits)
      }
      {
        base: pointer,
        index: None,
        shift: 0,
        offset: static_offset + const_offset,
        consumed: consumed[:],
      }
    } else {
      guard facts.supports_indexed_memory else {
        return direct_i64_memory_address(base, operand, static_offset)
      }
      let (pointer, pointer_bits, index_value) = match
        pointer_source(facts, left) {
        Some(pointer) => (pointer, left, right)
        None => {
          guard pointer_source(facts, right) is Some(pointer) else {
            return direct_i64_memory_address(base, operand, static_offset)
          }
          (pointer, right, left)
        }
      }
      guard select_index_and_offset(facts, index_value, width)
        is Some((index, shift, dynamic_offset, consumed_index)) else {
        return direct_i64_memory_address(base, operand, static_offset)
      }
      let consumed : Array[@milkir.Value] = Array(
        capacity=3 + consumed_index.length(),
      )
      consumed.push(base)
      if operand is Some(offset) {
        consumed.push(offset)
      }
      if pointer_bits != pointer {
        consumed.push(pointer_bits)
      }
      consumed.append(consumed_index)
      {
        base: pointer,
        index: Some(index),
        shift,
        offset: static_offset + dynamic_offset,
        consumed: consumed[:],
      }
    }
  }
  if selected.consumed.any(value => {
      !memory_address_value_is_free(value, facts) && facts.uses[value.id] != 1
    }) {
    direct_i64_memory_address(base, operand, static_offset)
  } else {
    Some(selected)
  }
}

///|
fn select_dynamic_memory_address(
  facts : SelectionFacts,
  base : @milkir.Value,
  offset : @milkir.Value,
  width : @native_types.AccessWidth,
) -> MemoryAddressMatch? {
  guard pointer_source(facts, base) is Some(pointer) &&
    select_index_and_offset(facts, offset, width)
    is Some((index, shift, displacement, consumed)) else {
    return None
  }
  let consumed : ArrayView[@milkir.Value] = if base != pointer {
    let extended = [..consumed, base]
    extended[:]
  } else {
    consumed
  }
  guard consumed.all(value => {
    memory_address_value_is_free(value, facts) || facts.uses[value.id] == 1
  }) else {
    return None
  }
  Some({
    base: pointer,
    index: Some(index),
    shift,
    offset: displacement,
    consumed,
  })
}

///|
fn constant_shift_1_to_3(
  instruction : @milkir.Inst,
  constants : FixedArray[UInt64?],
) -> Int32? {
  guard instruction.opcode is Scalar(IntBinary(ShiftLeft)) &&
    instruction.args is [_, amount] &&
    instruction.results is [result] &&
    result.ty is (I32 | I64) &&
    constants[amount.id] is Some(bits) else {
    return None
  }
  let width = if result.ty is I32 { 32UL } else { 64UL }
  let shift = (bits % width).to_int()
  if shift >= 1 && shift <= 3 {
    Some(shift)
  } else {
    None
  }
}

///|
/// Values that add no instruction when folded into an address may be consumed
/// by more than one memory selection. A raw-word pointer bitcast is a typed IR
/// boundary, not a machine operation; requiring a single use here makes GVN of
/// that bitcast pessimize every later address.
fn memory_address_value_is_free(
  value : @milkir.Value,
  facts : SelectionFacts,
) -> Bool {
  if facts.constants[value.id] is Some(_) {
    return true
  }
  guard scalar_definition(facts.definitions, value) is Some(instruction) else {
    return false
  }
  match instruction.opcode {
    Scalar(Convert(Bitcast)) =>
      instruction.args is [source] && source.ty is Ptr && value.ty is I64
    Scalar(Convert(UnsignedExtend)) =>
      facts.folds_unsigned_index_into_memory &&
      instruction.args is [source] &&
      source.ty is I32 &&
      value.ty is I64
    Scalar(IntBinary(ShiftLeft)) =>
      constant_shift_1_to_3(instruction, facts.constants) is Some(_)
    _ => false
  }
}

///|
fn select_vector_memory_address(
  facts : SelectionFacts,
  base : @milkir.Value,
) -> MemoryAddressMatch? {
  if pointer_source(facts, base) is Some(pointer) {
    let consumed : ArrayView[@milkir.Value] = if pointer != base {
      [base]
    } else {
      []
    }
    return Some({ base: pointer, index: None, shift: 0, offset: 0UL, consumed, })
  }
  if facts.uses[base.id] == 1 &&
    scalar_definition(facts.definitions, base) is Some(add) &&
    add.opcode is Scalar(IntBinary(Add)) &&
    add.args is [left, right] {
    let const_disp = match facts.constants[right.id] {
      Some(disp) => Some((left, right, disp))
      None =>
        match facts.constants[left.id] {
          Some(disp) => Some((right, left, disp))
          None => None
        }
    }
    if const_disp is Some((inner_base, const_val, disp)) {
      let (resolved_base, consumed) : (@milkir.Value, ArrayView[@milkir.Value]) = match
        pointer_source(facts, inner_base) {
        Some(pointer) =>
          (
            pointer,
            if pointer != inner_base {
              [base, const_val, inner_base]
            } else {
              [base, const_val]
            },
          )
        None => (inner_base, [base, const_val])
      }
      if consumed.all(v => {
          memory_address_value_is_free(v, facts) || facts.uses[v.id] == 1
        }) {
        return Some({
          base: resolved_base,
          index: None,
          shift: 0,
          offset: disp,
          consumed,
        })
      }
    }
  }
  direct_i64_memory_address(base, None, 0UL)
}

///|
fn direct_i64_memory_address(
  base : @milkir.Value,
  operand : @milkir.Value?,
  static_offset : UInt64,
) -> MemoryAddressMatch? {
  if base.ty is I64 {
    Some({
      base,
      index: None,
      shift: 0,
      offset: static_offset,
      consumed: match operand {
        Some(v) => [v]
        None => []
      },
    })
  } else {
    None
  }
}

///|
fn memory_access_width(
  instruction : @milkir.Inst,
) -> @native_types.AccessWidth? {
  match instruction.opcode {
    Memory(Load(ty) | Store(ty) | LoadAt(ty, _) | StoreAt(ty, _)) =>
      Some(access_width_for_type(lower_type(ty)))
    Memory(
      LoadNarrow(_, bits, _)
      | StoreNarrow(bits)
      | LoadNarrowAt(_, bits, _, _)
      | StoreNarrowAt(bits, _),
    ) => lower_width(bits)
    Memory(Vector(_)) => Some(W64)
    _ => None
  }
}

///|
fn selection_binary_operation(
  operation : @milkir.IntBinaryOp,
) -> @lowering.IntBinaryOp {
  match operation {
    Add => Add
    Sub => Sub
    Mul => Mul
    SignedDiv => SignedDiv
    UnsignedDiv => UnsignedDiv
    SignedRem => SignedRem
    UnsignedRem => UnsignedRem
    And => And
    Or => Or
    Xor => Xor
    ShiftLeft => ShiftLeft
    SignedShiftRight => SignedShiftRight
    UnsignedShiftRight => UnsignedShiftRight
    RotateLeft => RotateLeft
    RotateRight => RotateRight
    SignedMulHigh | UnsignedMulHigh =>
      abort("high multiply is not a selectable binary immediate")
  }
}

///|
fn swapped_comparison(
  comparison : @lowering.IntComparison,
) -> @lowering.IntComparison {
  match comparison {
    Equal => Equal
    NotEqual => NotEqual
    SignedLessThan => SignedGreaterThan
    SignedLessOrEqual => SignedGreaterOrEqual
    SignedGreaterThan => SignedLessThan
    SignedGreaterOrEqual => SignedLessOrEqual
    UnsignedLessThan => UnsignedGreaterThan
    UnsignedLessOrEqual => UnsignedGreaterOrEqual
    UnsignedGreaterThan => UnsignedLessThan
    UnsignedGreaterOrEqual => UnsignedLessOrEqual
  }
}

///|
fn select_right_immediate(
  binary : @milkir.IntBinaryOp,
  left : @milkir.Value,
  width : Int32,
  bits : UInt64,
) -> ScalarSelection? {
  match binary {
    ShiftLeft
    | SignedShiftRight
    | UnsignedShiftRight
    | RotateLeft
    | RotateRight =>
      Some(
        ShiftImmediate(
          left,
          selection_binary_operation(binary),
          (bits % width.to_uint64()).to_int(),
        ),
      )
    Mul if bits > 0UL && (bits & (bits - 1UL)) == 0UL =>
      Some(ShiftImmediate(left, ShiftLeft, bits.ctz()))
    Add | Sub | Mul | And | Or | Xor =>
      Some(IntImmediate(left, selection_binary_operation(binary), bits))
    UnsignedRem if bits > 1UL && (bits & (bits - 1UL)) == 0UL =>
      Some(IntImmediate(left, And, bits - 1UL))
    SignedDiv
    | UnsignedDiv
    | SignedRem
    | UnsignedRem
    | SignedMulHigh
    | UnsignedMulHigh => None
  }
}

///|
fn select_scalar_instruction(
  instruction : @milkir.Inst,
  constants : FixedArray[UInt64?],
  supports_int_neg : Bool,
  supports_reference_compare_fusion : Bool,
  supports_int_binary_immediate : (
    @lowering.IntBinaryOp,
    @native_types.ValueType,
    UInt64,
  ) -> Bool,
  supports_int_compare_immediate : (@native_types.ValueType, UInt64) -> Bool,
) -> ScalarSelection? {
  if instruction.opcode is Scalar(IntCompare(_)) {
    return match
      select_comparison(
        instruction, constants, supports_reference_compare_fusion, supports_int_compare_immediate,
      ) {
      Some(CompareImmediate(input, _, bits, condition)) =>
        Some(CompareImmediate(input, condition, bits))
      _ => None
    }
  }
  guard instruction.opcode is Scalar(IntBinary(binary)) else { return None }
  guard instruction.args is [left, right] else { return None }
  guard instruction.results is [result] && result.ty is (I32 | I64) else {
    return None
  }
  let width = if result.ty is I32 { 32 } else { 64 }
  match constants[right.id] {
    Some(bits) =>
      match select_right_immediate(binary, left, width, bits) {
        Some(IntImmediate(input, operation, selected_bits)) as selected =>
          if supports_int_binary_immediate(
              operation,
              lower_type(result.ty),
              selected_bits,
            ) {
            selected
          } else if binary is UnsignedRem {
            Some(IntBinaryMask(input, selected_bits))
          } else {
            None
          }
        selected => selected
      }
    None =>
      match constants[left.id] {
        Some(0UL) if binary is Sub && supports_int_neg =>
          Some(IntUnary(right, Neg))
        Some(bits) if binary is Mul &&
          bits > 0UL &&
          (bits & (bits - 1UL)) == 0UL =>
          Some(ShiftImmediate(right, ShiftLeft, bits.ctz()))
        Some(bits) if binary is (Add | Mul | And | Or | Xor) &&
          supports_int_binary_immediate(
            selection_binary_operation(binary),
            lower_type(result.ty),
            bits,
          ) =>
          Some(IntImmediate(right, selection_binary_operation(binary), bits))
        _ => None
      }
  }
}

///|
fn selection_tracks_shared_consumers(
  function : @milkir.Function,
  value : @milkir.Value,
  folds_unsigned_index_into_memory : Bool,
  supports_shifted_add : Bool,
) -> Bool {
  // The defining block may come later in storage order. The SSA arena already
  // knows the definition, even during the first visit to a shared consumer.
  match function.defining_inst(value) {
    Some(definition) =>
      match definition.opcode {
        Scalar(IntConst(_)) => true
        Vector(Bitwise(Not)) => true
        Scalar(IntBinary(ShiftLeft)) => supports_shifted_add
        Scalar(Convert(Bitcast)) =>
          definition.args is [source] && source.ty is Ptr && value.ty is I64
        Scalar(Convert(UnsignedExtend)) =>
          folds_unsigned_index_into_memory &&
          definition.args is [source] &&
          source.ty is I32 &&
          value.ty is I64
        _ => false
      }
    None => false
  }
}

///|
fn build_selection_facts(
  function : @milkir.Function,
  sink : @lowering.TargetSink,
  parameter_types : Array[@native_types.ValueType],
  root_free_extension : (@milkir.ExtOp) -> Bool,
) -> SelectionFacts {
  let supports_xor_rotate = sink.supports_xor_rotate()
  let supports_multiply_accumulate = sink.supports_multiply_accumulate()
  let supports_mul_low32 = sink.supports_mul_low32()
  let supports_bitfield_ops = sink.supports_bitfield_ops()
  let supports_shifted_add = sink.supports_shifted_add()
  let supports_shifted_add_immediate = sink.supports_shifted_add_immediate()
  let supports_unsigned_extend_add = sink.supports_unsigned_extend_add()
  let supports_indexed_memory = sink.supports_indexed_memory()
  let supports_arbitrary_address_scale = sink.supports_arbitrary_address_scale()
  let supports_i64_indexed_memory = sink.supports_i64_indexed_memory()
  let supports_wide_multiply = sink.supports_wide_multiply()
  let supports_and_not = sink.supports_and_not()
  let supports_int_neg = sink.supports_int_neg()
  let supports_reference_compare_fusion = sink.supports_reference_compare_fusion()
  let supports_float_branch_compare = sink.supports_float_branch_compare()
  let supports_bit_test_branch = sink.supports_bit_test_branch()
  let supports_bit_test_select = sink.supports_bit_test_select()
  let supports_vector_shift_immediate = sink.supports_vector_shift_immediate()
  let folds_unsigned_index_into_memory = sink.folds_unsigned_index_into_memory()
  let supports_store_immediate = fn(width, bits) {
    sink.supports_store_immediate(width, bits)
  }
  let supports_int_binary_immediate = fn(operation, ty, bits) {
    sink.supports_int_binary_immediate(operation, ty, bits)
  }
  let supports_int_compare_immediate = fn(ty, bits) {
    sink.supports_int_compare_immediate(ty, bits)
  }
  let supports_bit_test_immediate = fn(ty, bits) {
    sink.supports_bit_test_immediate(ty, bits)
  }
  let wide_multiply_partners : FixedArray[WideMultiplyPartner?] = FixedArray::make(
    function.next_inst_id,
    None,
  )
  let uses = FixedArray::make(function.next_value_id, 0)
  let consumers = FixedArray::make(function.next_value_id, -2)
  let branch_conditions = FixedArray::make(function.next_value_id, false)
  let shared_consumers : FixedArray[Array[Int32]?] = FixedArray::make(
    function.next_value_id,
    None,
  )
  let constants : FixedArray[UInt64?] = FixedArray::make(
    function.next_value_id,
    None,
  )
  let definitions : FixedArray[@milkir.Inst?] = FixedArray::make(
    function.next_value_id,
    None,
  )
  let instruction_blocks = FixedArray::make(function.next_inst_id, -1)
  let deferred : FixedArray[Bool?] = FixedArray::make(
    function.next_inst_id,
    None,
  )
  let memory_consumers = FixedArray::make(function.next_value_id, -2)
  let memory_selection_computed = FixedArray::make(function.next_inst_id, false)
  let memory_selections : FixedArray[MemoryAddressMatch?] = FixedArray::make(
    function.next_inst_id,
    None,
  )
  let value_types : Array[@native_types.ValueType?] = Array::make(
    function.next_value_id,
    None,
  )
  let mut has_gc_references = false
  let mut has_gc_points = false
  fn record_use(value : @milkir.Value, consumer : Int32) -> Unit {
    if uses[value.id] == 0 {
      consumers[value.id] = consumer
    } else if uses[value.id] == 1 {
      if selection_tracks_shared_consumers(
          function, value, folds_unsigned_index_into_memory, supports_shifted_add,
        ) {
        let first = consumers[value.id]
        shared_consumers[value.id] = Some([first, consumer])
      }
      consumers[value.id] = -2
    } else if shared_consumers[value.id] is Some(recorded) {
      recorded.push(consumer)
    }
    uses[value.id] += 1
  }

  for index, parameter in function.params {
    value_types[parameter.0.id] = Some(parameter_types[index])
    has_gc_references = has_gc_references || is_gc_reference_type(parameter.1)
  }
  let record_terminator_use = value => record_use(value, -1)
  let block_muls : Array[@milkir.Inst] = []
  let block_mulhs : Array[@milkir.Inst] = []
  for block in function.blocks {
    for parameter in block.params {
      value_types[parameter.0.id] = Some(lower_type(parameter.1))
      has_gc_references = has_gc_references || is_gc_reference_type(parameter.1)
    }
    block_muls.clear()
    block_mulhs.clear()
    for instruction_id in function.block_instruction_ids(block) {
      let instruction = function.instruction_at(instruction_id)
      has_gc_points = has_gc_points ||
        instruction_needs_gc_roots(instruction, root_free_extension)
      instruction_blocks[instruction.id] = block.id
      if supports_wide_multiply {
        match instruction.opcode {
          Scalar(IntBinary(Mul)) => block_muls.push(instruction)
          Scalar(IntBinary(UnsignedMulHigh | SignedMulHigh)) =>
            block_mulhs.push(instruction)
          _ => ()
        }
      }
      for result in instruction.results {
        value_types[result.id] = Some(lower_type(result.ty))
        has_gc_references = has_gc_references || is_gc_reference_type(result.ty)
        definitions[result.id] = Some(instruction)
      }
      match (instruction.opcode, instruction.results) {
        (Scalar(IntConst(bits)), [result]) =>
          constants[result.id] = Some(
            if result.ty is I32 {
              bits.to_int().reinterpret_as_uint().to_uint64()
            } else {
              bits.reinterpret_as_uint64()
            },
          )
        _ => ()
      }
      for argument in instruction.args {
        record_use(argument, instruction.id)
      }
    }
    if supports_wide_multiply &&
      !block_muls.is_empty() &&
      !block_mulhs.is_empty() {
      let available_muls : Map[
        (Bool, Int32, Int32),
        (Array[@milkir.Inst], Ref[Int32]),
      ] = Map([])
      for mul in block_muls {
        guard mul.args is [ma, mb] &&
          mul.results is [low_result] &&
          low_result.ty is (I32 | I64) else {
          continue
        }
        let (first_id, second_id) = if ma.id <= mb.id {
          (ma.id, mb.id)
        } else {
          (mb.id, ma.id)
        }
        let key = (low_result.ty == I64, first_id, second_id)
        match available_muls.get(key) {
          Some((bucket, _)) => bucket.push(mul)
          None => available_muls[key] = ([mul], Ref(0))
        }
      }
      for mulh in block_mulhs {
        guard mulh.args is [ha, hb] &&
          mulh.results is [high_result] &&
          high_result.ty is (I32 | I64) else {
          continue
        }
        let (first_id, second_id) = if ha.id <= hb.id {
          (ha.id, hb.id)
        } else {
          (hb.id, ha.id)
        }
        let key = (high_result.ty == I64, first_id, second_id)
        guard available_muls.get(key) is Some((bucket, cursor)) &&
          cursor.val < bucket.length() else {
          continue
        }
        let mul = bucket[cursor.val]
        cursor.val += 1
        let signedness : @native_types.Signedness = match mulh.opcode {
          Scalar(IntBinary(SignedMulHigh)) => Signed
          _ => Unsigned
        }
        let partner = { signedness, low_result: mul.results[0], high_result, }
        wide_multiply_partners[mul.id] = Some(partner)
        wide_multiply_partners[mulh.id] = Some(partner)
      }
    }
    if block.terminator is Some(terminator) {
      // Only these terminators absorb comparisons. Jump/return arguments and
      // br_table selectors still require an ordinary materialized value.
      match terminator {
        Branch(condition, _, _, _, _)
        | Brz(condition, _, _)
        | Brnz(condition, _, _) => branch_conditions[condition.id] = true
        _ => ()
      }
      each_terminator_value(terminator, record_terminator_use)
    }
  }
  {
    operand_buffer: [],
    supports_int_binary_immediate,
    supports_int_compare_immediate,
    supports_bit_test_immediate,
    supports_store_immediate,
    supports_xor_rotate,
    supports_multiply_accumulate,
    supports_mul_low32,
    supports_bitfield_ops,
    supports_shifted_add,
    supports_shifted_add_immediate,
    supports_unsigned_extend_add,
    supports_indexed_memory,
    supports_arbitrary_address_scale,
    supports_i64_indexed_memory,
    supports_and_not,
    supports_int_neg,
    supports_reference_compare_fusion,
    supports_float_branch_compare,
    supports_bit_test_branch,
    supports_bit_test_select,
    supports_vector_shift_immediate,
    folds_unsigned_index_into_memory,
    wide_multiply_partners,
    uses,
    consumers,
    branch_conditions,
    shared_consumers,
    constants,
    definitions,
    function,
    value_types,
    needs_gc_liveness: has_gc_references && has_gc_points,
    instruction_blocks,
    deferred,
    memory_consumers,
    memory_selection_computed,
    memory_selections,
  }
}

///|
fn memory_consumer_id(value : @milkir.Value, facts : SelectionFacts) -> Int32 {
  if facts.memory_consumers[value.id] != -2 {
    return facts.memory_consumers[value.id]
  }
  let direct_consumer = facts.consumers[value.id]
  let consumer_id = if facts.uses[value.id] == 1 && direct_consumer >= 0 {
    let instruction = facts.function.instruction_at(direct_consumer)
    if memory_access_width(instruction) is Some(_) {
      instruction.id
    } else if instruction.results is [result] {
      memory_consumer_id(result, facts)
    } else {
      -1
    }
  } else {
    -1
  }
  facts.memory_consumers[value.id] = consumer_id
  consumer_id
}

///|
fn selected_by_memory_address(
  value : @milkir.Value,
  facts : SelectionFacts,
) -> Bool {
  let consumer_id = facts.consumers[value.id]
  guard consumer_id >= 0 &&
    facts.function.instruction_by_id(consumer_id) is Some(consumer) else {
    return false
  }
  selected_by_memory_address_use(value, consumer, facts)
}

///|
fn MemoryAddressMatch::absorbs(
  self : MemoryAddressMatch,
  value : @milkir.Value,
) -> Bool {
  self.base != value &&
  self.index != Some(value) &&
  self.consumed.contains(value)
}

///|
fn selected_by_memory_address_use(
  value : @milkir.Value,
  consumer : @milkir.Inst,
  facts : SelectionFacts,
) -> Bool {
  let consumer_id = if memory_access_width(consumer) is Some(_) {
    consumer.id
  } else if consumer.results is [result] {
    memory_consumer_id(result, facts)
  } else {
    -1
  }
  guard consumer_id >= 0 &&
    facts.function.instruction_by_id(consumer_id) is Some(instruction) &&
    memory_selection(instruction, facts) is Some(selected) else {
    return false
  }
  // A value can feed both the selected address and the stored payload.
  // Following a single-use chain to a store does not prove that the chain
  // contributes to its address.
  if consumer_id == consumer.id {
    if consumer.opcode
      is Memory(
        Store(_)
        | StoreNarrow(_)
        | StoreAt(_, _)
        | StoreNarrowAt(_, _)
        | Vector(LoadLane(_, _) | StoreLane(_, _)),
      ) &&
      consumer.args[1] == value {
      return false
    }
  } else {
    guard consumer.results is [result] && selected.absorbs(result) else {
      return false
    }
  }
  selected.absorbs(value)
}

///|
fn fully_selected_by_memory_addresses(
  value : @milkir.Value,
  facts : SelectionFacts,
) -> Bool {
  if facts.uses[value.id] == 1 && facts.consumers[value.id] >= 0 {
    return selected_by_memory_address(value, facts)
  }
  guard facts.uses[value.id] > 1 &&
    facts.shared_consumers[value.id] is Some(consumers) else {
    return false
  }
  consumers.all(consumer => {
    guard consumer >= 0 &&
      facts.function.instruction_by_id(consumer) is Some(instruction) else {
      return false
    }
    selected_by_memory_address_use(value, instruction, facts)
  })
}

///|
fn memory_selection(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> MemoryAddressMatch? {
  if !facts.memory_selection_computed[instruction.id] {
    facts.memory_selection_computed[instruction.id] = true
    if instruction.opcode is Memory(Vector(_)) {
      facts.memory_selections[instruction.id] = select_vector_memory_address(
        facts,
        instruction.args[0],
      )
    } else if memory_access_width(instruction) is Some(width) &&
      instruction.scalar_memory_offset() is Some(offset) {
      facts.memory_selections[instruction.id] = select_memory_address(
        facts,
        instruction.args[0],
        offset,
        width,
      )
    }
  }
  facts.memory_selections[instruction.id]
}

///|
fn store_absorbs_constant_payload(
  instruction : @milkir.Inst,
  constant : @milkir.Value,
  facts : SelectionFacts,
) -> Bool {
  guard instruction.opcode
    is Memory(
      Store(I32 | I64)
      | StoreAt(I32 | I64, _)
      | StoreNarrow(_)
      | StoreNarrowAt(_, _),
    ) &&
    instruction.args.length() >= 2 &&
    instruction.args[1] == constant &&
    instruction.args[1].ty is (I32 | I64) &&
    memory_access_width(instruction) is Some(width) &&
    facts.constants[constant.id] is Some(bits) else {
    return false
  }
  (facts.supports_store_immediate)(width, bits)
}

///|
priv enum BitTestMaskFusion {
  NotFused
  RegisterBitTest
  ImmediateBitTest(@milkir.Value, @milkir.Value)
}

///|
fn bit_test_fusion_for_mask(
  masked : @milkir.Value,
  facts : SelectionFacts,
) -> BitTestMaskFusion {
  let match_condition_consumer = fn(cond : @milkir.Value) -> BitTestMaskFusion {
    let consumer = facts.consumers[cond.id]
    if consumer == -1 && facts.supports_bit_test_branch {
      return match select_branch_lowering(cond, facts) {
        Some(BitTestImmediate(input, selected_constant, _, _)) =>
          ImmediateBitTest(input, selected_constant)
        Some(BitTest(_, _, _)) => RegisterBitTest
        _ => NotFused
      }
    }
    if facts.uses[cond.id] == 1 &&
      consumer >= 0 &&
      facts.supports_bit_test_select &&
      facts.function.instruction_by_id(consumer) is Some(sel_inst) &&
      sel_inst.opcode is Scalar(Select) &&
      sel_inst.args.get(0) == Some(cond) {
      return match select_scalar_lowering(sel_inst, facts) {
        Some(BitTestImmediateSelect(input, selected_constant, _, _, _, _)) =>
          ImmediateBitTest(input, selected_constant)
        Some(BitTestSelect(_, _, _, _, _)) => RegisterBitTest
        _ => NotFused
      }
    }
    NotFused
  }
  let direct = match_condition_consumer(masked)
  if !(direct is NotFused) {
    return direct
  }
  if facts.uses[masked.id] == 1 &&
    facts.consumers[masked.id] >= 0 &&
    facts.function.instruction_by_id(facts.consumers[masked.id])
    is Some(cmp_inst) &&
    cmp_inst.opcode is Scalar(IntCompare(Eq | Ne)) &&
    cmp_inst.results is [condition] {
    return match_condition_consumer(condition)
  }
  NotFused
}

///|
fn consumer_selects_constant(
  constant : @milkir.Value,
  consumer_id : Int32,
  facts : SelectionFacts,
) -> Bool {
  guard consumer_id >= 0 &&
    facts.function.instruction_by_id(consumer_id) is Some(instruction) else {
    return false
  }
  if facts.wide_multiply_partners[instruction.id] is Some(_) {
    return false
  }
  // A folded product disappears, but multiply-add still consumes both
  // factors as register values. Its constant must retain its SSA definition.
  if instruction.opcode is Scalar(IntBinary(Mul)) &&
    instruction.results is [product] &&
    facts.uses[product.id] == 1 &&
    facts.consumers[product.id] >= 0 &&
    facts.function.instruction_by_id(facts.consumers[product.id])
    is Some(consumer) &&
    select_scalar_lowering(consumer, facts)
    is Some(MultiplyAccumulate(_, _, _, _)) {
    return false
  }
  // A folded bit-test `And` disappears too; when the fused bit-test requires a
  // register mask, the constant must keep its dominating SSA definition even if
  // an unfused `And` would have accepted an immediate.
  if instruction.opcode is Scalar(IntBinary(And)) &&
    instruction.results is [masked] {
    match bit_test_fusion_for_mask(masked, facts) {
      ImmediateBitTest(input, selected_constant) =>
        return selected_constant == constant && input != constant
      RegisterBitTest => return false
      NotFused => ()
    }
  }
  // Test the actual selected recipe. A fused shifted add or multiply-add may
  // require a register even when the unfused operation accepts an immediate.
  let absorbed = match select_scalar_lowering(instruction, facts) {
    Some(
      CompareImmediate(input, _, _)
      | IntUnary(input, _)
      | IntImmediate(input, _, _)
      | IntBinaryMask(input, _)
      | ShiftImmediate(input, _, _)
      | LowBitsShiftedLeft(input, _, _),
    ) => input != constant
    Some(
      CompareSelect(CompareImmediate(input, selected_constant, _, _), yes, no),
    ) =>
      selected_constant == constant &&
      input != constant &&
      yes != constant &&
      no != constant
    Some(AddShiftedLeftImmediate(base, index, _, _)) =>
      base != constant && index != constant
    _ => false
  }
  if absorbed {
    return true
  }
  if facts.supports_vector_shift_immediate &&
    instruction.opcode is Vector(IntShift(_, _)) &&
    instruction.args is [vec, count] &&
    count == constant &&
    vec != constant {
    return true
  }
  if instruction.opcode is Scalar(IntCompare(_)) &&
    instruction.results is [condition] {
    if facts.consumers[condition.id] == -1 {
      match select_branch_lowering(condition, facts) {
        Some(Int(CompareImmediate(input, selected_constant, _, _))) if selected_constant ==
          constant &&
          input != constant => return true
        Some(BitTest(_, _, _) | BitTestImmediate(_, _, _, _)) if instruction.args
          is [cmp_l, cmp_r] &&
          !(cmp_l == constant && cmp_r == constant) => return true
        _ => ()
      }
    } else if facts.uses[condition.id] == 1 &&
      facts.consumers[condition.id] >= 0 &&
      facts.function.instruction_by_id(facts.consumers[condition.id])
      is Some(sel_inst) &&
      sel_inst.opcode is Scalar(Select) &&
      sel_inst.args.get(0) == Some(condition) &&
      instruction.args is [cmp_l, cmp_r] &&
      !(cmp_l == constant && cmp_r == constant) &&
      select_scalar_lowering(sel_inst, facts)
      is Some(
        BitTestSelect(_, _, _, _, _)
        | BitTestImmediateSelect(_, _, _, _, _, _),
      ) {
      return true
    }
  }
  if store_absorbs_constant_payload(instruction, constant, facts) {
    let mut other_uses_absorbed = true
    for index, arg in instruction.args {
      if index != 1 && arg == constant {
        other_uses_absorbed = other_uses_absorbed &&
          memory_selection(instruction, facts) is Some(selected) &&
          selected.absorbs(constant)
      }
    }
    return other_uses_absorbed
  }
  selected_by_memory_address_use(constant, instruction, facts)
}

///|
fn constant_is_fully_selected(
  constant : @milkir.Value,
  facts : SelectionFacts,
) -> Bool {
  if facts.uses[constant.id] == 1 && facts.consumers[constant.id] != -2 {
    return consumer_selects_constant(
      constant,
      facts.consumers[constant.id],
      facts,
    )
  }
  guard facts.uses[constant.id] > 1 &&
    facts.shared_consumers[constant.id] is Some(consumers) else {
    return false
  }
  consumers.all(consumer => consumer_selects_constant(constant, consumer, facts))
}

///|
fn should_defer_instruction(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> Bool {
  if facts.deferred[instruction.id] is Some(deferred) {
    return deferred
  }
  let deferred = compute_should_defer_instruction(instruction, facts)
  facts.deferred[instruction.id] = Some(deferred)
  deferred
}

///|
fn consumer_absorbs_shared_shift(
  shifted : @milkir.Value,
  consumer_id : Int32,
  facts : SelectionFacts,
) -> Bool {
  guard consumer_id >= 0 &&
    facts.function.instruction_by_id(consumer_id) is Some(user) else {
    return false
  }
  if selected_by_memory_address_use(shifted, user, facts) {
    return true
  }
  if user.opcode is Scalar(IntBinary(Add)) {
    if facts.uses[user.results[0].id] == 1 &&
      facts.supports_shifted_add_immediate &&
      facts.consumers[user.results[0].id] >= 0 &&
      facts.function.instruction_by_id(facts.consumers[user.results[0].id])
      is Some(outer) &&
      outer.opcode is Scalar(IntBinary(Add | Sub)) &&
      select_scalar_lowering(outer, facts)
      is Some(AddShiftedLeftImmediate(base, index, _, _)) &&
      base != shifted &&
      index != shifted {
      return true
    }
    if select_scalar_lowering(user, facts)
      is Some(AddShifted(accumulator, input, _, false)) &&
      accumulator != shifted &&
      input != shifted {
      return true
    }
  }
  false
}

///|
fn compute_should_defer_instruction(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> Bool {
  guard instruction.results is [result] else { return false }
  if instruction.opcode is Vector(Bitwise(Not)) {
    return vector_not_is_fully_selected(result, facts)
  }
  if instruction.opcode is Scalar(IntConst(bits)) {
    if is_gc_reference_type(result.ty) && bits != 0L {
      return false
    }
    return constant_is_fully_selected(result, facts)
  }
  guard result.ty is (I32 | I64) else { return false }
  if instruction.opcode is Scalar(Convert(Bitcast)) &&
    instruction.args is [source] &&
    source.ty is Ptr &&
    result.ty is I64 {
    return fully_selected_by_memory_addresses(result, facts)
  }
  if instruction.opcode is Scalar(Convert(UnsignedExtend)) &&
    instruction.args is [source] &&
    source.ty is I32 &&
    result.ty is I64 {
    if facts.uses[result.id] == 1 &&
      facts.consumers[result.id] >= 0 &&
      facts.function.instruction_by_id(facts.consumers[result.id]) is Some(user) &&
      user.opcode is Scalar(IntBinary(Add)) &&
      select_scalar_lowering(user, facts) is Some(AddUnsignedI32(base, _)) &&
      base != result {
      return true
    }
    return fully_selected_by_memory_addresses(result, facts)
  }
  if facts.uses[result.id] > 1 &&
    facts.supports_shifted_add &&
    constant_shift_1_to_3(instruction, facts.constants) is Some(_) &&
    facts.shared_consumers[result.id] is Some(consumers) {
    return consumers.all(consumer => {
      consumer_absorbs_shared_shift(result, consumer, facts)
    })
  }
  guard facts.uses[result.id] == 1 else { return false }
  match instruction.opcode {
    Scalar(IntBinary(Add)) =>
      if selected_by_memory_address(result, facts) {
        true
      } else if facts.supports_shifted_add_immediate &&
        facts.consumers[result.id] >= 0 &&
        facts.function.instruction_by_id(facts.consumers[result.id])
        is Some(user) &&
        user.opcode is Scalar(IntBinary(Add | Sub)) &&
        !should_defer_instruction(user, facts) {
        select_scalar_lowering(user, facts)
        is Some(AddShiftedLeftImmediate(base, index, _, _)) &&
        base != result &&
        index != result
      } else {
        false
      }
    Scalar(IntBinary(And)) =>
      !(bit_test_fusion_for_mask(result, facts) is NotFused) ||
      (
        facts.supports_mul_low32 &&
        result.ty is I64 &&
        facts.consumers[result.id] >= 0 &&
        facts.function.instruction_at(facts.consumers[result.id])
        is { opcode: Scalar(IntBinary(Mul)), results: [product], .. } &&
        // In (a*b) + (c*d) only the fused product loses its masks.
        multiply_consumer_selection(product, facts)
        is Some(AddLow32Product(acc, _, _, _)) &&
        acc != product
      )
    Scalar(IntBinary(Mul)) =>
      if facts.wide_multiply_partners[instruction.id] is Some(_) {
        false
      } else {
        multiply_consumer_selection(result, facts)
        is Some(MultiplyAccumulate(_, _, _, _) | AddLow32Product(_, _, _, _)) ||
        selected_by_memory_address(result, facts)
      }
    Scalar(IntBinary(RotateLeft | RotateRight)) => {
      let consumer = facts.consumers[result.id]
      facts.supports_xor_rotate &&
      consumer >= 0 &&
      facts.function.instruction_by_id(consumer) is Some(user) &&
      user.opcode is Scalar(IntBinary(Xor)) &&
      select_scalar_lowering(user, facts) is Some(XorRotated(other, _, _)) &&
      other != result
    }
    Scalar(IntBinary(ShiftLeft | UnsignedShiftRight)) => {
      let composite = match facts.consumers[result.id] {
        consumer_id if consumer_id >= 0 =>
          select_scalar_lowering(
            facts.function.instruction_at(consumer_id),
            facts,
          )
          is Some(AddShifted(_, _, _, _) | LowBitsShiftedLeft(_, _, _))
        _ => false
      }
      composite ||
      (
        instruction.opcode is Scalar(IntBinary(ShiftLeft)) &&
        selected_by_memory_address(result, facts)
      )
    }
    Scalar(FloatCompare(_)) =>
      facts.consumers[result.id] == -1 &&
      select_branch_lowering(result, facts) is Some(_)
    Scalar(IntCompare(_)) => {
      let consumer = facts.consumers[result.id]
      if consumer >= 0 &&
        facts.function.instruction_by_id(consumer) is Some(user) &&
        user.opcode is Scalar(Select) &&
        user.args.get(0) == Some(result) {
        select_scalar_lowering(user, facts)
        is Some(
          CompareSelect(_, _, _)
          | BitTestSelect(_, _, _, _, _)
          | BitTestImmediateSelect(_, _, _, _, _, _),
        )
      } else {
        consumer == -1 && select_branch_lowering(result, facts) is Some(_)
      }
    }
    Scalar(IntUnary(Not)) => {
      let consumer = facts.consumers[result.id]
      facts.supports_and_not &&
      consumer >= 0 &&
      facts.function.instruction_by_id(consumer) is Some(user) &&
      user.opcode is Scalar(IntBinary(And)) &&
      select_scalar_lowering(user, facts) is Some(AndNot(other, _)) &&
      other != result
    }
    Scalar(Convert(UnsignedExtend)) => false
    Scalar(Convert(Bitcast)) =>
      instruction.args is [source] &&
      source.ty is Ptr &&
      result.ty is I64 &&
      selected_by_memory_address(result, facts)
    Scalar(IntConst(_)) => abort("integer constants are handled above")
    _ => false
  }
}

///|
fn multiply_consumer_selection(
  product : @milkir.Value,
  facts : SelectionFacts,
) -> ScalarSelection? {
  let consumer = facts.consumers[product.id]
  guard consumer >= 0 else { return None }
  select_scalar_lowering(facts.function.instruction_at(consumer), facts)
}

///|
// Move the scale from one masked factor to the product. Modulo 2^64
// multiplication permits this only after preserving the exact input field.
fn low_word_factor(
  value : @milkir.Value,
  facts : SelectionFacts,
) -> (@milkir.Value, Int32)? {
  guard facts.uses[value.id] == 1 &&
    facts.definitions[value.id]
    is Some({ opcode: Scalar(IntBinary(And)), args: [a, b], .. }) else {
    return None
  }
  let (input, mask) = match (facts.constants[a.id], facts.constants[b.id]) {
    (None, Some(mask)) => (a, mask)
    (Some(mask), None) => (b, mask)
    _ => return None
  }
  if mask == 0xffffffffUL {
    return Some((input, 0))
  }
  guard select_low_bits_shift(input, mask, facts)
    is Some(LowBitsShiftedLeft(source, 32, shift)) else {
    return None
  }
  Some((source, shift))
}

///|
fn select_multiply_add(
  accumulator : @milkir.Value,
  product : @milkir.Value,
  facts : SelectionFacts,
  subtract~ : Bool = false,
) -> ScalarSelection? {
  guard facts.uses[product.id] == 1 else { return None }
  guard facts.definitions[product.id] is Some(multiply) else { return None }
  guard multiply.opcode is Scalar(IntBinary(Mul)) &&
    facts.wide_multiply_partners[multiply.id] is None else {
    return None
  }
  guard multiply.args is [first, second] else { return None }
  if facts.supports_mul_low32 &&
    facts.supports_shifted_add &&
    !subtract &&
    product.ty is I64 &&
    low_word_factor(first, facts) is Some((left, a)) &&
    low_word_factor(second, facts) is Some((right, b)) &&
    a + b > 0 &&
    a + b < 64 {
    return Some(AddLow32Product(accumulator, left, right, a + b))
  }
  Some(MultiplyAccumulate(accumulator, first, second, subtract))
}

///|
fn select_and_not(
  other : @milkir.Value,
  complement : @milkir.Value,
  facts : SelectionFacts,
) -> ScalarSelection? {
  guard facts.uses[complement.id] == 1 &&
    facts.definitions[complement.id] is Some(not_inst) &&
    not_inst.opcode is Scalar(IntUnary(Not)) &&
    not_inst.args is [inverted] else {
    return None
  }
  Some(AndNot(other, inverted))
}

///|
fn select_xor_rotate(
  other : @milkir.Value,
  rotated : @milkir.Value,
  facts : SelectionFacts,
) -> ScalarSelection? {
  guard facts.uses[rotated.id] == 1 &&
    facts.definitions[rotated.id] is Some(rotate) &&
    rotate.opcode is Scalar(IntBinary(RotateLeft | RotateRight)) &&
    rotate.args is [input, amount] &&
    facts.constants[amount.id] is Some(bits) else {
    return None
  }
  let mask = if rotated.ty is I32 { 31UL } else { 63UL }
  let right = if rotate.opcode is Scalar(IntBinary(RotateLeft)) {
    0UL - bits
  } else {
    bits
  }
  Some(XorRotated(other, input, (right & mask).to_int()))
}

///|
fn select_shifted_add(
  accumulator : @milkir.Value,
  shifted : @milkir.Value,
  facts : SelectionFacts,
) -> ScalarSelection? {
  guard facts.definitions[shifted.id] is Some(shift) else { return None }
  guard shift.opcode is Scalar(IntBinary(ShiftLeft | UnsignedShiftRight)) else {
    return None
  }
  guard shift.args is [input, amount] else { return None }
  guard facts.constants[amount.id] is Some(bits) else { return None }
  let width = if shifted.ty is I32 { 32UL } else { 64UL }
  let shift_amount = (bits % width).to_int()
  let can_share = facts.supports_shifted_add &&
    shift.opcode is Scalar(IntBinary(ShiftLeft)) &&
    shift_amount >= 1 &&
    shift_amount <= 3 &&
    accumulator != shifted
  guard facts.uses[shifted.id] == 1 || can_share else { return None }
  Some(
    AddShifted(
      accumulator,
      input,
      shift_amount,
      shift.opcode is Scalar(IntBinary(UnsignedShiftRight)),
    ),
  )
}

///|
fn signed_disp32_for_type(ty : @milkir.Type, bits : UInt64) -> Int32? {
  if ty is I32 {
    let disp = (bits & 0xFFFFFFFFUL).to_uint().reinterpret_as_int()
    if disp != 0 {
      Some(disp)
    } else {
      None
    }
  } else if ty is I64 {
    let signed = bits.reinterpret_as_int64()
    if signed != 0L && signed >= -0x80000000L && signed <= 0x7FFFFFFFL {
      Some(signed.to_int())
    } else {
      None
    }
  } else {
    None
  }
}

///|
fn select_shifted_add_immediate(
  inner : @milkir.Value,
  disp_bits : UInt64,
  ty : @milkir.Type,
  facts : SelectionFacts,
) -> ScalarSelection? {
  guard signed_disp32_for_type(ty, disp_bits) is Some(disp) else { return None }
  guard facts.uses[inner.id] == 1 &&
    facts.definitions[inner.id] is Some(add_inst) &&
    add_inst.opcode is Scalar(IntBinary(Add)) &&
    add_inst.args is [first, second] else {
    return None
  }
  let matched = match select_shifted_add(first, second, facts) {
    Some(AddShifted(base, index, shift, false)) if shift >= 1 && shift <= 3 =>
      Some((base, index, shift))
    _ =>
      match select_shifted_add(second, first, facts) {
        Some(AddShifted(base, index, shift, false)) if shift >= 1 && shift <= 3 =>
          Some((base, index, shift))
        _ => None
      }
  }
  match matched {
    Some((base, index, shift)) =>
      Some(AddShiftedLeftImmediate(base, index, shift, disp))
    None => None
  }
}

///|
fn select_low_bits_shift(
  shifted : @milkir.Value,
  mask : UInt64,
  facts : SelectionFacts,
) -> ScalarSelection? {
  guard facts.uses[shifted.id] == 1 &&
    facts.definitions[shifted.id] is Some(shift) &&
    shift.opcode is Scalar(IntBinary(ShiftLeft)) &&
    shift.args is [input, amount] &&
    facts.constants[amount.id] is Some(bits) else {
    return None
  }
  let width = if shifted.ty is I32 { 32 } else { 64 }
  let amount = (bits % width.to_uint64()).to_int()
  guard amount > 0 else { return None }
  let mask = if width == 32 { mask & 0xFFFFFFFFUL } else { mask }
  guard (mask & ((1UL << amount) - 1UL)) == 0UL else { return None }
  let field = mask >> amount
  guard field != 0UL && (field & (field + 1UL)) == 0UL else { return None }
  Some(LowBitsShiftedLeft(input, 64 - field.clz(), amount))
}

///|
fn select_bit_test_operands(
  left : @milkir.Value,
  right : @milkir.Value,
  nonzero : Bool,
  yes : @milkir.Value,
  no : @milkir.Value,
  facts : SelectionFacts,
) -> ScalarSelection {
  let ty = lower_type(left.ty)
  if facts.constants[right.id] is Some(bits) &&
    (facts.supports_bit_test_immediate)(ty, bits) {
    return BitTestImmediateSelect(left, right, bits, nonzero, yes, no)
  }
  if facts.constants[left.id] is Some(bits) &&
    (facts.supports_bit_test_immediate)(ty, bits) {
    return BitTestImmediateSelect(right, left, bits, nonzero, yes, no)
  }
  BitTestSelect(left, right, nonzero, yes, no)
}

///|
fn select_scalar_lowering(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> ScalarSelection? {
  if instruction.opcode is Scalar(Select) &&
    instruction.args is [condition, yes, no] &&
    yes.ty is (I32 | I64 | Ptr | Ref | CallableRef | OpaqueRef) &&
    facts.uses[condition.id] == 1 &&
    facts.definitions[condition.id] is Some(cond_def) &&
    facts.instruction_blocks[cond_def.id] ==
    facts.instruction_blocks[instruction.id] {
    if facts.supports_bit_test_select {
      if cond_def.opcode is Scalar(IntBinary(And)) &&
        cond_def.args is [left, right] &&
        yes != condition &&
        no != condition {
        return Some(select_bit_test_operands(left, right, true, yes, no, facts))
      }
      if cond_def.opcode is Scalar(IntCompare(Eq | Ne)) &&
        cond_def.args is [cmp_l, cmp_r] {
        let masked_opt = if facts.constants[cmp_r.id] == Some(0UL) {
          Some(cmp_l)
        } else if facts.constants[cmp_l.id] == Some(0UL) {
          Some(cmp_r)
        } else {
          None
        }
        if masked_opt is Some(masked) &&
          facts.uses[masked.id] == 1 &&
          facts.definitions[masked.id] is Some(and_inst) &&
          facts.instruction_blocks[and_inst.id] ==
          facts.instruction_blocks[instruction.id] &&
          and_inst.opcode is Scalar(IntBinary(And)) &&
          and_inst.args is [left, right] &&
          yes != masked &&
          no != masked &&
          yes != condition &&
          no != condition {
          let nonzero = cond_def.opcode is Scalar(IntCompare(Ne))
          return Some(
            select_bit_test_operands(left, right, nonzero, yes, no, facts),
          )
        }
      }
    }
    if (
        yes.ty is (I32 | I64) ||
        (
          facts.supports_reference_compare_fusion &&
          yes.ty is (Ptr | Ref | CallableRef | OpaqueRef)
        )
      ) &&
      select_comparison(
        cond_def,
        facts.constants,
        facts.supports_reference_compare_fusion,
        facts.supports_int_compare_immediate,
      )
      is Some(comparison) {
      return Some(CompareSelect(comparison, yes, no))
    }
  }
  if facts.supports_bitfield_ops &&
    instruction.opcode is Scalar(IntBinary(And)) &&
    instruction.results is [_] &&
    instruction.args is [left, right] {
    if facts.constants[right.id] is Some(mask) &&
      select_low_bits_shift(left, mask, facts) is Some(selected) {
      return Some(selected)
    }
    if facts.constants[left.id] is Some(mask) &&
      select_low_bits_shift(right, mask, facts) is Some(selected) {
      return Some(selected)
    }
  }
  if facts.supports_and_not &&
    instruction.opcode is Scalar(IntBinary(And)) &&
    instruction.results is [_] &&
    instruction.args is [left, right] {
    if select_and_not(left, right, facts) is Some(selected) {
      return Some(selected)
    }
    if select_and_not(right, left, facts) is Some(selected) {
      return Some(selected)
    }
  }
  if facts.supports_xor_rotate &&
    instruction.opcode is Scalar(IntBinary(Xor)) &&
    instruction.args is [left, right] {
    if select_xor_rotate(left, right, facts) is Some(selection) {
      return Some(selection)
    }
    if select_xor_rotate(right, left, facts) is Some(selection) {
      return Some(selection)
    }
  }
  if facts.supports_multiply_accumulate &&
    instruction.opcode is Scalar(IntBinary(Sub)) &&
    instruction.results is [_] &&
    instruction.args is [left, right] &&
    select_multiply_add(left, right, facts, subtract=true) is Some(selected) {
    return Some(selected)
  }
  if facts.supports_shifted_add_immediate &&
    instruction.opcode is Scalar(IntBinary(Sub)) &&
    instruction.results is [sub_res] &&
    instruction.args is [left, right] &&
    facts.constants[right.id] is Some(bits) &&
    select_shifted_add_immediate(left, 0UL - bits, sub_res.ty, facts)
    is Some(selected) {
    return Some(selected)
  }
  if instruction.opcode is Scalar(IntBinary(Add)) &&
    instruction.results is [add_res] &&
    instruction.args is [left, right] {
    if facts.supports_shifted_add_immediate {
      if facts.constants[right.id] is Some(bits) &&
        select_shifted_add_immediate(left, bits, add_res.ty, facts)
        is Some(selected) {
        return Some(selected)
      }
      if facts.constants[left.id] is Some(bits) &&
        select_shifted_add_immediate(right, bits, add_res.ty, facts)
        is Some(selected) {
        return Some(selected)
      }
    }
    if facts.supports_unsigned_extend_add && left.ty is I64 {
      let block = facts.instruction_blocks[instruction.id]
      if single_use_extended_index(right, block, facts) is Some(index) {
        return Some(AddUnsignedI32(left, index))
      }
      if single_use_extended_index(left, block, facts) is Some(index) {
        return Some(AddUnsignedI32(right, index))
      }
    }
    if facts.supports_multiply_accumulate {
      match select_multiply_add(left, right, facts) {
        Some(selection) => return Some(selection)
        None =>
          match select_multiply_add(right, left, facts) {
            Some(selection) => return Some(selection)
            None => ()
          }
      }
    }
    if facts.supports_shifted_add {
      match select_shifted_add(left, right, facts) {
        Some(selection) => return Some(selection)
        None =>
          match select_shifted_add(right, left, facts) {
            Some(selection) => return Some(selection)
            None => ()
          }
      }
    }
  }
  select_scalar_instruction(
    instruction,
    facts.constants,
    facts.supports_int_neg,
    facts.supports_reference_compare_fusion,
    facts.supports_int_binary_immediate,
    facts.supports_int_compare_immediate,
  )
}

///|
// Both value and branch consumers share operand matching and condition reversal.
// Branches retain their existing materialization fallback for any constant;
// value consumers only absorb constants accepted by the target.
fn select_comparison(
  instruction : @milkir.Inst,
  constants : FixedArray[UInt64?],
  supports_reference_compare_fusion : Bool,
  accepts_immediate : (@native_types.ValueType, UInt64) -> Bool,
) -> ComparisonSelection? {
  guard instruction.opcode is Scalar(IntCompare(comparison)) else {
    return None
  }
  guard instruction.args is [left, right] else { return None }
  let valid_types = left.ty == right.ty &&
    (
      left.ty is (I32 | I64) ||
      (
        supports_reference_compare_fusion &&
        left.ty is (Ptr | Ref | CallableRef | OpaqueRef) &&
        comparison is (Eq | Ne)
      )
    )
  guard valid_types else { return None }
  let condition = lower_int_comparison(comparison)
  if constants[right.id] is Some(bits) &&
    accepts_immediate(lower_type(left.ty), bits) {
    return Some(CompareImmediate(left, right, bits, condition))
  }
  if constants[left.id] is Some(bits) &&
    accepts_immediate(lower_type(right.ty), bits) {
    return Some(
      CompareImmediate(right, left, bits, swapped_comparison(condition)),
    )
  }
  Some(Compare(left, right, condition))
}

///|
fn select_branch_lowering(
  condition : @milkir.Value,
  facts : SelectionFacts,
) -> BranchSelection? {
  guard facts.uses[condition.id] == 1 && facts.branch_conditions[condition.id] else {
    return None
  }
  guard facts.definitions[condition.id] is Some(instruction) else {
    return None
  }
  if facts.supports_float_branch_compare &&
    instruction.opcode is Scalar(FloatCompare(cc)) &&
    instruction.args is [left, right] {
    return Some(Float(left, right, lower_float_comparison(cc)))
  }
  if facts.supports_bit_test_branch {
    if instruction.opcode is Scalar(IntBinary(And)) &&
      instruction.args is [left, right] {
      if facts.constants[right.id] is Some(bits) {
        return Some(BitTestImmediate(left, right, bits, true))
      }
      if facts.constants[left.id] is Some(bits) {
        return Some(BitTestImmediate(right, left, bits, true))
      }
      return Some(BitTest(left, right, true))
    }
    if instruction.opcode is Scalar(IntCompare(Eq | Ne)) &&
      instruction.args is [cmp_l, cmp_r] {
      let masked_opt = if facts.constants[cmp_r.id] == Some(0UL) {
        Some(cmp_l)
      } else if facts.constants[cmp_l.id] == Some(0UL) {
        Some(cmp_r)
      } else {
        None
      }
      if masked_opt is Some(masked) &&
        facts.uses[masked.id] == 1 &&
        facts.definitions[masked.id] is Some(and_inst) &&
        and_inst.opcode is Scalar(IntBinary(And)) &&
        and_inst.args is [left, right] {
        let nonzero = instruction.opcode is Scalar(IntCompare(Ne))
        if facts.constants[right.id] is Some(bits) {
          return Some(BitTestImmediate(left, right, bits, nonzero))
        }
        if facts.constants[left.id] is Some(bits) {
          return Some(BitTestImmediate(right, left, bits, nonzero))
        }
        return Some(BitTest(left, right, nonzero))
      }
    }
  }
  select_comparison(
    instruction,
    facts.constants,
    facts.supports_reference_compare_fusion,
    fn(ty, bits) {
      if ty is (Ptr64 | GcRef64) {
        facts.supports_reference_compare_fusion && bits == 0UL
      } else {
        true
      }
    },
  ).map(cmp => Int(cmp))
}
