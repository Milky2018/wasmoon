///|
test "x64 trusted direct selection skips redundant VCode validation" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let saw_validation = Ref(false)
  let session = @x64.DirectLoweringSession::new(
    "trusted",
    Internal,
    [Ptr64],
    [],
    LoweringContext(abi),
    on_event=fn(event) {
      if event is TargetValidationStarted {
        saw_validation.val = true
      }
    },
  )
  let sink = session.sink()
  inspect(sink.folds_unsigned_index_into_memory(), content="false")
  let builder = @lowering.DirectBuilder::new([Ptr64], sink)
  builder.return_([])
  builder.finish()
  session.finish_selected(verify_selected=false) |> ignore
  inspect(saw_validation.val, content="false")
}

///|
test "x64 direct selection erases raw-word pointer bitcasts" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let session = @x64.DirectLoweringSession::new(
    "raw_word_alias",
    Internal,
    [Ptr64, I64],
    [I64],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new([Ptr64, I64], session.sink())
  let pointer = builder.emit_with_metadata(
      Convert(Bitcast(I64, Ptr64)),
      [builder.parameters()[1]],
      [Ptr64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let offset = builder.emit_with_metadata(
      I64Const(8UL),
      [],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let adjusted = builder.emit_with_metadata(
      PointerOffset,
      [pointer, offset],
      [Ptr64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let bits = builder.emit_with_metadata(
      Convert(Bitcast(Ptr64, I64)),
      [adjusted],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([bits])
  builder.finish()
  session.finish_selected() |> ignore
}

///|
test "x64 explicit immediate comparison retains semantic fallback" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )

  let session = @x64.DirectLoweringSession::new(
    "compare_fallback",
    Internal,
    [Ptr64, I64],
    [I32],
    LoweringContext(abi),
  )
  let sink = session.sink()
  inspect(sink.supports_int_compare_immediate(I64, 42UL), content="true")
  inspect(
    sink.supports_int_compare_immediate(I64, 0x100000000UL),
    content="false",
  )
  let builder = @lowering.DirectBuilder::new([Ptr64, I64], sink)
  let direct = builder.emit_with_metadata(
      IntCompareImmediate(Equal, 42UL),
      [builder.parameters()[1]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let fallback = builder.emit_with_metadata(
      IntCompareImmediate(Equal, 0x100000000UL),
      [builder.parameters()[1]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let combined = builder.emit_with_metadata(
      IntBinary(Or),
      [direct, fallback],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([combined])
  builder.finish()
  let diagnostics = @x64.diagnose_selected(session.finish_selected())
  inspect(
    diagnostics.target_vcode.contains("CompareSetImmediate"),
    content="true",
  )
  inspect(diagnostics.target_vcode.contains("LoadConstant"), content="true")
  inspect(diagnostics.target_vcode.contains("CompareSet("), content="true")
}

///|
test "x64 tail calls validate hidden result-area clobbers with live roots" {
  for indirect in [false, true] {
    let abi = @x64.InternalAbi::new(
      7,
      12,
      [6, 2, 1, 8, 9],
      [0, 1, 2, 3, 4, 5, 6, 7],
      [0, 2, 1, 8, 9, 6, 7, 10],
      [0, 1, 2, 3, 4, 5, 6, 7],
    )
    let results : Array[@native.ValueType] = Array::make(9, I64)
    let session = @x64.DirectLoweringSession::new(
      "tail_result_area",
      Internal,
      [Ptr64, Ptr64, GcRef64],
      results,
      LoweringContext(abi),
    )
    let builder = @lowering.DirectBuilder::new(
      [Ptr64, Ptr64, GcRef64],
      session.sink(),
      call_abi=CallAbiElaboration(
        function_frame=FunctionRootFrameAbi(
          ExternalSymbol("frame.enter"),
          ExternalSymbol("frame.leave"),
        ),
      ),
    )
    builder.begin_function_roots(1)
    let params = builder.parameters()
    builder.define_function_root(params[2])
    let call = @native.NativeCall(
      if indirect {
        Indirect
      } else {
        Internal(CodeSymbol("callee"))
      },
      Signature([Ptr64, GcRef64], results),
      Internal,
      @native.CallBehavior::conservative(),
    )
    let operands = if indirect {
      [params[1], params[0], params[2]]
    } else {
      [params[0], params[2]]
    }
    builder.tail_call_with_metadata(
      call,
      operands,
      TerminatorMetadata(None, [params[2]]),
    )
    builder.finish()
    // Public selection always verifies, independently of the JIT's optional gate.
    let selected = session.finish_selected()
    @x64.compile_selected(selected, verify_allocation=true) |> ignore
  }
}

///|
test "x64 compact function masks verify and allocate loop block parameters" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let session = @x64.DirectLoweringSession::new(
    "compact_root_masks",
    Internal,
    [Ptr64, GcRef64],
    [],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new(
    [Ptr64, GcRef64],
    session.sink(),
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(512)
  let params = builder.parameters()
  builder.define_function_root(params[1])
  for live in [[params[1]], []] {
    builder.emit_with_metadata(
      Call(
        NativeCall(
          External(ExternalSymbol("collect")),
          Signature([Ptr64], []),
          Platform,
          @native.CallBehavior::conservative(),
        ),
      ),
      [params[0]],
      [],
      InstructionMetadata(None, live),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  @x64.compile_selected(session.finish_selected(), verify_allocation=true)
  |> ignore
}

///|
test "x64 pointer carrier aliases keep semantic types on every CFG edge" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let exercise = fn(pointer_result : Bool, form : Int32, cast : Bool) raise {
    let session = @x64.DirectLoweringSession::new(
      "typed_carrier_edges",
      Internal,
      [Ptr64, I64, I32],
      [I64],
      LoweringContext(abi),
    )
    let builder = @lowering.DirectBuilder::new(
      [Ptr64, I64, I32],
      session.sink(),
    )
    let params = builder.parameters()
    let from = if pointer_result { @native.ValueType::I64 } else { Ptr64 }
    let to = if pointer_result { @native.ValueType::Ptr64 } else { I64 }
    let input = if pointer_result { params[1] } else { params[0] }
    let converted = if cast {
      builder.emit_with_metadata(
        Convert(Bitcast(from, to)),
        [input],
        [to],
        @lowering.InstructionMetadata::empty(),
      )[0]
    } else {
      input
    }
    let target = builder.create_block([to])
    match form {
      0 => builder.jump(target, [converted])
      1 => builder.branch(params[2], target, [converted], target, [converted])
      2 =>
        builder.branch_int_compare(
          Equal,
          params[1],
          params[1],
          target,
          [converted],
          target,
          [converted],
        )
      3 =>
        builder.branch_int_compare_immediate(
          Equal,
          params[1],
          0UL,
          target,
          [converted],
          target,
          [converted],
        )
      _ =>
        builder.switch(
          params[2],
          [(0UL, target, [converted]), (1UL, target, [converted])],
          target,
          [converted],
        )
    }
    builder.switch_to_block(target)
    let argument = builder.block_parameters(target)[0]
    let bits = if pointer_result {
      builder.emit_with_metadata(
        Convert(Bitcast(Ptr64, I64)),
        [argument],
        [I64],
        @lowering.InstructionMetadata::empty(),
      )[0]
    } else {
      argument
    }
    builder.return_([bits])
    builder.finish()
    if cast {
      @x64.compile_selected(session.finish_selected(), verify_allocation=true)
      |> ignore
    } else {
      try session.finish_selected() |> ignore catch {
        error => assert_true(error.to_string().contains("EdgeClassMismatch"))
      } noraise {
        _ => fail("a missing semantic conversion was accepted")
      }
    }
  }
  for pointer_result in [true, false] {
    for form in 0..<5 {
      exercise(pointer_result, form, true)
    }
  }
  exercise(true, 0, false)
}

///|
test "x64 emits repeated mixed ABI groups at block-local positions" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let values : Array[@native.ValueType] = Array::make(9, I64)
  for _ in 0..<9 {
    values.push(F64)
  }
  values.push(V128)
  let parameters = [@native.ValueType::Ptr64, ..values]
  let session = @x64.DirectLoweringSession::new(
    "repeated_abi_groups",
    Internal,
    parameters,
    values,
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new(parameters, session.sink())
  let context = builder.parameters()[0]
  let block = builder.create_block(values)
  builder.jump(block, builder.parameters()[1:].to_owned())
  builder.switch_to_block(block)
  let mut arguments = builder.block_parameters(block)
  for _ in 0..<32 {
    let operands = [context, ..arguments]
    arguments = builder.emit_with_metadata(
      Call(
        NativeCall(
          Internal(CodeSymbol("callee")),
          Signature(parameters, values),
          Internal,
          @native.CallBehavior::conservative(),
        ),
      ),
      operands,
      values,
      @lowering.InstructionMetadata::empty(),
    )
  }
  builder.return_(arguments)
  builder.finish()
  let (object, _) = @x64.compile_selected(
    session.finish_selected(),
    verify_allocation=true,
  )
  // Every call needs its own transfer group, including stack/vector results.
  assert_eq(object.relocations().length(), 32)
}

///|
test "x64 raw-word ABI arguments retain their type when spilled" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  for from in [@native.ValueType::I64, Ptr64] {
    let to : @native.ValueType = if from == I64 { Ptr64 } else { I64 }
    for mode in 0..<3 {
      let params = [@native.ValueType::Ptr64] + Array::make(32, from)
      let call_params = [@native.ValueType::Ptr64] + Array::make(32, to)
      let session = @x64.DirectLoweringSession::new(
        "spilled_raw_word_arguments",
        Internal,
        params,
        [],
        LoweringContext(abi),
      )
      let builder = @lowering.DirectBuilder::new(params, session.sink())
      let operands = [builder.parameters()[0]]
      for value in builder.parameters()[1:] {
        operands.push(
          builder.emit_with_metadata(
            Convert(Bitcast(from, to)),
            [value],
            [to],
            @lowering.InstructionMetadata::empty(),
          )[0],
        )
      }
      let call = @native.NativeCall(
        if mode == 0 {
          External(ExternalSymbol("callee"))
        } else {
          Internal(CodeSymbol("callee"))
        },
        Signature(call_params, []),
        if mode == 0 {
          Platform
        } else {
          Internal
        },
        CallBehavior(
          ReadWrite,
          may_trap=true,
          may_unwind=false,
          gc_safepoint=false,
          cancellation_safepoint=false,
        ),
      )
      if mode == 2 {
        builder.tail_call_with_metadata(
          call,
          operands,
          TerminatorMetadata(None, []),
        )
      } else {
        builder.emit_with_metadata(
          Call(call),
          operands,
          [],
          @lowering.InstructionMetadata::empty(),
        )
        |> ignore
        builder.return_([])
      }
      builder.finish()
      @x64.compile_selected(session.finish_selected(), verify_allocation=true)
      |> ignore
    }
  }
}

///|
test "x64 direct selection emits immediate shifts, LEA, SIB loads, and proven zero-extend" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let session = @x64.DirectLoweringSession::new(
    "sib_and_immediates",
    Internal,
    [Ptr64, Ptr64, I32, I64],
    [I64],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new(
    [Ptr64, Ptr64, I32, I64],
    session.sink(),
  )
  let params = builder.parameters()
  let clean_index = builder.emit_with_metadata(
      IntBinaryImmediate(Add, 1UL),
      [params[2]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let dirty_index = builder.emit_with_metadata(
      Convert(I32WrapI64),
      [params[3]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let spec = @lowering.LoadSpec(
    W64,
    None,
    I64,
    16UL,
    Little,
    Some(MemoryOutOfBounds),
  )
  let first = builder.emit_with_metadata(
      LoadIndexed(spec, 3),
      [params[1], clean_index],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let second = builder.emit_with_metadata(
      LoadIndexed(spec, 3),
      [params[1], dirty_index],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let rotated = builder.emit_with_metadata(
      IntShiftImmediate(RotateRight, 14),
      [first],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let scaled_sum = builder.emit_with_metadata(
      IntAddShiftedLeft(2),
      [rotated, second],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let ctz = builder.emit_with_metadata(
      IntUnary(CountTrailingZeros),
      [scaled_sum],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([ctz])
  builder.finish()
  let selected = session.finish_selected()
  let diagnostics = @x64.diagnose_selected(selected)
  inspect(
    diagnostics.target_vcode.contains("ZeroExtendKnownI32"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("ExtendI32ToI64(Unsigned)"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("ScalarLoadIndexed"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntShiftImmediate"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntAddShiftedLeft"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("CountTrailingZeros"),
    content="true",
  )
  @x64.compile_selected(selected, verify_allocation=true) |> ignore
}

///|
test "x64 verifier rejects ZeroExtendKnownI32 on unproven I32 inputs" {
  fn build_fixture(
    proven_zero_extended : Bool,
  ) -> (@vcode.Function[@x64.X64Inst], @vcode.Instruction) {
    let builder : @vcode.Builder[@x64.X64Inst] = @vcode.Builder::new_with_protocol(
      "zero_extend_check",
      Platform,
      [I32],
      [I64],
    )
    let block = builder.entry_block()
    let arg_reg = @vcode.PhysicalReg(7, Int)
    let (_, incoming) = try! builder.append_body(
      block,
      IncomingReg(I32, arg_reg),
      [@vcode.Input::fixed(builder.parameter(0), arg_reg)],
      [@vcode.Output::any_location(I32).with_preference(arg_reg)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let source = if proven_zero_extended {
      let (_, masked) = try! builder.append_body(
        block,
        IntBinaryImmediate(W32, And, 0xFFUL),
        [@vcode.Input::any(incoming[0])],
        [@vcode.Output::any(I32)],
        [],
        @vcode.InstructionMetadata::empty(),
      )
      masked[0]
    } else {
      incoming[0]
    }
    let (convert_inst, widened) = try! builder.append_body(
      block,
      Convert(ZeroExtendKnownI32),
      [@vcode.Input::any(source)],
      [@vcode.Output::any(I64)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    try! (builder.append_body(
      block,
      OutgoingReg(I64, PhysicalReg(0, Int)),
      [@vcode.Input::any(widened[0])],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore)
    try! (builder.set_terminator(
      block,
      Return,
      [],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore)
    (builder.finish(), convert_inst)
  }

  let (valid_vcode, _) = build_fixture(true)
  @x64.verify_vcode(valid_vcode)
  @x64.compile(valid_vcode, verify_allocation=true) |> ignore

  let (invalid_vcode, convert_inst) = build_fixture(false)
  let rejected_convert = try {
    @x64.verify_vcode(invalid_vcode)
    false
  } catch {
    InvalidInstruction(instruction~, message~) =>
      instruction == convert_inst && message.contains("ZeroExtendKnownI32")
    _ => false
  }
  inspect(rejected_convert, content="true")
}

///|
test "x64 direct lowering selects ReverseBytes, IntWideMultiply, and vector/float zero fast paths" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let session = @x64.DirectLoweringSession::new(
    "bswap_wide_mul_vec_zero",
    Platform,
    [I32, I64, I64],
    [I64],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new([I32, I64, I64], session.sink())
  let params = builder.parameters()
  let swapped32 = builder.emit_with_metadata(
      IntUnary(ReverseBytes),
      [params[0]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let widened32 = builder.emit_with_metadata(
      Convert(I64ExtendI32(Unsigned)),
      [swapped32],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let swapped64 = builder.emit_with_metadata(
      IntUnary(ReverseBytes),
      [params[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let wide_product = builder.emit_with_metadata(
    IntWideMultiply(Unsigned),
    [swapped64, params[2]],
    [I64, I64],
    @lowering.InstructionMetadata::empty(),
  )
  let vec_zero = builder.emit_with_metadata(
      V128Const(0UL, 0UL),
      [],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let vec_ones = builder.emit_with_metadata(
      V128Const(0xFFFFFFFFFFFFFFFFUL, 0xFFFFFFFFFFFFFFFFUL),
      [],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let vec_xored = builder.emit_with_metadata(
      Vector(Bitwise(Xor)),
      [vec_zero, vec_ones],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let vec_lane = builder.emit_with_metadata(
      Vector(ExtractLane(I64x2, 0, None)),
      [vec_xored],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let fzero = builder.emit_with_metadata(
      F64Const(0UL),
      [],
      [F64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let fbits = builder.emit_with_metadata(
      Convert(Bitcast(F64, I64)),
      [fzero],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let sum1 = builder.emit_with_metadata(
      IntBinary(Add),
      [widened32, wide_product[0]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let sum2 = builder.emit_with_metadata(
      IntBinary(Add),
      [sum1, wide_product[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let sum3 = builder.emit_with_metadata(
      IntBinary(Add),
      [sum2, vec_lane],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let total = builder.emit_with_metadata(
      IntBinary(Add),
      [sum3, fbits],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([total])
  builder.finish()
  let selected = session.finish_selected()
  let diagnostics = @x64.diagnose_selected(selected)
  inspect(
    diagnostics.target_vcode.contains("IntUnary(W32, Rev)"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntUnary(W64, Rev)"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("ZeroExtendKnownI32"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntWideMultiply(W64, Unsigned)"),
    content="true",
  )
  @x64.compile_selected(selected, verify_allocation=true) |> ignore
}

///|
test "x64 verifier rejects IntWideMultiply with swapped low and high result registers" {
  fn build_fixture(
    swap_outputs : Bool,
  ) -> (@vcode.Function[@x64.X64Inst], @vcode.Instruction) {
    let builder : @vcode.Builder[@x64.X64Inst] = @vcode.Builder::new_with_protocol(
      "wide_mul_output_check",
      Platform,
      [I64, I64],
      [I64],
    )
    let block = builder.entry_block()
    let lhs_reg = @vcode.PhysicalReg(7, Int)
    let rhs_reg = @vcode.PhysicalReg(6, Int)
    let (_, lhs) = try! builder.append_body(
      block,
      IncomingReg(I64, lhs_reg),
      [@vcode.Input::fixed(builder.parameter(0), lhs_reg)],
      [@vcode.Output::any_location(I64).with_preference(lhs_reg)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let (_, rhs) = try! builder.append_body(
      block,
      IncomingReg(I64, rhs_reg),
      [@vcode.Input::fixed(builder.parameter(1), rhs_reg)],
      [@vcode.Output::any_location(I64).with_preference(rhs_reg)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let outputs = if swap_outputs {
      [
        @vcode.Output::fixed(I64, PhysicalReg(2, Int)),
        @vcode.Output::fixed(I64, PhysicalReg(0, Int)),
      ]
    } else {
      [
        @vcode.Output::fixed(I64, PhysicalReg(0, Int)),
        @vcode.Output::fixed(I64, PhysicalReg(2, Int)),
      ]
    }
    let (wide_mul_inst, product) = try! builder.append_body(
      block,
      IntWideMultiply(W64, Unsigned),
      [
        @vcode.Input::fixed(lhs[0], PhysicalReg(0, Int)),
        @vcode.Input::any(rhs[0]),
      ],
      outputs,
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let (_, sum) = try! builder.append_body(
      block,
      IntBinary(W64, Add),
      [@vcode.Input::any(product[0]), @vcode.Input::any(product[1])],
      [@vcode.Output::any(I64)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    try! (builder.append_body(
      block,
      OutgoingReg(I64, PhysicalReg(0, Int)),
      [@vcode.Input::any(sum[0])],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore)
    try! (builder.set_terminator(
      block,
      Return,
      [],
      [],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    |> ignore)
    (builder.finish(), wide_mul_inst)
  }

  let (valid_vcode, _) = build_fixture(false)
  @x64.verify_vcode(valid_vcode)
  @x64.compile(valid_vcode, verify_allocation=true) |> ignore

  let (swapped_vcode, wide_mul_inst) = build_fixture(true)
  let verify_matched = try {
    @x64.verify_vcode(swapped_vcode)
    false
  } catch {
    InvalidInstruction(instruction~, message~) =>
      instruction == wide_mul_inst && message.contains("[RAX, RDX]")
    _ => false
  }
  inspect(verify_matched, content="true")
  let compile_matched = try {
    @x64.compile(swapped_vcode) |> ignore
    false
  } catch {
    TargetValidationFailed(cause=InvalidInstruction(instruction~, message~)) =>
      instruction == wide_mul_inst && message.contains("[RAX, RDX]")
    _ => false
  }
  inspect(compile_matched, content="true")
}

///|
test "x64 modern ISA features, 3-part LEA, deduplicated v128 RIP pool, and AVX blend select compile cleanly" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let modern : @x64.X64Features = {
    popcnt: true,
    lzcnt: true,
    bmi1: true,
    bmi2: true,
    avx: true,
    fma: false,
  }
  let session = @x64.DirectLoweringSession::new(
    "modern_x64_codegen",
    Platform,
    [I32, I64, I64, F64, F64],
    [F64],
    LoweringContext(abi),
    features=modern,
  )
  let builder = @lowering.DirectBuilder::new(
    [I32, I64, I64, F64, F64],
    session.sink(),
  )
  let params = builder.parameters()
  let andn_val = builder.emit_with_metadata(
      IntAndNot,
      [params[1], params[2]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let shifted = builder.emit_with_metadata(
      IntBinary(ShiftLeft),
      [andn_val, params[2]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let lea3 = builder.emit_with_metadata(
      IntAddShiftedLeftImmediate(2, 64),
      [shifted, params[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let lea_shift0 = builder.emit_with_metadata(
      IntAddShiftedLeftImmediate(0, 32),
      [lea3, params[2]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let lea_shift4 = builder.emit_with_metadata(
      IntAddShiftedLeftImmediate(4, 64),
      [lea_shift0, params[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let lea_disp0 = builder.emit_with_metadata(
      IntAddShiftedLeftImmediate(2, 0),
      [lea_shift4, params[2]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let c1 = builder.emit_with_metadata(
      V128Const(0x0123456789ABCDEFUL, 0xFEDCBA9876543210UL),
      [],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let c2 = builder.emit_with_metadata(
      V128Const(0x0123456789ABCDEFUL, 0xFEDCBA9876543210UL),
      [],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let vx = builder.emit_with_metadata(
      Vector(Bitwise(Xor)),
      [c1, c2],
      [V128],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let lane0 = builder.emit_with_metadata(
      Vector(ExtractLane(I64x2, 0, None)),
      [vx],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let cond_sum = builder.emit_with_metadata(
      IntBinary(Add),
      [lea_disp0, lane0],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let cond32 = builder.emit_with_metadata(
      Convert(I32WrapI64),
      [cond_sum],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let cond_merged = builder.emit_with_metadata(
      IntBinary(Or),
      [cond32, params[0]],
      [I32],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let chosen = builder.emit_with_metadata(
      Select,
      [cond_merged, params[3], params[4]],
      [F64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([chosen])
  builder.finish()
  let selected = session.finish_selected()
  let diagnostics = @x64.diagnose_selected(selected, features=modern)
  inspect(
    diagnostics.target_vcode.contains("IntBinary(W64, AndNot)"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntShiftVariableBmi2(W64, Shlx)"),
    content="true",
  )
  inspect(
    diagnostics.target_vcode.contains("IntAddShiftedLeftImmediate(W64, 2, 64)"),
    content="true",
  )
  let compiler = @x64.CompilationSession(features=modern)
  let (object, _) = compiler.compile_selected(selected, verify_allocation=true)
  assert_eq(compiler.emitted_features(), {
    popcnt: false,
    lzcnt: false,
    bmi1: true,
    bmi2: true,
    avx: true,
    fma: false,
  })
  let bytes = object.code()
  let assembly = object.disassemble()
  assert_eq(assembly.filter(row => row.1.has_prefix(".quad ")).length(), 2)
  assert_true(assembly.any(row => row.1.has_prefix("vmovdqu ")))
  // Trailing deduplicated 16-byte constant pool appears exactly once at the end.
  inspect(bytes.length() >= 32, content="true")
  let tail = bytes[bytes.length() - 16:].to_owned()
  debug_inspect(
    tail,
    content=(
      #|[
      #|  0xef,
      #|  0xcd,
      #|  0xab,
      #|  0x89,
      #|  0x67,
      #|  0x45,
      #|  0x23,
      #|  0x01,
      #|  0x10,
      #|  0x32,
      #|  0x54,
      #|  0x76,
      #|  0x98,
      #|  0xba,
      #|  0xdc,
      #|  0xfe,
      #|]
    ),
  )
}

///|
test "x64 baseline CompilationSession rejects BMI2 variable shifts before emission" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let bmi2_only : @x64.X64Features = {
    ..@x64.X64Features::baseline(),
    bmi2: true,
  }
  let session = @x64.DirectLoweringSession::new(
    "bmi2_shift_mismatch",
    Platform,
    [I64, I64],
    [I64],
    LoweringContext(abi),
    features=bmi2_only,
  )
  let builder = @lowering.DirectBuilder::new([I64, I64], session.sink())
  let params = builder.parameters()
  let shifted = builder.emit_with_metadata(
      IntBinary(ShiftLeft),
      [params[0], params[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([shifted])
  builder.finish()
  let selected = session.finish_selected()
  let saw_emission = Ref(false)
  let baseline_compiler = @x64.CompilationSession(
    features=@x64.X64Features::baseline(),
  )
  let rejected = try {
    let _ = baseline_compiler.compile_selected(selected, on_event=fn(event) {
      if event is EmissionStarted {
        saw_emission.val = true
      }
    })
    false
  } catch {
    TargetValidationFailed(cause=InvalidInstruction(message~, ..)) =>
      message.contains("bmi2")
    _ => false
  }
  inspect(rejected, content="true")
  inspect(saw_emission.val, content="false")
}

///|
test "x64 lowers wide immediate subtraction as negated addition and reuses two-address registers" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let session = @x64.DirectLoweringSession::new(
    "wide_sub_and_reuse",
    Platform,
    [I64, I64, I64],
    [I64],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new([I64, I64, I64], session.sink())
  let params = builder.parameters()
  let sum = builder.emit_with_metadata(
      IntBinary(Add),
      [params[0], params[1]],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let rotated = builder.emit_with_metadata(
      IntShiftImmediate(RotateLeft, 7),
      [sum],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let xored = builder.emit_with_metadata(
      IntBinary(Xor),
      [params[2], rotated],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  let adjusted = builder.emit_with_metadata(
      IntBinaryImmediate(Sub, 0x4498517a7b3558c5UL),
      [xored],
      [I64],
      @lowering.InstructionMetadata::empty(),
    )[0]
  builder.return_([adjusted])
  builder.finish()
  let selected = session.finish_selected()
  let diagnostics = @x64.diagnose_selected(selected)
  inspect(
    diagnostics.target_vcode.contains("IntBinary(W64, Sub)"),
    content="false",
  )
  inspect(
    diagnostics.target_vcode.contains("13503953896175478587"),
    content="true",
  )
  let uses_r10 = diagnostics.object
    .disassemble()
    .any(entry => entry.1.contains("r10"))
  inspect(uses_r10, content="false")
}
