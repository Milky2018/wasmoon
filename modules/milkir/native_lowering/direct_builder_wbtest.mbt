///|
priv struct SinkTrace {
  operations : Array[Operation]
  operation_blocks : Array[Int32]
  operands : Array[Array[Int32]]
  result_types : Array[Array[@native.ValueType]]
  roots : Array[Array[Int32]]
  stack_maps : Array[@native.StackMapMetadata?]
  stack_objects : Array[(Int32, Int32)]
  terminated_blocks : Array[Int32]
  terminators : Array[TargetTerminator]
  terminator_sources : Array[@native.SourceLocation?]
  mut next_block : Int32
  mut next_value : Int32
  mut finished : Bool
}

///|
fn traced_sink(
  parameters : Array[Int32],
  entry_block : Int32,
  supports_bit_test_select~ : Bool = false,
  supports_int_binary_immediate~ : (IntBinaryOp, @native.ValueType, UInt64) -> Bool = fn(
    _,
    _,
    _,
  ) {
    true
  },
  supports_bit_test_immediate? : (@native.ValueType, UInt64) -> Bool,
) -> (TargetSink, SinkTrace) {
  let trace : SinkTrace = {
    operations: [],
    operation_blocks: [],
    operands: [],
    result_types: [],
    roots: [],
    stack_maps: [],
    stack_objects: [],
    terminated_blocks: [],
    terminators: [],
    terminator_sources: [],
    next_block: 701,
    next_value: 1001,
    finished: false,
  }
  let sink = TargetSink(
    fn() { parameters.copy() },
    fn() { entry_block },
    fn(parameter_types) {
      let block = trace.next_block
      trace.next_block += 13
      let values = parameter_types.map(_ => {
        let value = trace.next_value
        trace.next_value += 17
        value
      })
      (block, values)
    },
    fn(size, alignment) {
      let id = trace.stack_objects.length()
      trace.stack_objects.push((size, alignment))
      id
    },
    fn(_) { () },
    fn(block, operation, operands, result_types, _, roots, stack_map) {
      trace.operations.push(operation)
      trace.operation_blocks.push(block)
      trace.result_types.push(result_types)
      trace.operands.push(operands)
      trace.roots.push(roots)
      trace.stack_maps.push(stack_map)
      result_types.map(_ => {
        let value = trace.next_value
        trace.next_value += 17
        value
      })
    },
    fn(block, terminator, metadata) {
      trace.terminator_sources.push(metadata.source)
      trace.terminated_blocks.push(block)
      trace.terminators.push(terminator)
    },
    fn() { trace.finished = true },
    supports_bit_test_select~,
    supports_int_binary_immediate~,
    supports_bit_test_immediate?,
  )
  (sink, trace)
}

///|
fn platform_call(
  symbol : String,
  parameters : Array[@native.ValueType],
  results : Array[@native.ValueType],
  gc_safepoint~ : Bool = false,
) -> @native.NativeCall {
  NativeCall(
    External(ExternalSymbol(symbol)),
    Signature(parameters, results),
    Platform,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint~,
      cancellation_safepoint=false,
    ),
  )
}

///|
test "direct builder maps transient handles to non-dense target ids" {
  let (sink, trace) = traced_sink([101, 303], 509)
  let builder = DirectBuilder::new([I64, I64], sink)
  let parameters = builder.parameters()
  let result = builder.emit_value(IntBinary(Add), parameters, I64, None)
  builder.emit_effect(AtomicFence, [], None)
  builder.return_([result])
  builder.finish()
  debug_inspect(trace.operands, content="[[101, 303], []]")
  debug_inspect(trace.result_types, content="[[I64], []]")
  debug_inspect(trace.terminated_blocks, content="[509]")
  guard trace.terminators[0] is Return(returned) else {
    fail("expected return terminator")
  }
  debug_inspect(returned, content="[1001]")
  inspect(trace.finished, content="true")
}

///|
test "switch snapshots arguments and accepts a source before the block is flushed" {
  let (sink, trace) = traced_sink([101, 303], 509)
  let builder = DirectBuilder::new([I32, I32], sink)
  let parameters = builder.parameters()
  let target = builder.create_block([I32])
  let arguments = [parameters[0]]
  builder.switch(parameters[1], [(7UL, target, arguments)], target, arguments)
  arguments[0] = parameters[1]
  let source = @native.SourceLocation("switch.wat", 5, 2)
  builder.set_terminator_source(source)
  assert_true(trace.terminators.is_empty())
  builder.switch_to_block(target)
  guard trace.terminators[0] is Switch(303, [arm], 701, default_args) else {
    fail("expected a switch with mapped target ids")
  }
  assert_eq(arm.bits, 7UL)
  assert_eq(arm.target, 701)
  debug_inspect(arm.arguments, content="[101]")
  debug_inspect(default_args, content="[101]")
  assert_true(trace.terminator_sources[0] == Some(source))
  builder.return_([])
  builder.finish()
}

///|
test "direct builder elaborates caller roots in the lowering stream" {
  let (sink, trace) = traced_sink([11, 22], 509)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=CallAbiElaboration(
      root_scope=CallerRootScopeAbi(
        ExternalSymbol("runtime.push_roots"),
        ExternalSymbol("runtime.pop_roots"),
      ),
    ),
    root_scope_capacity=1,
  )
  let parameters = builder.parameters()
  let result = builder.emit_with_metadata(
      Call(platform_call("host.call", [Ptr64], [I64])),
      [parameters[0]],
      [I64],
      InstructionMetadata(None, [parameters[1]]),
    )[0]
  builder.return_([result])
  builder.finish()
  debug_inspect(trace.stack_objects, content="[(8, 16)]")
  inspect(trace.operations.length(), content="6")
  assert_true(trace.operations[0] is StackAddress(_))
  assert_true(trace.operations[1] is Store(_))
  assert_true(trace.operations[2] is I32Const(1U))
  guard trace.operations[3] is Call(push) else {
    fail("expected caller-root push")
  }
  guard trace.operations[4] is Call(actual) else {
    fail("expected original call")
  }
  guard trace.operations[5] is Call(pop) else {
    fail("expected caller-root pop")
  }
  guard push.callee is External(push_symbol) else {
    fail("expected external caller-root push")
  }
  guard actual.callee is External(actual_symbol) else {
    fail("expected external original call")
  }
  guard pop.callee is External(pop_symbol) else {
    fail("expected external caller-root pop")
  }
  inspect(push_symbol.name, content="runtime.push_roots")
  inspect(actual_symbol.name, content="host.call")
  inspect(pop_symbol.name, content="runtime.pop_roots")
  inspect(trace.operands[1][1], content="22")
  debug_inspect(trace.roots[4], content="[22]")
}

///|
test "direct builder does not reserve an unused caller-root stack object" {
  let (sink, trace) = traced_sink([], 509)
  let builder = DirectBuilder::new(
    [],
    sink,
    call_abi=CallAbiElaboration(
      root_scope=CallerRootScopeAbi(
        ExternalSymbol("runtime.push_roots"),
        ExternalSymbol("runtime.pop_roots"),
      ),
    ),
    root_scope_capacity=4,
  )
  inspect(trace.stack_objects.length(), content="0")
  let object = builder.create_stack_object(16, 16)
  let address = builder.emit_with_metadata(
      StackAddress(object),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  builder.return_([address])
  builder.finish()
  debug_inspect(trace.stack_objects, content="[(16, 16)]")
  assert_true(trace.operations[0] is StackAddress({ id: 0, }))
}

///|
test "direct builder assigns hidden allocation stack maps monotonically" {
  let (sink, trace) = traced_sink([11, 22, 33, 44], 509)
  let allocation_symbol = @native.ExternalSymbol("runtime.allocate")
  let builder = DirectBuilder::new(
    [Ptr64, I32, I32, I64],
    sink,
    call_abi=CallAbiElaboration(hidden_safepoints=[
      HiddenSafepointAbi(allocation_symbol, AllocationOperands),
    ]),
  )
  let parameters = builder.parameters()
  let call = platform_call(
    "runtime.allocate",
    [Ptr64, I32, I32, I64],
    [GcRef64],
    gc_safepoint=true,
  )
  let first = builder.emit_with_metadata(
      Call(call),
      parameters,
      [GcRef64],
      InstructionMetadata::empty(),
    )[0]
  let second = builder.emit_value(Call(call), parameters, GcRef64, None)
  builder.return_([first, second])
  builder.finish()
  inspect(trace.operations.length(), content="4")
  assert_true(trace.operations[0] is I32Const(0U))
  assert_true(trace.operations[2] is I32Const(1U))
  guard trace.operations[1] is Call(first_call) else {
    fail("expected first allocation call")
  }
  guard trace.operations[3] is Call(second_call) else {
    fail("expected second allocation call")
  }
  inspect(first_call.signature.params.length(), content="5")
  inspect(second_call.signature.params.length(), content="5")
  debug_inspect(trace.operands[1], content="[11, 22, 33, 44, 1001]")
  guard trace.stack_maps[1] is Some(first_map) else {
    fail("expected first hidden stack map")
  }
  guard trace.stack_maps[3] is Some(second_map) else {
    fail("expected second hidden stack map")
  }
  inspect(first_map.id, content="0")
  inspect(first_map.argument_root_count, content="1")
  inspect(second_map.id, content="1")
  inspect(second_map.argument_root_count, content="1")
}

///|
test "immediate comparison contract requires one integer and boolean result" {
  for ty in [@native.ValueType::I32, I64] {
    inspect(
      verify_operation_contract(IntCompareImmediate(Equal, 42UL), [ty], [I32])
      is None,
      content="true",
    )
  }
  let malformed : Array[(Array[@native.ValueType], Array[@native.ValueType])] = [
    ([F64], [I32]),
    ([I32, I32], [I32]),
    ([I64], [I64]),
    ([], [I32]),
  ]
  for (inputs, outputs) in malformed {
    inspect(
      verify_operation_contract(
        IntCompareImmediate(Equal, 42UL),
        inputs,
        outputs,
      )
      is Some(_),
      content="true",
    )
  }
}

///|
test "function roots store definitions once and change precise masks at calls" {
  let (sink, trace) = traced_sink([11, 22], 0)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(1)
  let parameters = builder.parameters()
  builder.define_function_root(parameters[1])
  for live in [[parameters[1]], []] {
    builder.emit_with_metadata(
      Call(platform_call("guest", [Ptr64], [], gc_safepoint=true)),
      [parameters[0]],
      [],
      InstructionMetadata(None, live),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  let calls = trace.operations.filter_map(operation => {
    match operation {
      Call(call) =>
        match call.callee {
          External(symbol) => Some(symbol.name)
          _ => None
        }
      _ => None
    }
  })
  debug_inspect(
    calls,
    content="[\"frame.enter\", \"guest\", \"guest\", \"frame.leave\"]",
  )
  assert_eq(
    trace.operations
    .filter(operation => operation is Store(spec) && spec.value_type == GcRef64)
    .length(),
    1,
  )
  debug_inspect(
    trace.operations.filter_map(operation => {
      match operation {
        I64Const(bits) => Some(bits)
        _ => None
      }
    }),
    content="[0, 1, 0]",
  )
}

///|
test "function root masks cross word boundaries without retaining dead slots" {
  let (sink, trace) = traced_sink(Array::makei(66, index => 100 + index), 0)
  let builder = DirectBuilder::new(
    [Ptr64] + Array::make(65, GcRef64),
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(65)
  let parameters = builder.parameters()
  for value in parameters[1:] {
    builder.define_function_root(value)
  }
  builder.emit_with_metadata(
    Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
    [parameters[0]],
    [],
    InstructionMetadata(None, [parameters[1], parameters[65]]),
  )
  |> ignore
  builder.emit_with_metadata(
    Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
    [parameters[0]],
    [],
    InstructionMetadata::empty(),
  )
  |> ignore
  builder.return_([])
  builder.finish()
  debug_inspect(
    trace.operations.filter_map(operation => {
      match operation {
        I64Const(bits) => Some(bits)
        _ => None
      }
    }),
    content="[0, 0, 1, 1, 0, 0]",
  )
}

///|
test "sparse function roots bound mask code growth across safepoints" {
  let capacity = 8192
  let points = 64
  let (sink, trace) = traced_sink([100, 101], 0)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(capacity)
  let parameters = builder.parameters()
  builder.define_function_root(parameters[1])
  for index in 0..<points {
    builder.emit_with_metadata(
      Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
      [parameters[0]],
      [],
      InstructionMetadata(
        None,
        if index % 2 == 0 {
          [parameters[1]]
        } else {
          []
        },
      ),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  let mask_stores = trace.operations
    .filter(operation => {
      match operation {
        Store(spec) | StoreIndexed(spec, _) => spec.value_type == I64
        _ => false
      }
    })
    .length()
  // Entry zeroing and repeated sparse safepoints both keep bounded VCode.
  assert_true(mask_stores <= (points + 1) * 8)
  let initial_fill = for operation in trace.operations {
    if operation is StoreRepeated64(offset, count, bits) {
      break Some((offset, count, bits))
    }
  } nobreak {
    None
  }
  assert_eq(
    initial_fill,
    Some((0UL, (capacity / 64).reinterpret_as_uint(), 0UL)),
  )
  // Repeated mask writes must not multiply CFG cycles and liveness sets.
  assert_eq(trace.terminated_blocks.length(), 1)
}

///|
test "root aliases defined on sibling paths publish their slot on both paths" {
  let (sink, trace) = traced_sink([11, 22, 33], 0)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64, I32],
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(2)
  let parameters = builder.parameters()
  let left = builder.create_block([])
  let right = builder.create_block([])
  builder.branch(parameters[2], left, [], right, [])
  for block in [left, right] {
    builder.switch_to_block(block)
    // MilkIR copies can forward the same native handle from two distinct SSA
    // binding sites. Neither sibling's store dominates the other sibling.
    builder.define_function_root(parameters[1])
    builder.emit_with_metadata(
      Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
      [parameters[0]],
      [],
      InstructionMetadata(None, [parameters[1]]),
    )
    |> ignore
    builder.return_([])
  }
  builder.finish()
  assert_eq(
    trace.operations
    .filter(operation => operation is Store(spec) && spec.value_type == GcRef64)
    .length(),
    2,
  )
}

///|
test "registered function frames own roots without duplicate SSA call transport" {
  let (sink, trace) = traced_sink([11, 22], 0)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
      ),
    ),
  )
  builder.begin_function_roots(1)
  let parameters = builder.parameters()
  builder.define_function_root(parameters[1])
  builder.emit_with_metadata(
    Call(platform_call("guest", [Ptr64], [], gc_safepoint=true)),
    [parameters[0]],
    [],
    InstructionMetadata(
      None,
      [parameters[1]],
      stack_map=StackMapMetadata(9, argument_root_count=0),
    ),
  )
  |> ignore
  builder.return_([])
  builder.finish()
  let mut observed = false
  for index, operation in trace.operations {
    if operation is Call(call) &&
      call.callee is External(symbol) &&
      symbol.name == "guest" {
      observed = true
      assert_eq(trace.roots[index], [])
      guard trace.stack_maps[index] is Some(site) else {
        fail("function-root admission lost call-site metadata")
      }
      assert_eq(site.id, 9)
      assert_eq(site.argument_root_count, 0)
      assert_true(call.behavior.gc_safepoint)
    }
  }
  assert_true(observed)
  assert_eq(
    trace.operations
    .filter(operation => operation is Store(spec) && spec.value_type == GcRef64)
    .length(),
    1,
  )
}

///|
test "repeated word stores enforce typed positive ranges without safepoints" {
  let operation = StoreRepeated64(24UL, 65U, 0xFEDCBA9876543210UL)
  assert_true(verify_operation_contract(operation, [Ptr64], []) is None)
  for
    invalid in [
      StoreRepeated64(0UL, 0U, 0UL),
      StoreRepeated64(0xFFFFFFFFFFFFFFF8UL, 2U, 0UL),
    ] {
    assert_true(verify_operation_contract(invalid, [Ptr64], []) is Some(_))
  }
  assert_true(verify_operation_contract(operation, [I64], []) is Some(_))
  assert_true(verify_operation_contract(operation, [Ptr64], [I64]) is Some(_))
  let semantics = operation.semantics()
  assert_eq(semantics.memory, Write)
  assert_false(semantics.gc_safepoint)
  assert_false(semantics.cancellation_safepoint)
  assert_false(semantics.may_trap)
}

///|
fn framed_trace(
  types : Array[@native.ValueType],
  capacity : Int32,
  preserves_mask~ : Bool = true,
) -> (DirectBuilder, SinkTrace) {
  let (sink, trace) = traced_sink(Array::makei(types.length(), i => 100 + i), 0)
  let builder = DirectBuilder::new(
    types,
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
        preserves_mask~,
      ),
    ),
  )
  builder.begin_function_roots(capacity)
  (builder, trace)
}

///|
test "straight-line masks publish changed boundary words without repeated stores" {
  let (builder, trace) = framed_trace([Ptr64] + Array::make(65, GcRef64), 65)
  let parameters = builder.parameters()
  for root in parameters[1:] {
    builder.define_function_root(root)
  }
  for
    live in [[parameters[1]], [parameters[1]], [parameters[1], parameters[65]]] {
    builder.emit_with_metadata(
      Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
      [parameters[0]],
      [],
      InstructionMetadata(None, live),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  debug_inspect(
    trace.operations.filter_map(operation => {
      match operation {
        I64Const(bits) => Some(bits)
        _ => None
      }
    }),
    content="[0, 0, 1, 1]",
  )
}

///|
test "unknown loop predecessors restore every function mask word" {
  let (builder, trace) = framed_trace(
    [Ptr64] + Array::make(65, GcRef64) + [I32],
    65,
  )
  let parameters = builder.parameters()
  for root in parameters[1:66] {
    builder.define_function_root(root)
  }
  let collect = platform_call("collect", [Ptr64], [], gc_safepoint=true)
  builder.emit_with_metadata(
    Call(collect),
    [parameters[0]],
    [],
    InstructionMetadata(None, [parameters[1]]),
  )
  |> ignore
  let left = builder.create_block([])
  let right = builder.create_block([])
  let done = builder.create_block([])
  builder.branch(parameters[66], left, [], right, [])
  builder.switch_to_block(left)
  builder.emit_with_metadata(
    Call(collect),
    [parameters[0]],
    [],
    InstructionMetadata(None, [parameters[1]]),
  )
  |> ignore
  builder.branch(parameters[66], done, [], right, [])
  builder.switch_to_block(right)
  builder.emit_with_metadata(
    Call(collect),
    [parameters[0]],
    [],
    InstructionMetadata(None, [parameters[65]]),
  )
  |> ignore
  builder.jump(left, [])
  builder.switch_to_block(done)
  builder.return_([])
  builder.finish()
  let writes : Array[Array[UInt64]] = []
  let pending : Array[UInt64] = []
  for operation in trace.operations {
    match operation {
      I64Const(bits) => pending.push(bits)
      Call(call) => {
        if call.callee is External(symbol) && symbol.name == "collect" {
          writes.push(pending.copy())
        }
        pending.clear()
      }
      _ => ()
    }
  }
  // Ignore entry-block elision: both unknown predecessors must overwrite
  // every word, including clearing a bit set on the loop's other path.
  debug_inspect(writes[1:].to_owned(), content="[[1, 0], [0, 1]]")
}

///|
test "returns-twice calls discard known masks before resuming ordinary code" {
  let (builder, trace) = framed_trace([Ptr64], 65)
  let checkpoint = @native.NativeCall(
    External(ExternalSymbol("checkpoint")),
    Signature([Ptr64], []),
    Platform,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
      returns_twice=true,
    ),
  )
  for
    call in [
      checkpoint,
      platform_call("collect", [Ptr64], [], gc_safepoint=true),
    ] {
    builder.emit_with_metadata(
      Call(call),
      [builder.parameters()[0]],
      [],
      InstructionMetadata::empty(),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  debug_inspect(
    trace.operations.filter_map(operation => {
      match operation {
        I64Const(bits) => Some(bits)
        _ => None
      }
    }),
    content="[0, 0, 0, 0]",
  )
}

///|
test "unknown frame providers retain complete mask writes" {
  let (builder, trace) = framed_trace([Ptr64], 65, preserves_mask=false)
  for _ in 0..<2 {
    builder.emit_with_metadata(
      Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
      [builder.parameters()[0]],
      [],
      InstructionMetadata::empty(),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  debug_inspect(
    trace.operations.filter_map(operation => {
      match operation {
        I64Const(bits) => Some(bits)
        _ => None
      }
    }),
    content="[0, 0, 0, 0, 0, 0]",
  )
}

///|
fn trace_has_call_free_path(
  trace : SinkTrace,
  start : Int32,
  target : Int32,
) -> Bool {
  let calls : Map[Int32, Bool] = Map([])
  for index, operation in trace.operations {
    if operation is Call(_) {
      calls[trace.operation_blocks[index]] = true
    }
  }
  let pending = [start]
  let seen : Map[Int32, Bool] = Map([])
  while pending.pop() is Some(block) {
    if seen.contains(block) || calls.contains(block) {
      continue
    }
    if block == target {
      return true
    }
    seen[block] = true
    for index, owner in trace.terminated_blocks {
      if owner != block {
        continue
      }
      match trace.terminators[index] {
        Jump(next, _) => pending.push(next)
        Branch(_, yes, _, no, _)
        | BranchIntCompare(_, _, _, yes, _, no, _)
        | BranchIntCompareImmediate(_, _, _, yes, _, no, _)
        | BranchFloatCompare(_, _, _, yes, _, no, _)
        | BranchBitTest(_, _, _, yes, _, no, _)
        | BranchBitTestImmediate(_, _, _, yes, _, no, _) => {
          pending.push(yes)
          pending.push(no)
        }
        _ => ()
      }
    }
  }
  false
}

///|
test "checked function root links retain helper fallbacks and a call-free body path" {
  let (sink, trace) = traced_sink([11, 22], 509)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=CallAbiElaboration(
      function_frame=FunctionRootFrameAbi(
        ExternalSymbol("frame.enter"),
        ExternalSymbol("frame.leave"),
        inline_layout=Some({
          execution_offset: -16,
          active_offset: 0,
          head_offset: 8,
        }),
      ),
    ),
  )
  builder.begin_function_roots(1)
  let body = builder.entry_block()
  assert_true(body.id != 0)
  builder.define_function_root(builder.parameters()[1])
  builder.return_([])
  builder.finish()
  let body_target = builder.target_blocks[body.id]
  assert_true(trace_has_call_free_path(trace, 509, body_target))
  let mut returned = -1
  let mut enter = -1
  let mut leave = -1
  for index, operation in trace.operations {
    if operation is Call(call) && call.callee is External(symbol) {
      if symbol.name == "frame.enter" {
        enter = trace.operation_blocks[index]
      }
      if symbol.name == "frame.leave" {
        leave = trace.operation_blocks[index]
      }
    }
  }
  for index, terminator in trace.terminators {
    if terminator is Return(_) {
      returned = trace.terminated_blocks[index]
    }
  }
  assert_true(enter >= 0 && leave >= 0 && returned >= 0)
  assert_true(trace_has_call_free_path(trace, body_target, returned))
  assert_true(
    trace.terminators.any(terminator => {
      terminator is BranchIntCompare(Equal, _, _, _, _, no, _) && no == leave
    }),
  )
}

///|
test "sparse root selection publishes only at collecting calls" {
  let frame = FunctionRootFrameAbi(
    ExternalSymbol("frame.enter"),
    ExternalSymbol("frame.leave"),
  )
  assert_true(
    CallAbiElaboration(function_frame=frame)
    .for_root_capacity(1)
    .has_function_frame(),
  )
  let abi = CallAbiElaboration(function_frame=frame, scoped_root_limit=4).for_root_capacity(
    1,
  )
  assert_false(abi.has_function_frame())
  assert_true(
    CallAbiElaboration(function_frame=frame, scoped_root_limit=4)
    .for_root_capacity(5)
    .has_function_frame(),
  )
  let (sink, trace) = traced_sink([11, 22], 0)
  let builder = DirectBuilder::new(
    [Ptr64, GcRef64],
    sink,
    call_abi=abi,
    root_scope_capacity=1,
  )
  builder.begin_function_roots(1)
  let parameters = builder.parameters()
  builder.define_function_root(parameters[1])
  assert_true(trace.operations.is_empty())
  builder.emit_with_metadata(
    Call(platform_call("guest", [Ptr64], [], gc_safepoint=true)),
    [parameters[0]],
    [],
    InstructionMetadata(None, [parameters[1]]),
  )
  |> ignore
  builder.return_([])
  builder.finish()
  let calls = trace.operations.filter_map(op => {
    match op {
      Call(call) =>
        match call.callee {
          External(symbol) => Some(symbol.name)
          _ => None
        }
      _ => None
    }
  })
  assert_eq(calls, ["frame.enter", "guest", "frame.leave"])
  assert_eq(
    trace.operations
    .filter(op => op is Store(spec) && spec.value_type == GcRef64)
    .length(),
    1,
  )
}

///|
test "call frames reuse bounded storage while shrinking the precise live prefix" {
  let frame = FunctionRootFrameAbi(
    ExternalSymbol("frame.enter"),
    ExternalSymbol("frame.leave"),
  )
  let abi = CallAbiElaboration(function_frame=frame, scoped_root_limit=65).for_root_capacity(
    65,
  )
  let types : Array[@native.ValueType] = [Ptr64]
  let ids = [1]
  for index in 0..<65 {
    types.push(GcRef64)
    ids.push(index + 2)
  }
  let (sink, trace) = traced_sink(ids, 0)
  let builder = DirectBuilder::new(
    types,
    sink,
    call_abi=abi,
    root_scope_capacity=65,
  )
  let params = builder.parameters()
  for length in [65, 1] {
    let roots = params[1:1 + length].to_owned()
    let site = @native.StackMapMetadata(length, argument_root_count=0)
    builder.emit_with_metadata(
      Call(platform_call("collect", [Ptr64], [], gc_safepoint=true)),
      [params[0]],
      [],
      InstructionMetadata(None, roots, stack_map=site),
    )
    |> ignore
  }
  builder.return_([])
  builder.finish()
  assert_eq(trace.stack_objects, [(32, 16), (520, 16), (16, 8)])
  let mut observed = 0
  for index, op in trace.operations {
    if op is Call(call) &&
      call.callee is External(symbol) &&
      symbol.name == "collect" {
      assert_true(trace.roots[index].is_empty())
      assert_eq(
        trace.stack_maps[index],
        Some(
          StackMapMetadata(
            if observed == 0 {
              65
            } else {
              1
            },
            argument_root_count=0,
          ),
        ),
      )
      observed += 1
    }
  }
  assert_eq(observed, 2)
  assert_eq(
    trace.operations
    .filter(op => op is Store(spec) && spec.value_type == GcRef64)
    .length(),
    66,
  )
}

///|
test "direct builder power-of-two unsigned remainder honors sink immediate capability" {
  let (sink_imm, trace_imm) = traced_sink([11], 0)
  let builder_imm = DirectBuilder::new([I64], sink_imm)
  let x_imm = builder_imm.parameters()[0]
  let rem_imm = builder_imm.emit_value(
    IntBinaryImmediate(UnsignedRem, 1UL << 32),
    [x_imm],
    I64,
    None,
  )
  builder_imm.return_([rem_imm])
  builder_imm.finish()
  debug_inspect(
    trace_imm.operations,
    content="[IntBinaryImmediate(And, 4294967295)]",
  )

  let (sink_reg, trace_reg) = traced_sink([11], 0, supports_int_binary_immediate=fn(
    _,
    _,
    _,
  ) {
    false
  })
  let builder_reg = DirectBuilder::new([I64], sink_reg)
  let x_reg = builder_reg.parameters()[0]
  let rem_reg = builder_reg.emit_value(
    IntBinaryImmediate(UnsignedRem, 1UL << 32),
    [x_reg],
    I64,
    None,
  )
  builder_reg.return_([rem_reg])
  builder_reg.finish()
  debug_inspect(
    trace_reg.operations,
    content="[I64Const(4294967295), IntBinary(And)]",
  )
}

///|
test "direct builder bitfield expansion honors sink immediate capability" {
  let (sink_imm, trace_imm) = traced_sink([11], 0)
  let builder_imm = DirectBuilder::new([I32], sink_imm)
  let x_imm = builder_imm.parameters()[0]
  let extracted_imm = builder_imm.emit_value(
    IntExtractBits(8, 4),
    [x_imm],
    I32,
    None,
  )
  let shifted_imm = builder_imm.emit_value(
    IntLowBitsShiftLeft(4, 3),
    [extracted_imm],
    I32,
    None,
  )
  builder_imm.return_([shifted_imm])
  builder_imm.finish()
  debug_inspect(
    trace_imm.operations,
    content=(
      #|[
      #|  IntShiftImmediate(UnsignedShiftRight, 8),
      #|  IntBinaryImmediate(And, 15),
      #|  IntShiftImmediate(ShiftLeft, 3),
      #|  IntBinaryImmediate(And, 120),
      #|]
    ),
  )

  let (sink_reg, trace_reg) = traced_sink([11], 0, supports_int_binary_immediate=fn(
    _,
    _,
    _,
  ) {
    false
  })
  let builder_reg = DirectBuilder::new([I32], sink_reg)
  let x_reg = builder_reg.parameters()[0]
  let extracted_reg = builder_reg.emit_value(
    IntExtractBits(8, 4),
    [x_reg],
    I32,
    None,
  )
  let shifted_reg = builder_reg.emit_value(
    IntLowBitsShiftLeft(4, 3),
    [extracted_reg],
    I32,
    None,
  )
  builder_reg.return_([shifted_reg])
  builder_reg.finish()
  debug_inspect(
    trace_reg.operations,
    content=(
      #|[
      #|  IntShiftImmediate(UnsignedShiftRight, 8),
      #|  I32Const(15),
      #|  IntBinary(And),
      #|  IntShiftImmediate(ShiftLeft, 3),
      #|  I32Const(120),
      #|  IntBinary(And),
      #|]
    ),
  )
}

///|
test "direct builder canonicalizes unsupported bit-test select operations and masks" {
  let (sink_fallback, trace_fallback) = traced_sink([11, 22, 33, 44], 0)
  let b1 = DirectBuilder::new([I32, I32, GcRef64, GcRef64], sink_fallback)
  let p1 = b1.parameters()
  let imm_sel = b1.emit_value(
    IntBitTestSelectImmediate(false, 7UL),
    [p1[0], p1[2], p1[3]],
    GcRef64,
    None,
  )
  let reg_sel = b1.emit_value(
    IntBitTestSelect(true),
    [p1[0], p1[1], imm_sel, p1[3]],
    GcRef64,
    None,
  )
  b1.return_([reg_sel])
  b1.finish()
  debug_inspect(
    trace_fallback.operations,
    content=(
      #|[
      #|  IntBinaryImmediate(And, 7),
      #|  I32Const(0),
      #|  IntCompare(Equal),
      #|  Select,
      #|  IntBinary(And),
      #|  I32Const(0),
      #|  IntCompare(NotEqual),
      #|  Select,
      #|]
    ),
  )

  let (sink_mask, trace_mask) = traced_sink(
    [11, 22, 33],
    0,
    supports_bit_test_select=true,
    supports_bit_test_immediate=fn(_, _) { false },
  )
  let b2 = DirectBuilder::new([I64, Ptr64, Ptr64], sink_mask)
  let p2 = b2.parameters()
  let lowered = b2.emit_value(
    IntBitTestSelectImmediate(true, 0x12345UL),
    [p2[0], p2[1], p2[2]],
    Ptr64,
    None,
  )
  b2.return_([lowered])
  b2.finish()
  debug_inspect(
    trace_mask.operations,
    content="[I64Const(74565), IntBitTestSelect(true)]",
  )
}
