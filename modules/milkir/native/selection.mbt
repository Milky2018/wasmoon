///|
priv struct MemoryAddressSelection {
  base : @milkir.Value
  index : @milkir.Value?
  shift : Int32
  offset : UInt64
}

///|
priv struct MemoryAddressMatch {
  selection : MemoryAddressSelection
  consumed : Array[@milkir.Value]
}

///|
priv enum ScalarSelection {
  CompareSelect(
    @milkir.Value,
    @milkir.Value,
    @lowering.IntComparison,
    @milkir.Value,
    @milkir.Value,
  )
  CompareImmediate(@milkir.Value, @lowering.IntComparison, UInt64)
  IntImmediate(@milkir.Value, @lowering.IntBinaryOp, UInt64)
  IntBinaryMask(@milkir.Value, UInt64)
  ShiftImmediate(@milkir.Value, @lowering.IntBinaryOp, Int32)
  MultiplyAccumulate(@milkir.Value, @milkir.Value, @milkir.Value, Bool)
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
  supports_xor_rotate : Bool
  supports_multiply_accumulate : Bool
  supports_bitfield_ops : Bool
  supports_shifted_add : Bool
  supports_shifted_add_immediate : Bool
  supports_unsigned_extend_add : Bool
  supports_indexed_memory : Bool
  supports_and_not : Bool
  folds_unsigned_index_into_memory : Bool
  wide_multiply_partners : Array[WideMultiplyPartner?]
  uses : Array[Int32]
  consumers : Array[Int32]
  branch_conditions : Array[Bool]
  shared_consumers : Array[Array[Int32]?]
  constants : Array[UInt64?]
  definitions : Array[@milkir.Inst?]
  function : @milkir.Function
  value_types : Array[@native_types.ValueType?]
  needs_gc_liveness : Bool
  instruction_blocks : Array[Int32]
  deferred : Array[Bool?]
  memory_consumers : Array[Int32]
  memory_selection_computed : Array[Bool]
  memory_selections : Array[MemoryAddressMatch?]
}

///|
fn scalar_definition(
  definitions : Array[@milkir.Inst?],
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
) -> (@milkir.Value, Int32, UInt64, Array[@milkir.Value])? {
  // Indexed addressing widens its i32 operand before shifting. Keep any
  // arithmetic inside the original i32 expression at its wrapping width.
  if select_pointer_index(facts, value, width) is Some((index, shift, consumed)) {
    return Some((index, shift, 0UL, consumed))
  }
  guard scalar_definition(facts.definitions, value) is Some(instruction) else {
    return None
  }
  guard instruction.opcode is Scalar(IntBinary(Add)) else { return None }
  guard instruction.args is [left, right] else { return None }
  let selected = match facts.constants[right.id] {
    Some(offset) => Some((left, right, offset))
    None =>
      match facts.constants[left.id] {
        Some(offset) => Some((right, left, offset))
        None => None
      }
  }
  guard selected is Some((extended, constant, offset)) else { return None }
  guard select_pointer_index(facts, extended, width)
    is Some((index, shift, folded)) else {
    return None
  }
  Some((index, shift, offset, [value, constant, ..folded]))
}

///|
fn select_pointer_index(
  facts : SelectionFacts,
  offset : @milkir.Value,
  width : @native_types.AccessWidth,
) -> (@milkir.Value, Int32, Array[@milkir.Value])? {
  if extended_i32_source(facts, offset) is Some(index) {
    return Some((index, 0, [offset]))
  }
  let shift = natural_memory_shift(width)
  guard shift > 0 &&
    scalar_definition(facts.definitions, offset) is Some(inst) &&
    facts.wide_multiply_partners[inst.id] is None &&
    inst.args is [left, right] else {
    return None
  }
  let scale = 1UL << shift
  let (extended, scale_value) = match inst.opcode {
    Scalar(IntBinary(ShiftLeft)) if facts.constants[right.id] ==
      Some(shift.to_uint64()) => (left, right)
    Scalar(IntBinary(Mul)) if facts.constants[right.id] == Some(scale) =>
      (left, right)
    Scalar(IntBinary(Mul)) if facts.constants[left.id] == Some(scale) =>
      (right, left)
    _ => return None
  }
  extended_i32_source(facts, extended).map(index => {
    (index, shift, [offset, extended, scale_value])
  })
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
  let selected = if pointer_source(facts, base) is Some(pointer) {
    let consumed = match operand {
      Some(v) => [v]
      None => []
    }
    if pointer != base {
      consumed.push(base)
    }
    Some(
      (
        { base: pointer, index: None, shift: 0, offset: static_offset, },
        consumed,
      ),
    )
  } else {
    if !facts.supports_indexed_memory {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    guard scalar_definition(facts.definitions, base) is Some(add) else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    guard add.opcode is Scalar(IntBinary(Add)) else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    guard add.args is [left, right] else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    let parts = match pointer_source(facts, left) {
      Some(pointer) =>
        select_index_and_offset(facts, right, width).map(selected => {
          (pointer, left, selected)
        })
      None =>
        match pointer_source(facts, right) {
          Some(pointer) =>
            select_index_and_offset(facts, left, width).map(selected => {
              (pointer, right, selected)
            })
          None => None
        }
    }
    guard parts is Some((pointer, pointer_bits, selected)) else {
      return direct_i64_memory_address(base, operand, static_offset)
    }
    let (index, shift, dynamic_offset, consumed_index) = selected
    let consumed = [base]
    if operand is Some(offset) {
      consumed.push(offset)
    }
    if pointer_bits != pointer {
      consumed.push(pointer_bits)
    }
    consumed.append(consumed_index)
    Some(
      (
        {
          base: pointer,
          index: Some(index),
          shift,
          offset: static_offset + dynamic_offset,
        },
        consumed,
      ),
    )
  }
  guard selected is Some((selection, consumed)) else { return None }
  if consumed.any(value => {
      !memory_address_value_is_free(value, facts) && facts.uses[value.id] != 1
    }) {
    direct_i64_memory_address(base, operand, static_offset)
  } else {
    Some({ selection, consumed, })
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
  if base != pointer {
    consumed.push(base)
  }
  guard consumed.all(value => {
    memory_address_value_is_free(value, facts) || facts.uses[value.id] == 1
  }) else {
    return None
  }
  Some({
    selection: {
      base: pointer,
      index: Some(index),
      shift,
      offset: displacement,
    },
    consumed,
  })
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
    _ => false
  }
}

///|
fn direct_i64_memory_address(
  base : @milkir.Value,
  operand : @milkir.Value?,
  static_offset : UInt64,
) -> MemoryAddressMatch? {
  if base.ty is I64 {
    Some({
      selection: { base, index: None, shift: 0, offset: static_offset, },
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
  constants : Array[UInt64?],
  supports_int_binary_immediate : (
    @lowering.IntBinaryOp,
    @native_types.ValueType,
    UInt64,
  ) -> Bool,
  supports_int_compare_immediate : (@native_types.ValueType, UInt64) -> Bool,
) -> ScalarSelection? {
  if instruction.opcode is Scalar(IntCompare(_)) {
    return match
      select_comparison(instruction, constants, supports_int_compare_immediate) {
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
) -> Bool {
  // The defining block may come later in storage order. The SSA arena already
  // knows the definition, even during the first visit to a shared consumer.
  match function.defining_inst(value) {
    Some(definition) =>
      match definition.opcode {
        Scalar(IntConst(_)) => true
        Vector(Bitwise(Not)) => true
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
  supports_xor_rotate : Bool,
  supports_multiply_accumulate : Bool,
  supports_bitfield_ops : Bool,
  supports_shifted_add : Bool,
  supports_shifted_add_immediate : Bool,
  supports_unsigned_extend_add : Bool,
  supports_indexed_memory : Bool,
  supports_wide_multiply : Bool,
  supports_and_not : Bool,
  parameter_types : Array[@native_types.ValueType],
  root_free_extension : (@milkir.ExtOp) -> Bool,
  folds_unsigned_index_into_memory : Bool,
  supports_int_binary_immediate : (
    @lowering.IntBinaryOp,
    @native_types.ValueType,
    UInt64,
  ) -> Bool,
  supports_int_compare_immediate : (@native_types.ValueType, UInt64) -> Bool,
) -> SelectionFacts {
  let wide_multiply_partners : Array[WideMultiplyPartner?] = Array::make(
    function.next_inst_id,
    None,
  )
  let uses = Array::make(function.next_value_id, 0)
  let consumers = Array::make(function.next_value_id, -2)
  let branch_conditions = Array::make(function.next_value_id, false)
  let shared_consumers : Array[Array[Int32]?] = Array::make(
    function.next_value_id,
    None,
  )
  let constants : Array[UInt64?] = Array::make(function.next_value_id, None)
  let definitions : Array[@milkir.Inst?] = Array::make(
    function.next_value_id,
    None,
  )
  let instruction_blocks = Array::make(function.next_inst_id, -1)
  let deferred : Array[Bool?] = Array::make(function.next_inst_id, None)
  let memory_consumers = Array::make(function.next_value_id, -2)
  let memory_selection_computed = Array::make(function.next_inst_id, false)
  let memory_selections : Array[MemoryAddressMatch?] = Array::make(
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
          function, value, folds_unsigned_index_into_memory,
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
  for block in function.blocks {
    for parameter in block.params {
      value_types[parameter.0.id] = Some(lower_type(parameter.1))
      has_gc_references = has_gc_references || is_gc_reference_type(parameter.1)
    }
    let block_muls : Array[@milkir.Inst] = []
    let block_mulhs : Array[@milkir.Inst] = []
    for instruction_id in function.block_instruction_ids(block) {
      let instruction = function.instruction_by_id(instruction_id).unwrap()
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
      for value in terminator_values(terminator) {
        record_use(value, -1)
      }
    }
  }
  {
    operand_buffer: [],
    supports_int_binary_immediate,
    supports_int_compare_immediate,
    supports_xor_rotate,
    supports_multiply_accumulate,
    supports_bitfield_ops,
    supports_shifted_add,
    supports_shifted_add_immediate,
    supports_unsigned_extend_add,
    supports_indexed_memory,
    supports_and_not,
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
    let instruction = facts.function.instruction_by_id(direct_consumer).unwrap()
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
  self.selection.base != value &&
  self.selection.index != Some(value) &&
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
      is Memory(Store(_) | StoreNarrow(_) | StoreAt(_, _) | StoreNarrowAt(_, _)) &&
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
    if memory_access_width(instruction) is Some(width) &&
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
  // Test the actual selected recipe. A fused shifted add or multiply-add may
  // require a register even when the unfused operation accepts an immediate.
  let absorbed = match select_scalar_lowering(instruction, facts) {
    Some(
      CompareImmediate(input, _, _)
      | IntImmediate(input, _, _)
      | IntBinaryMask(input, _)
      | ShiftImmediate(input, _, _)
      | LowBitsShiftedLeft(input, _, _),
    ) => input != constant
    Some(AddShiftedLeftImmediate(base, index, _, _)) =>
      base != constant && index != constant
    _ => false
  }
  if absorbed {
    return true
  }
  if instruction.opcode is Scalar(IntCompare(_)) &&
    instruction.results is [condition] &&
    facts.consumers[condition.id] == -1 &&
    select_branch_lowering(condition, facts)
    is Some(CompareImmediate(input, selected_constant, _, _)) &&
    selected_constant == constant &&
    input != constant {
    return true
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
fn compute_should_defer_instruction(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> Bool {
  guard instruction.results is [result] else { return false }
  if instruction.opcode is Vector(Bitwise(Not)) {
    return vector_not_is_fully_selected(result, facts)
  }
  guard result.ty is (I32 | I64) else { return false }
  if instruction.opcode is Scalar(IntConst(_)) {
    return constant_is_fully_selected(result, facts)
  }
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
    Scalar(IntBinary(Mul)) =>
      if facts.wide_multiply_partners[instruction.id] is Some(_) {
        false
      } else {
        let composite = match facts.consumers[result.id] {
          consumer_id if consumer_id >= 0 =>
            select_scalar_lowering(
              facts.function.instruction_by_id(consumer_id).unwrap(),
              facts,
            )
            is Some(MultiplyAccumulate(_, _, _, _))
          _ => false
        }
        composite || selected_by_memory_address(result, facts)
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
            facts.function.instruction_by_id(consumer_id).unwrap(),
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
    Scalar(IntCompare(_)) => {
      let consumer = facts.consumers[result.id]
      if consumer >= 0 &&
        facts.function.instruction_by_id(consumer) is Some(user) &&
        user.opcode is Scalar(Select) &&
        user.args.get(0) == Some(result) {
        select_scalar_lowering(user, facts)
        is Some(CompareSelect(_, _, _, _, _))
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
  guard facts.uses[shifted.id] == 1 else { return None }
  guard facts.definitions[shifted.id] is Some(shift) else { return None }
  guard shift.opcode is Scalar(IntBinary(ShiftLeft | UnsignedShiftRight)) else {
    return None
  }
  guard shift.args is [input, amount] else { return None }
  guard facts.constants[amount.id] is Some(bits) else { return None }
  let width = if shifted.ty is I32 { 32UL } else { 64UL }
  Some(
    AddShifted(
      accumulator,
      input,
      (bits % width).to_int(),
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
fn select_scalar_lowering(
  instruction : @milkir.Inst,
  facts : SelectionFacts,
) -> ScalarSelection? {
  if instruction.opcode is Scalar(Select) &&
    instruction.args is [condition, yes, no] &&
    yes.ty is (I32 | I64) &&
    facts.uses[condition.id] == 1 &&
    facts.definitions[condition.id] is Some(compare) &&
    facts.instruction_blocks[compare.id] ==
    facts.instruction_blocks[instruction.id] &&
    select_comparison(
      compare,
      facts.constants,
      facts.supports_int_compare_immediate,
    )
    is Some(Compare(left, right, cc)) {
    return Some(CompareSelect(left, right, cc, yes, no))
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
  constants : Array[UInt64?],
  accepts_immediate : (@native_types.ValueType, UInt64) -> Bool,
) -> ComparisonSelection? {
  guard instruction.opcode is Scalar(IntCompare(comparison)) else {
    return None
  }
  guard instruction.args is [left, right] else { return None }
  guard left.ty == right.ty && left.ty is (I32 | I64) else { return None }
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
) -> ComparisonSelection? {
  guard facts.uses[condition.id] == 1 && facts.branch_conditions[condition.id] else {
    return None
  }
  guard facts.definitions[condition.id] is Some(instruction) else {
    return None
  }
  select_comparison(instruction, facts.constants, fn(_, _) { true })
}
