///|
priv struct LoweringTrace {
  operations : Array[@lowering.Operation]
  operands : Array[Array[Int32]]
  operation_blocks : Array[Int32]
  terminators : Array[@lowering.TargetTerminator]
}

///|
fn trace_lowering(
  function : @milkir.Function,
  folds_unsigned_index_into_memory~ : Bool = false,
  supports_xor_rotate~ : Bool = false,
  supports_multiply_accumulate~ : Bool = true,
  supports_mul_low32~ : Bool = false,
  supports_bitfield_ops~ : Bool = true,
  supports_shifted_add~ : Bool = true,
  supports_shifted_add_immediate~ : Bool = false,
  supports_and_not~ : Bool = false,
  supports_unsigned_extend_add~ : Bool = true,
  supports_indexed_memory~ : Bool = true,
  supports_arbitrary_address_scale~ : Bool = false,
  supports_i64_indexed_memory~ : Bool = false,
  supports_int_neg~ : Bool = false,
  supports_reference_compare_fusion~ : Bool = false,
  supports_float_branch_compare~ : Bool = false,
  supports_bit_test_branch~ : Bool = false,
  supports_bit_test_select~ : Bool = false,
  supports_vector_shift_immediate~ : Bool = false,
  store_immediates~ : Bool = false,
  compare_immediates~ : Bool = false,
  binary_immediates~ : Bool = true,
  supports_bit_test_immediate? : (@native_types.ValueType, UInt64) -> Bool,
  on_event~ : (NativeLowerEvent) -> Unit = fn(_) { () },
) -> LoweringTrace raise {
  let operands : Array[Array[Int32]] = []
  let operations : Array[@lowering.Operation] = []
  let operation_blocks : Array[Int32] = []
  let terminators : Array[@lowering.TargetTerminator] = []
  let next_value = Ref(0)
  let next_block = Ref(1)
  let fresh_values = fn(count : Int32) -> Array[Int32] {
    Array::makei(count, _ => {
      let value = next_value.val
      next_value.val += 1
      value
    })
  }
  let sink = @lowering.TargetSink(
    fn() { fresh_values(function.params.length()) },
    fn() { 0 },
    fn(types) {
      let block = next_block.val
      next_block.val += 1
      (block, fresh_values(types.length()))
    },
    fn(_, _) { 0 },
    fn(_) { () },
    fn(block, operation, arguments, result_types, _, _, _) {
      operands.push(arguments)
      operation_blocks.push(block)
      operations.push(operation)
      fresh_values(result_types.length())
    },
    fn(_, terminator, _) { terminators.push(terminator) },
    fn() { () },
    supports_int_binary_immediate=fn(_, _, _) { binary_immediates },
    folds_unsigned_index_into_memory~,
    supports_xor_rotate~,
    supports_multiply_accumulate~,
    supports_mul_low32~,
    supports_bitfield_ops~,
    supports_shifted_add~,
    supports_shifted_add_immediate~,
    supports_and_not~,
    supports_unsigned_extend_add~,
    supports_indexed_memory~,
    supports_arbitrary_address_scale~,
    supports_i64_indexed_memory~,
    supports_int_neg~,
    supports_reference_compare_fusion~,
    supports_float_branch_compare~,
    supports_bit_test_branch~,
    supports_bit_test_select~,
    supports_vector_shift_immediate~,
    supports_store_immediate=fn(_, _) { store_immediates },
    supports_int_compare_immediate=fn(ty, bits) {
      compare_immediates &&
      (bits == 42UL || (ty is (Ptr64 | GcRef64) && bits == 0UL))
    },
    supports_bit_test_immediate?,
  )
  lower_core_to_sink(function, sink, verify_input=false, on_event~)
  { operations, operands, operation_blocks, terminators, }
}

///|
test "native demand selection fuses integer multiply and shift arithmetic" {
  let builder = @milkir.FunctionBuilder("composite_arithmetic")
  let accumulator = builder.add_param(I32)
  let left = builder.add_param(I32)
  let right = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let product = builder.imul(left, right)
  let subtract = builder.isub(accumulator, builder.imul(right, left))
  let multiply_add = builder.iadd(accumulator, product)
  let amount = builder.iconst_i32(3)
  let shifted = builder.ishl(left, amount)
  let shifted_add = builder.iadd(accumulator, shifted)
  let shifted_right = builder.emit_inst(
    I32,
    Scalar(IntBinary(UnsignedShiftRight)),
    [right, amount],
  )
  let right_add = builder.iadd(accumulator, shifted_right)
  builder.return_([multiply_add, shifted_add, subtract, right_add])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations.any(operation => operation is IntMultiplyAdd),
    content="true",
  )
  inspect(
    trace.operations.any(operation => operation is IntAddShiftedLeft(3)),
    content="true",
  )
  assert_true(
    trace.operations.any(operation => operation is IntMultiplySubtract),
  )
  assert_true(
    trace.operations.any(operation => operation is IntAddShiftedRight(3)),
  )
  inspect(
    trace.operations.any(operation => {
      operation
      is (IntBinary(Mul)
      | IntBinary(ShiftLeft | UnsignedShiftRight)
      | IntShiftImmediate(UnsignedShiftRight, _)
      | I32Const(_))
    }),
    content="false",
  )
}

///|
test "native demand selection leaves high multiply constants materialized" {
  let builder = @milkir.FunctionBuilder("high_multiply")
  let input = builder.add_param(I64)
  builder.add_result(I64)
  let constant = builder.iconst_i64(17L)
  let result = builder.umulh(input, constant)
  builder.return_([result])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations.any(operation => operation is I64Const(17UL)),
    content="true",
  )
  inspect(
    trace.operations.any(operation => operation is IntHighMultiply(Unsigned)),
    content="true",
  )
}

///|
test "native demand selection removes constants selected by every use" {
  let builder = @milkir.FunctionBuilder("shared_immediate")
  let left = builder.add_param(I32)
  let right = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  // The consumer precedes its dominator in block storage order.
  let consumer = builder.create_block()
  let producer = builder.create_block()
  builder.jump(producer, [])
  builder.switch_to_block(producer)
  let constant = builder.iconst_i32(17)
  builder.jump(consumer, [])
  builder.switch_to_block(consumer)
  let first = builder.iadd(left, constant)
  let second = builder.iadd(right, constant)
  builder.return_([first, second])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations
    .filter(operation => operation is IntBinaryImmediate(Add, 17UL))
    .length(),
    content="2",
  )
  inspect(
    trace.operations.any(operation => operation is I32Const(17U)),
    content="false",
  )
}

///|
test "native demand selection fuses compare into branch terminators" {
  let builder = @milkir.FunctionBuilder("compare_branch")
  let input = builder.add_param(I32)
  let when_true = builder.create_block()
  let when_false = builder.create_block()
  let constant = builder.iconst_i32(17)
  let condition = builder.icmp_slt(input, constant)
  builder.brnz(condition, when_true, when_false)
  builder.switch_to_block(when_true)
  builder.return_([])
  builder.switch_to_block(when_false)
  builder.return_([])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.terminators.any(terminator => {
      terminator
      is BranchIntCompareImmediate(SignedLessThan, _, 17UL, _, _, _, _)
    }),
    content="true",
  )
  inspect(
    trace.operations.any(operation => {
      operation is (I32Const(17U) | IntCompare(_))
    }),
    content="false",
  )
}

///|
test "native demand selection leaves reference comparisons semantic" {
  let builder = @milkir.FunctionBuilder("reference_branch")
  let left = builder.add_param(Ref)
  let right = builder.add_param(Ref)
  let when_true = builder.create_block()
  let when_false = builder.create_block()
  let condition = builder.icmp_eq(left, right)
  builder.brnz(condition, when_true, when_false)
  builder.switch_to_block(when_true)
  builder.return_([])
  builder.switch_to_block(when_false)
  builder.return_([])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations.any(operation => operation is ReferenceCompare(Equal)),
    content="true",
  )
  inspect(
    trace.terminators.any(terminator => terminator is Branch(_, _, _, _, _)),
    content="true",
  )
}

///|
test "native demand selection folds canonical addresses at the load" {
  let builder = @milkir.FunctionBuilder("indexed_memory")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  builder.add_result(I32)
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let address = builder.iadd(base_bits, extended)
  let zero = builder.iconst_i64(0L)
  let loaded = builder.load_ptr(I32, address, zero)
  builder.return_([loaded])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations.any(operation => operation is LoadIndexed(_, 0)),
    content="true",
  )
  inspect(
    trace.operations.any(operation => {
      operation is (PointerOffset | IntBinary(Add) | I64Const(0UL))
    }),
    content="false",
  )
}

///|
test "indexed load folds a displacement after widening the wasm index" {
  let b = @milkir.FunctionBuilder("displaced_index")
  let base = b.add_param(Ptr)
  let index = b.add_param(I32)
  b.add_result(I32)
  let offset = b.iadd(b.uextend(I64, index), b.iconst_i64(12L))
  b.return_([b.load_ptr(I32, base, offset)])
  let trace = trace_lowering(b.finalize())
  assert_true(
    trace.operations.any(op => op is LoadIndexed({ offset: 12UL, .. }, 0)),
  )
  assert_false(trace.operations.any(op => op is IntBinary(Add)))
}

///|
test "native demand selection shares zero-cost pointer bitcasts" {
  let builder = @milkir.FunctionBuilder("shared_base_bits")
  let base = builder.add_param(Ptr)
  let first_index = builder.add_param(I32)
  let second_index = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let base_bits = builder.bitcast(I64, base)
  let first_address = builder.iadd(base_bits, builder.uextend(I64, first_index))
  let second_address = builder.iadd(
    base_bits,
    builder.uextend(I64, second_index),
  )
  let zero = builder.iconst_i64(0L)
  let first = builder.load_ptr(I32, first_address, zero)
  let second = builder.load_ptr(I32, second_address, zero)
  builder.return_([first, second])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations
    .filter(operation => operation is LoadIndexed(_, 0))
    .length(),
    content="2",
  )
  inspect(
    trace.operations.any(operation => {
      operation is (PointerOffset | Convert(Bitcast(Ptr64, I64)))
    }),
    content="false",
  )
}

///|
test "native demand selection shares zero-extended memory indices" {
  let builder = @milkir.FunctionBuilder("shared_uxtw_index")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let first_address = builder.iadd(base_bits, extended)
  let stride = builder.iconst_i64(2L)
  let scaled = builder.ishl(extended, stride)
  let zero = builder.iconst_i64(0L)
  let first = builder.load_ptr(I32, first_address, zero)
  let second = builder.load_ptr(I32, base, scaled)
  builder.return_([first, second])
  let trace = trace_lowering(
    builder.finalize(),
    folds_unsigned_index_into_memory=true,
  )
  inspect(
    trace.operations
    .filter(operation => operation is LoadIndexed(_, 0 | 2))
    .length(),
    content="2",
  )
  inspect(
    trace.operations.any(operation => {
      operation
      is (PointerOffset
      | Convert(I64ExtendI32(Unsigned))
      | IntShiftImmediate(ShiftLeft, _)
      | I64Const(2UL))
    }),
    content="false",
  )
}

///|
test "native demand selection preserves shared indices for other targets" {
  let builder = @milkir.FunctionBuilder("shared_x64_index")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let first_address = builder.iadd(base_bits, extended)
  let second_address = builder.iadd(base_bits, extended)
  let zero = builder.iconst_i64(0L)
  let first = builder.load_ptr(I32, first_address, zero)
  let second = builder.load_ptr(I32, second_address, zero)
  builder.return_([first, second])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations
    .filter(operation => operation is Convert(I64ExtendI32(Unsigned)))
    .length(),
    content="1",
  )
  inspect(
    trace.operations.filter(operation => operation is IntBinary(Add)).length(),
    content="2",
  )
  inspect(
    trace.operations.any(operation => operation is LoadIndexed(_, _)),
    content="false",
  )
}

///|
test "native demand selection retains shared zero extension for arithmetic" {
  let builder = @milkir.FunctionBuilder("mixed_uxtw_index")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I64)
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let address = builder.iadd(base_bits, extended)
  let zero = builder.iconst_i64(0L)
  let one = builder.iconst_i64(1L)
  let loaded = builder.load_ptr(I32, address, zero)
  let arithmetic = builder.iadd(extended, one)
  builder.return_([loaded, arithmetic])
  let trace = trace_lowering(
    builder.finalize(),
    folds_unsigned_index_into_memory=true,
  )
  inspect(
    trace.operations
    .filter(operation => operation is LoadIndexed(_, 0))
    .length(),
    content="1",
  )
  inspect(
    trace.operations
    .filter(operation => operation is Convert(I64ExtendI32(Unsigned)))
    .length(),
    content="1",
  )
}

///|
test "scaled low-word products require exact masks and target support" {
  for
    (mask, shared, enabled) in [
      (0x1fffffffeL, false, true),
      (0x1fffffffcL, false, true),
      (0x3fffffffeL, false, true),
      (0x1fffffffeL, true, true),
      (0x1fffffffeL, false, false),
    ] {
    let b = @milkir.FunctionBuilder("scaled_product")
    let x = b.add_param(I64)
    let y = b.add_param(I64)
    let a = b.band(b.ishl(x, b.iconst_i64(1L)), b.iconst_i64(mask))
    let c = b.band(y, b.iconst_i64(0xffffffffL))
    let result = b.iadd(b.iadd(x, y), b.imul(c, a))
    b.add_result(I64)
    if shared {
      b.add_result(I64)
      b.return_([result, a])
    } else {
      b.return_([result])
    }
    let trace = trace_lowering(b.finalize(), supports_mul_low32=enabled)
    let fuse = enabled && !shared && mask == 0x1fffffffeL
    assert_eq(trace.operations.contains(IntMulLow32), fuse)
    assert_eq(trace.operations.contains(IntAddShiftedLeft(1)), fuse)
    assert_eq(trace.operations.contains(IntMultiplyAdd), !fuse)
  }
}

///|
test "native demand selection preserves shared address definitions" {
  let builder = @milkir.FunctionBuilder("shared_address")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  builder.add_result(I32)
  builder.add_result(I32)
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let address = builder.iadd(base_bits, extended)
  let zero = builder.iconst_i64(0L)
  let first = builder.load_ptr(I32, address, zero)
  let second = builder.load_ptr(I32, address, zero)
  builder.return_([first, second])
  let trace = trace_lowering(builder.finalize())
  inspect(
    trace.operations.filter(operation => operation is PointerOffset).length(),
    content="0",
  )
  inspect(
    trace.operations.any(operation => operation is IntAddUnsignedI32),
    content="true",
  )
}

///|
test "native demand selection keeps shared addresses in their dominator" {
  let builder = @milkir.FunctionBuilder("shared_address_across_branches")
  let base = builder.add_param(Ptr)
  let index = builder.add_param(I32)
  let condition = builder.add_param(I32)
  let when_true = builder.create_block()
  let when_false = builder.create_block()
  let base_bits = builder.bitcast(I64, base)
  let extended = builder.uextend(I64, index)
  let address = builder.iadd(base_bits, extended)
  let zero = builder.iconst_i64(0L)
  builder.brnz(condition, when_true, when_false)
  builder.switch_to_block(when_true)
  ignore(builder.load_ptr(I32, address, zero))
  builder.return_([])
  builder.switch_to_block(when_false)
  ignore(builder.load_ptr(I32, address, zero))
  builder.return_([])
  let trace = trace_lowering(builder.finalize())
  inspect(
    Array::makei(trace.operations.length(), index => index).any(index => {
      trace.operation_blocks[index] == 0 &&
      trace.operations[index] is IntAddUnsignedI32
    }),
    content="true",
  )
  inspect(
    Array::makei(trace.operations.length(), index => index).all(index => {
      if trace.operations[index] is (Load(_) | LoadIndexed(_, _)) {
        trace.operation_blocks[index] is (1 | 2)
      } else {
        true
      }
    }),
    content="true",
  )
  inspect(
    trace.operations
    .filter(operation => operation is (Load(_) | LoadIndexed(_, _)))
    .length(),
    content="2",
  )
}

///|
test "native vector and-not selection preserves operand order in both canonical forms" {
  for commuted in [false, true] {
    let builder = @milkir.FunctionBuilder("andnot")
    let a = builder.add_param(V128)
    let b = builder.add_param(V128)
    builder.add_result(V128)
    let negated = builder.v128_not(b)
    let result = if commuted {
      builder.v128_and(negated, a)
    } else {
      builder.v128_and(a, negated)
    }
    builder.return_([result])
    let function = builder.finalize()
    function.verify()
    let trace = trace_lowering(function)
    debug_inspect(trace.operations, content="[Vector(Bitwise(AndNot))]")
    debug_inspect(trace.operands, content="[[0, 1]]")
  }
}

///|
test "native vector and-not selection absorbs shared negations only when fully consumed" {
  for returned in [false, true] {
    let builder = @milkir.FunctionBuilder("shared_not")
    let a = builder.add_param(V128)
    let b = builder.add_param(V128)
    let c = builder.add_param(V128)
    builder.add_result(V128)
    builder.add_result(V128)
    let negated = builder.v128_not(b)
    let first = builder.v128_and(a, negated)
    let second = builder.v128_and(negated, c)
    let results = [first, second]
    if returned {
      builder.add_result(V128)
      results.push(negated)
    }
    builder.return_(results)
    let trace = trace_lowering(builder.finalize())
    inspect(
      trace.operations.filter(op => op is Vector(Bitwise(AndNot))).length(),
      content=if returned { "0" } else { "2" },
    )
    inspect(
      trace.operations.filter(op => op is Vector(Bitwise(Not))).length(),
      content=if returned { "1" } else { "0" },
    )
    let selected = []
    for i, op in trace.operations {
      if op is Vector(Bitwise(AndNot)) {
        selected.push(trace.operands[i])
      }
    }
    if returned {
      debug_inspect(
        trace.operations,
        content="[Vector(Bitwise(Not)), Vector(Bitwise(And)), Vector(Bitwise(And))]",
      )
      debug_inspect(trace.operands, content="[[1], [0, 3], [3, 2]]")
    } else {
      debug_inspect(selected, content="[[0, 1], [2, 1]]")
    }
  }
}

///|
test "native vector and-not selection retains the other negation and identical operands" {
  for identical in [false, true] {
    let builder = @milkir.FunctionBuilder("two_nots")
    let a = builder.add_param(V128)
    let b = builder.add_param(V128)
    builder.add_result(V128)
    let left = builder.v128_not(a)
    let right = if identical { left } else { builder.v128_not(b) }
    builder.return_([builder.v128_and(left, right)])
    let trace = trace_lowering(builder.finalize())
    inspect(
      trace.operations.filter(op => op is Vector(Bitwise(Not))).length(),
      content="1",
    )
    if identical {
      debug_inspect(
        trace.operations,
        content="[Vector(Bitwise(Not)), Vector(Bitwise(And))]",
      )
      debug_inspect(trace.operands, content="[[0], [2, 2]]")
    } else {
      debug_inspect(
        trace.operations,
        content="[Vector(Bitwise(Not)), Vector(Bitwise(AndNot))]",
      )
      debug_inspect(trace.operands, content="[[0], [2, 1]]")
    }
  }
}

///|
test "native comparison selection respects target eligibility and shared constants" {
  for enabled in [false, true] {
    for returned in [false, true] {
      let builder = @milkir.FunctionBuilder("compare_constants")
      let input = builder.add_param(I32)
      builder.add_result(I32)
      builder.add_result(I32)
      let constant = builder.iconst_i32(42)
      let left = builder.icmp_slt(input, constant)
      let right = builder.icmp_slt(constant, input)
      if returned {
        builder.add_result(I32)
        builder.return_([left, right, constant])
      } else {
        builder.return_([left, right])
      }
      let trace = trace_lowering(builder.finalize(), compare_immediates=enabled)
      inspect(
        trace.operations.any(op => {
          op is IntCompareImmediate(SignedLessThan, 42UL)
        }) ==
        enabled,
        content="true",
      )
      inspect(
        trace.operations.any(op => {
          op is IntCompareImmediate(SignedGreaterThan, 42UL)
        }) ==
        enabled,
        content="true",
      )
      inspect(
        trace.operations.any(op => op is I32Const(42U)) ==
        (!enabled || returned),
        content="true",
      )
    }
  }
  let builder = @milkir.FunctionBuilder("ineligible_constant")
  let input = builder.add_param(I32)
  builder.add_result(I32)
  let constant = builder.iconst_i32(43)
  builder.return_([builder.icmp_slt(input, constant)])
  let trace = trace_lowering(builder.finalize(), compare_immediates=true)
  inspect(trace.operations.any(op => op is I32Const(43U)), content="true")
  inspect(trace.operations.any(op => op is IntCompare(_)), content="true")
}

///|
test "branch comparison sharing preserves constant-left fallback" {
  for enabled in [false, true] {
    let builder = @milkir.FunctionBuilder("branch_constant_left")
    let input = builder.add_param(I64)
    builder.add_result(I64)
    let constant = builder.iconst_i64(4097L)
    let condition = builder.icmp_slt(constant, input)
    let yes = builder.create_block()
    let no = builder.create_block()
    builder.brnz(condition, yes, no)
    builder.switch_to_block(yes)
    builder.return_([constant])
    builder.switch_to_block(no)
    builder.return_([input])
    let trace = trace_lowering(builder.finalize(), compare_immediates=enabled)
    inspect(
      trace.terminators.any(t => {
        t is BranchIntCompareImmediate(SignedGreaterThan, _, 4097UL, _, _, _, _)
      }),
      content="true",
    )
    inspect(
      trace.operations.filter(op => op is I64Const(4097UL)).length(),
      content="1",
    )
    inspect(
      trace.operations.any(op => {
        op is (IntCompare(_) | IntCompareImmediate(_, _))
      }),
      content="false",
    )
  }
}

///|
test "terminator arguments do not absorb comparisons or shared constants" {
  let builder = @milkir.FunctionBuilder("sibling_comparisons")
  let input = builder.add_param(I32)
  let choose = builder.add_param(I32)
  builder.add_result(I32)
  let left = builder.create_block()
  let right = builder.create_block()
  let join = builder.create_block()
  let result = builder.add_block_param(join, I32)
  let bound = builder.iconst_i32(65537)
  builder.brnz(choose, left, right)
  builder.switch_to_block(left)
  let first = builder.icmp_slt(input, bound)
  builder.jump(join, [first])
  builder.switch_to_block(right)
  let second = builder.icmp_slt(input, bound)
  builder.jump(join, [second])
  builder.switch_to_block(join)
  builder.return_([result])
  let function = builder.finalize()
  function.verify_core()
  let trace = trace_lowering(function)
  let definitions = trace.operations
    .mapi((i, operation) => {
      if operation is I32Const(65537U) {
        trace.operation_blocks[i]
      } else {
        -1
      }
    })
    .filter(block => block >= 0)
  debug_inspect(definitions, content="[0]")
}

///|
test "multiply-add keeps a shared constant in its dominating block" {
  let b = @milkir.FunctionBuilder("shared_multiply_constant")
  let condition = b.add_param(I32)
  let x = b.add_param(I32)
  let y = b.add_param(I32)
  let k = b.iconst_i32(-1028477379)
  b.add_result(I32)
  let yes = b.create_block()
  let no = b.create_block()
  b.branch(condition, yes, [], no, [])
  b.switch_to_block(yes)
  b.return_([b.iadd(b.imul(x, k), y)])
  b.switch_to_block(no)
  b.return_([b.isub(y, b.imul(x, k))])
  let f = b.get_function()
  f.verify()
  let trace = trace_lowering(f)
  let mut constants = 0
  for i, op in trace.operations {
    if op is I32Const(_) {
      constants += 1
      assert_eq(trace.operation_blocks[i], 0)
    }
  }
  assert_eq(constants, 1)
  assert_eq(
    trace.operations
    .filter(op => op is (IntMultiplyAdd | IntMultiplySubtract))
    .length(),
    2,
  )
}

///|
test "unsupported binary immediates retain a shared constant definition" {
  let b = @milkir.FunctionBuilder("unsupported_binary_immediate")
  let condition = b.add_param(I32)
  let x = b.add_param(I64)
  let k = b.iconst_i64(0x1122334455667788L)
  b.add_result(I64)
  let yes = b.create_block()
  let no = b.create_block()
  b.branch(condition, yes, [], no, [])
  b.switch_to_block(yes)
  b.return_([b.iadd(x, k)])
  b.switch_to_block(no)
  b.return_([b.isub(x, k)])
  let f = b.get_function()
  f.verify()
  let trace = trace_lowering(f, binary_immediates=false)
  let mut constants = 0
  for i, op in trace.operations {
    if op is I64Const(_) {
      constants += 1
      assert_eq(trace.operation_blocks[i], 0)
    }
    assert_false(op is IntBinaryImmediate(_, _))
  }
  assert_eq(constants, 1)
}

///|
test "shifted add retains a shared register constant in its dominator" {
  let b = @milkir.FunctionBuilder("shared_shift_accumulator")
  let condition = b.add_param(I32)
  let x = b.add_param(I64)
  let constant = b.iconst_i64(16L)
  let amount = b.iconst_i64(2L)
  let yes = b.create_block()
  let no = b.create_block()
  b.add_result(I64)
  b.branch(condition, yes, [], no, [])
  b.switch_to_block(yes)
  b.return_([b.iadd(constant, b.ishl(x, amount))])
  b.switch_to_block(no)
  b.return_([b.iadd(constant, b.ishl(x, amount))])
  let function = b.finalize()
  function.verify_core()
  let trace = trace_lowering(function)
  let mut constants = 0
  for index, operation in trace.operations {
    if operation is I64Const(16UL) {
      constants += 1
      assert_eq(trace.operation_blocks[index], 0)
    }
  }
  assert_eq(constants, 1)
  assert_eq(
    trace.operations.filter(op => op is IntAddShiftedLeft(_)).length(),
    2,
  )
}

///|
test "multiply add retains a shared accumulator constant in its dominator" {
  let b = @milkir.FunctionBuilder("shared_product_accumulator")
  let condition = b.add_param(I32)
  let x = b.add_param(I64)
  let y = b.add_param(I64)
  let constant = b.iconst_i64(16L)
  let yes = b.create_block()
  let no = b.create_block()
  b.add_result(I64)
  b.branch(condition, yes, [], no, [])
  b.switch_to_block(yes)
  b.return_([b.iadd(constant, b.imul(x, y))])
  b.switch_to_block(no)
  b.return_([b.iadd(constant, b.imul(x, y))])
  let function = b.finalize()
  function.verify_core()
  let trace = trace_lowering(function)
  let mut constants = 0
  for index, operation in trace.operations {
    if operation is I64Const(16UL) {
      constants += 1
      assert_eq(trace.operation_blocks[index], 0)
    }
  }
  assert_eq(constants, 1)
  assert_eq(trace.operations.filter(op => op is IntMultiplyAdd).length(), 2)
}

///|
test "indexed stores retain a shared index used in their payload" {
  for computed_payload in [false, true] {
    let b = @milkir.FunctionBuilder("shared_index_store_payload")
    let base = b.add_param(Ptr)
    let index = b.add_param(I32)
    let tag = b.add_param(I64)
    let condition = b.add_param(I32)
    let index = b.uextend(I64, index)
    let yes = b.create_block()
    let no = b.create_block()
    b.branch(condition, yes, [], no, [])
    for block in [yes, no] {
      b.switch_to_block(block)
      let payload = if computed_payload { b.bor(index, tag) } else { index }
      b.store_ptr(I64, base, payload, index)
      b.return_([])
    }
    let function = b.finalize()
    function.verify_core()
    let trace = trace_lowering(function, folds_unsigned_index_into_memory=true)
    let mut extensions = 0
    for instruction, operation in trace.operations {
      if operation is Convert(I64ExtendI32(Unsigned)) {
        extensions += 1
        assert_eq(trace.operation_blocks[instruction], 0)
      }
    }
    assert_eq(extensions, 1)
    assert_eq(
      trace.operations.filter(op => op is StoreIndexed(_, 0)).length(),
      2,
    )
  }
}

///|
test "indexed stores retain the base bitcast used as their payload" {
  let b = @milkir.FunctionBuilder("shared_base_store_payload")
  let base = b.add_param(Ptr)
  let index = b.add_param(I32)
  let bits = b.bitcast(I64, base)
  b.store_ptr(I64, bits, bits, b.uextend(I64, index))
  b.return_([])
  let function = b.finalize()
  function.verify_core()
  let trace = trace_lowering(function, folds_unsigned_index_into_memory=true)
  assert_true(
    trace.operations is [Convert(Bitcast(Ptr64, I64)), StoreIndexed(_, 0)],
  )
  debug_inspect(trace.operands, content="[[0], [0, 1, 2]]")
}

///|
test "memory selection retains a constant used as both base and offset" {
  let b = @milkir.FunctionBuilder("shared_constant_address")
  let condition = b.add_param(I32)
  let address = b.iconst_i64(16L)
  let yes = b.create_block()
  let no = b.create_block()
  b.add_result(I32)
  b.branch(condition, yes, [], no, [])
  b.switch_to_block(yes)
  b.return_([b.load_ptr(I32, address, address)])
  b.switch_to_block(no)
  b.return_([b.load_ptr(I32, address, address)])
  let function = b.finalize()
  function.verify_core()
  let trace = trace_lowering(function)
  let mut constants = 0
  for index, operation in trace.operations {
    if operation is I64Const(16UL) {
      constants += 1
      assert_eq(trace.operation_blocks[index], 0)
    }
  }
  assert_eq(constants, 1)
}

///|
test "trap lowering preserves the typed reason independently of its message" {
  let builder = @milkir.FunctionBuilder("typed_trap")
  builder.trap(NullReference, message="unreachable reference path")
  let trace = trace_lowering(builder.finalize())
  assert_true(trace.terminators is [Trap(NullReference)])
}

///|
test "compare select folds a reversed immediate without materializing the condition" {
  let b = @milkir.FunctionBuilder("compare_select_immediate")
  let x = b.add_param(I32)
  let yes = b.add_param(I64)
  let no = b.add_param(I64)
  b.add_result(I64)
  b.return_([b.select(b.icmp_slt(b.iconst_i32(42), x), yes, no)])
  let trace = trace_lowering(b.finalize(), compare_immediates=true)
  assert_true(
    trace.operations is [IntCompareSelectImmediate(SignedGreaterThan, 42UL)],
  )
  assert_eq(trace.operands[0].length(), 3)
}

///|
test "compare select accepts wider arms and retains a shared condition" {
  for share in [false, true] {
    let builder = @milkir.FunctionBuilder("compare_select")
    let left = builder.add_param(I32)
    let right = builder.add_param(I32)
    let yes = builder.add_param(I64)
    let no = builder.add_param(I64)
    builder.add_result(I64)
    let condition = builder.icmp_slt(left, right)
    let selected = builder.select(condition, yes, no)
    if share {
      builder.add_result(I32)
      builder.return_([selected, condition])
    } else {
      builder.return_([selected])
    }
    let trace = trace_lowering(builder.finalize())
    assert_eq(
      trace.operations.any(op => op is IntCompareSelect(SignedLessThan)),
      !share,
    )
    assert_eq(
      trace.operations.any(op => op is IntCompare(SignedLessThan)),
      share,
    )
  }
}

///|
test "indexed vector loads preserve the width of index scaling" {
  for wide in [false, true] {
    let b = @milkir.FunctionBuilder("vector_index_scale")
    let base = b.add_param(Ptr)
    let index = b.add_param(I32)
    b.add_result(V128)
    let offset = if wide {
      b.imul(b.uextend(I64, index), b.iconst_i64(16L))
    } else {
      b.uextend(I64, b.imul(index, b.iconst_i32(16)))
    }
    let address = b.iadd(b.bitcast(I64, base), offset)
    let value = b.load_ptr(V128, address, b.iconst_i64(0L))
    b.return_([value])
    let trace = trace_lowering(
      b.finalize(),
      folds_unsigned_index_into_memory=true,
    )
    let shifts = []
    for op in trace.operations {
      if op is LoadIndexed(_, shift) {
        shifts.push(shift)
      }
    }
    assert_eq(shifts, [if wide { 4 } else { 0 }])
  }
}

///|
test "an indexed load and a return can share the same widened value" {
  let b = @milkir.FunctionBuilder("returned_index")
  let base = b.add_param(Ptr)
  let index = b.add_param(I32)
  b.add_result(I32)
  b.add_result(I64)
  let wide = b.uextend(I64, index)
  let loaded = b.load_ptr(I32, base, wide)
  b.return_([loaded, wide])
  let trace = trace_lowering(
    b.finalize(),
    folds_unsigned_index_into_memory=true,
  )
  assert_true(trace.operations.any(op => op is LoadIndexed(_, 0)))
  assert_true(trace.operations.any(op => op is Convert(I64ExtendI32(Unsigned))))
}

///|
test "XOR consumes only its selected single-use constant rotation" {
  for ty in [@milkir.Type::I32, I64] {
    let b = @milkir.FunctionBuilder("xor_rotate")
    let x = b.add_param(ty)
    let y = b.add_param(ty)
    let amount = if ty is I32 { b.iconst_i32(33) } else { b.iconst_i64(65L) }
    let left = b.rotl(x, amount)
    let right = b.rotr(y, amount)
    let both = b.bxor(left, right)
    let shared = b.rotl(x, amount)
    let other = b.bxor(shared, y)
    let dynamic = b.bxor(b.rotr(x, y), y)
    let commuted = b.bxor(b.rotl(x, amount), y)
    for _ in 0..<5 {
      b.add_result(ty)
    }
    b.return_([both, other, shared, dynamic, commuted])
    let function = b.finalize()
    function.verify_core()
    let enabled = trace_lowering(function, supports_xor_rotate=true)
    let left_amount = if ty is I32 { 31 } else { 63 }
    assert_eq(
      enabled.operations.filter(op => op is IntXorRotateRight(1)).length(),
      1,
    )
    assert_eq(
      enabled.operations
      .filter(op => op is IntXorRotateRight(n) && n == left_amount)
      .length(),
      1,
    )
    assert_eq(
      enabled.operations
      .filter(op => op is IntShiftImmediate(RotateLeft, 1))
      .length(),
      2,
    )
    assert_eq(enabled.operations.filter(op => op is IntBinary(Xor)).length(), 2)
    assert_false(
      trace_lowering(function).operations.any(op => op is IntXorRotateRight(_)),
    )
  }
}

///|
test "signed and wide immediates survive native memory selection" {
  let b = @milkir.FunctionBuilder("memory_displacements")
  let base = b.add_param(Ptr)
  let offset = b.add_param(I64)
  b.add_result(I32)
  let value = b.load_ptr_at(I32, base, -4L)
  b.store_ptr_narrow_at(8, base, value, 0x100000000L)
  b.return_([b.load_ptr(I32, base, offset)])
  let trace = trace_lowering(b.finalize())
  assert_true(
    trace.operations.any(op => {
      op is Load(spec) && spec.offset == (-4L).reinterpret_as_uint64()
    }),
  )
  assert_true(
    trace.operations.any(op => op is Store(spec) && spec.offset == 0x100000000UL),
  )
  assert_true(trace.operations.any(op => op is PointerOffset))
}

///|
test "power-of-two unsigned remainder honors sink immediate capability" {
  let make_rem8 = fn() raise {
    let b = @milkir.FunctionBuilder("urem8")
    let x = b.add_param(I32)
    b.add_result(I32)
    let eight = b.iconst_i32(8)
    b.return_([b.urem(x, eight)])
    b.finalize()
  }
  let with_imm = trace_lowering(make_rem8(), binary_immediates=true)
  debug_inspect(with_imm.operations, content="[IntBinaryImmediate(And, 7)]")
  let without_imm = trace_lowering(make_rem8(), binary_immediates=false)
  debug_inspect(without_imm.operations, content="[I32Const(7), IntBinary(And)]")
  let make_rem_2pow32 = fn() raise {
    let b = @milkir.FunctionBuilder("urem_2pow32")
    let x = b.add_param(I64)
    b.add_result(I64)
    let divisor = b.iconst_i64(1L << 32)
    b.return_([b.urem(x, divisor)])
    b.finalize()
  }
  let without_i64_imm = trace_lowering(
    make_rem_2pow32(),
    binary_immediates=false,
  )
  debug_inspect(
    without_i64_imm.operations,
    content="[I64Const(4294967295), IntBinary(And)]",
  )
}

///|
test "and-not and 3-part shifted-add-immediate defer single-use intermediates" {
  let make_andn = fn() raise {
    let b = @milkir.FunctionBuilder("and_not_defer")
    let x = b.add_param(I64)
    let y = b.add_param(I64)
    b.add_result(I64)
    let inv = b.bnot(y)
    b.return_([b.band(x, inv)])
    b.finalize()
  }
  let fused_andn = trace_lowering(make_andn(), supports_and_not=true)
  debug_inspect(fused_andn.operations, content="[IntAndNot]")
  let unfused_andn = trace_lowering(make_andn(), supports_and_not=false)
  debug_inspect(
    unfused_andn.operations,
    content="[IntUnary(Not), IntBinary(And)]",
  )

  let make_lea3 = fn() raise {
    let b = @milkir.FunctionBuilder("lea3_defer")
    let base = b.add_param(I64)
    let idx = b.add_param(I64)
    b.add_result(I64)
    let two = b.iconst_i64(2L)
    let disp = b.iconst_i64(64L)
    let scaled = b.ishl(idx, two)
    let inner = b.iadd(base, scaled)
    b.return_([b.iadd(inner, disp)])
    b.finalize()
  }
  let fused_lea3 = trace_lowering(
    make_lea3(),
    supports_shifted_add_immediate=true,
  )
  debug_inspect(
    fused_lea3.operations,
    content="[IntAddShiftedLeftImmediate(2, 64)]",
  )
}

///|
test "constant pointer offset, i64 SIB index, immediate store, and shared shift deferral" {
  let b1 = @milkir.FunctionBuilder("ptr_const_offset_store_imm")
  let ptr = b1.add_param(Ptr)
  let base_bits = b1.bitcast(I64, ptr)
  let addr = b1.iadd(base_bits, b1.iconst_i64(24L))
  let zero = b1.iconst_i32(0)
  b1.store_ptr(I32, addr, zero, b1.iconst_i64(0L))
  b1.return_([])
  let trace1 = trace_lowering(b1.finalize(), store_immediates=true)
  debug_inspect(
    trace1.operations,
    content=(
      #|[
      #|  StoreImmediate(
      #|    {
      #|      width: W32,
      #|      value_type: I32,
      #|      offset: 24,
      #|      endianness: Little,
      #|      trap: None,
      #|    },
      #|    0,
      #|  ),
      #|]
    ),
  )

  let b2 = @milkir.FunctionBuilder("shared_uextend_and_shift")
  let ptr2 = b2.add_param(Ptr)
  let x_base = b2.add_param(I32)
  let y_base = b2.add_param(I32)
  let i = b2.add_param(I32)
  b2.add_result(I32)
  let sh = b2.ishl(i, b2.iconst_i32(2))
  let x_off = b2.iadd(x_base, sh)
  let y_off = b2.iadd(y_base, sh)
  let ext = b2.uextend(I64, x_off)
  let mem = b2.bitcast(I64, ptr2)
  let a0 = b2.load_ptr(I32, b2.iadd(mem, ext), b2.iconst_i64(0L))
  let a1 = b2.load_ptr(
    I32,
    b2.iadd(mem, b2.iadd(ext, b2.iconst_i64(16L))),
    b2.iconst_i64(0L),
  )
  b2.return_([b2.iadd(b2.iadd(a0, a1), y_off)])
  let trace2 = trace_lowering(
    b2.finalize(),
    supports_arbitrary_address_scale=true,
    supports_i64_indexed_memory=true,
  )
  debug_inspect(
    trace2.operations,
    content=(
      #|[
      #|  IntAddShiftedLeft(2),
      #|  IntAddShiftedLeft(2),
      #|  Convert(I64ExtendI32(Unsigned)),
      #|  LoadIndexed(
      #|    {
      #|      width: W32,
      #|      extension: None,
      #|      result_type: I32,
      #|      offset: 0,
      #|      endianness: Little,
      #|      trap: None,
      #|    },
      #|    0,
      #|  ),
      #|  LoadIndexed(
      #|    {
      #|      width: W32,
      #|      extension: None,
      #|      result_type: I32,
      #|      offset: 16,
      #|      endianness: Little,
      #|      trap: None,
      #|    },
      #|    0,
      #|  ),
      #|  IntBinary(Add),
      #|  IntBinary(Add),
      #|]
    ),
  )
}

///|
test "negation, float branch, bit-test branch, reference fusion, and vector immediate shift" {
  let b_neg = @milkir.FunctionBuilder("neg_sub_zero")
  let x = b_neg.add_param(I64)
  b_neg.add_result(I64)
  b_neg.return_([b_neg.isub(b_neg.iconst_i64(0L), x)])
  let t_neg = trace_lowering(b_neg.finalize(), supports_int_neg=true)
  debug_inspect(t_neg.operations, content="[IntUnary(Neg)]")

  let b_fb = @milkir.FunctionBuilder("float_branch")
  let fa = b_fb.add_param(F64)
  let fb = b_fb.add_param(F64)
  let yes = b_fb.create_block()
  let no = b_fb.create_block()
  b_fb.brnz(b_fb.fcmp(Lt, fa, fb), yes, no)
  b_fb.switch_to_block(yes)
  b_fb.return_([])
  b_fb.switch_to_block(no)
  b_fb.return_([])
  let t_fb = trace_lowering(b_fb.finalize(), supports_float_branch_compare=true)
  inspect(t_fb.operations.length(), content="0")
  inspect(
    t_fb.terminators[0] is BranchFloatCompare(LessThan, _, _, _, _, _, _),
    content="true",
  )

  let b_bt = @milkir.FunctionBuilder("bittest_branch")
  let v = b_bt.add_param(I64)
  let t_yes = b_bt.create_block()
  let t_no = b_bt.create_block()
  let masked = b_bt.band(v, b_bt.iconst_i64(7L))
  let eqz = b_bt.icmp(Eq, masked, b_bt.iconst_i64(0L))
  b_bt.brnz(eqz, t_yes, t_no)
  b_bt.switch_to_block(t_yes)
  b_bt.return_([])
  b_bt.switch_to_block(t_no)
  b_bt.return_([])
  let t_bt = trace_lowering(b_bt.finalize(), supports_bit_test_branch=true)
  inspect(t_bt.operations.length(), content="0")
  inspect(
    t_bt.terminators[0] is BranchBitTestImmediate(false, _, 7UL, _, _, _, _),
    content="true",
  )

  let b_ref = @milkir.FunctionBuilder("ref_null_select")
  let r1 = b_ref.add_param(Ref)
  let r2 = b_ref.add_param(Ref)
  b_ref.add_result(Ref)
  let null_r = b_ref.emit_inst(Ref, Scalar(IntConst(0L)), [])
  let is_null = b_ref.icmp(Eq, r1, null_r)
  b_ref.return_([b_ref.select(is_null, r2, r1)])
  let t_ref = trace_lowering(
    b_ref.finalize(),
    supports_reference_compare_fusion=true,
    compare_immediates=true,
  )
  debug_inspect(
    t_ref.operations,
    content="[IntCompareSelectImmediate(Equal, 0)]",
  )

  let b_vsh = @milkir.FunctionBuilder("vec_shift_imm")
  let vec = b_vsh.add_param(V128)
  b_vsh.add_result(V128)
  let shifted = b_vsh.emit_inst(V128, Vector(IntShift(Left, I16)), [
    vec,
    b_vsh.iconst_i32(3),
  ])
  b_vsh.return_([shifted])
  let t_vsh = trace_lowering(
    b_vsh.finalize(),
    supports_vector_shift_immediate=true,
  )
  debug_inspect(
    t_vsh.operations,
    content="[Vector(IntShiftImmediate(I16x8, Left, 3))]",
  )

  let b_bts = @milkir.FunctionBuilder("bittest_select")
  let mask_in = b_bts.add_param(I32)
  let arm_a = b_bts.add_param(I64)
  let arm_b = b_bts.add_param(I64)
  b_bts.add_result(I64)
  let bit = b_bts.band(mask_in, b_bts.iconst_i32(1))
  let is_zero = b_bts.icmp(Eq, bit, b_bts.iconst_i32(0))
  b_bts.return_([b_bts.select(is_zero, arm_a, arm_b)])
  let t_bts = trace_lowering(b_bts.finalize(), supports_bit_test_select=true)
  debug_inspect(
    t_bts.operations,
    content="[IntBitTestSelectImmediate(false, 1)]",
  )

  let b_ref_bts = @milkir.FunctionBuilder("bittest_select_ref_u32_mask")
  let mask64 = b_ref_bts.add_param(I64)
  let ref_a = b_ref_bts.add_param(Ref)
  let ref_b = b_ref_bts.add_param(Ref)
  b_ref_bts.add_result(Ref)
  let high_u32 = b_ref_bts.band(mask64, b_ref_bts.iconst(I64, 0x80000000L))
  let nz = b_ref_bts.icmp(Ne, high_u32, b_ref_bts.iconst(I64, 0L))
  b_ref_bts.return_([b_ref_bts.select(nz, ref_a, ref_b)])
  let t_ref_bts = trace_lowering(
    b_ref_bts.finalize(),
    supports_bit_test_select=true,
    supports_reference_compare_fusion=false,
    binary_immediates=false,
    supports_bit_test_immediate=fn(_, bits) { bits <= 0xFFFFFFFFUL },
  )
  debug_inspect(
    t_ref_bts.operations,
    content="[IntBitTestSelectImmediate(true, 2147483648)]",
  )

  let b_dom = @milkir.FunctionBuilder("shared_reg_bittest_mask_dominance")
  let pred = b_dom.add_param(I32)
  let x = b_dom.add_param(I64)
  let y = b_dom.add_param(I64)
  let arm1 = b_dom.add_param(I64)
  let arm2 = b_dom.add_param(I64)
  b_dom.add_result(I64)
  let left_blk = b_dom.create_block()
  let right_blk = b_dom.create_block()
  let shared_mask = b_dom.iconst(I64, 0x12345L)
  b_dom.branch(pred, left_blk, [], right_blk, [])
  b_dom.switch_to_block(left_blk)
  let m1 = b_dom.band(x, shared_mask)
  let c1 = b_dom.icmp(Ne, m1, b_dom.iconst(I64, 0L))
  b_dom.return_([b_dom.select(c1, arm1, arm2)])
  b_dom.switch_to_block(right_blk)
  let m2 = b_dom.band(y, shared_mask)
  let c2 = b_dom.icmp(Ne, m2, b_dom.iconst(I64, 0L))
  b_dom.return_([b_dom.select(c2, arm2, arm1)])
  let t_dom = trace_lowering(
    b_dom.finalize(),
    supports_bit_test_select=true,
    binary_immediates=true,
    supports_bit_test_immediate=fn(_, _) { false },
  )
  debug_inspect(
    t_dom.operations,
    content="[I64Const(74565), IntBitTestSelect(true), IntBitTestSelect(true)]",
  )
  debug_inspect(t_dom.operation_blocks, content="[0, 2, 1]")
}
