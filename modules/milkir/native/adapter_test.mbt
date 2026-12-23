///|
fn test_builder(
  parameter_types : Array[@native_types.ValueType],
  call_abi? : @lowering.CallAbiElaboration,
) -> @lowering.DirectBuilder {
  let next = Ref(parameter_types.length())
  let sink = @lowering.TargetSink(
    fn() { Array::makei(parameter_types.length(), i => i) },
    fn() { 0 },
    fn(types) {
      (
        1,
        types.map(_ => {
          let value = next.val
          next.val += 1
          value
        }),
      )
    },
    fn(_, _) { 0 },
    fn(_) { () },
    fn(_, _, _, types, _, _, _) {
      types.map(_ => {
        let value = next.val
        next.val += 1
        value
      })
    },
    fn(_, _, _) { () },
    fn() { () },
  )
  @lowering.DirectBuilder::new(parameter_types, sink, call_abi?)
}

///|
test "adapter completion keeps the first result contract and invokes its callback once" {
  let builder = test_builder([])
  let completed = Ref(0)
  let context = @native.InstructionContext(
    builder,
    [],
    [],
    [I32],
    [],
    [],
    None,
    [],
    fn(_) { completed.val += 1 },
  )
  context.finish_operation(I32Const(42U), [])
  assert_true(context.status() is None)
  assert_eq(context.results().length(), 1)
  context.finish_operation(I32Const(43U), [])
  assert_eq(
    context.status(),
    Some("dialect instruction completed more than once"),
  )
  assert_eq(completed.val, 1)
  builder.return_([])
  builder.finish()
}

///|
test "adapter calls preserve deferred hidden-safepoint ABI errors at builder finish" {
  let symbol = @native_types.ExternalSymbol("runtime.allocate")
  let builder = test_builder(
    [I32],
    call_abi=CallAbiElaboration(hidden_safepoints=[
      HiddenSafepointAbi(symbol, I32ConstantOperand(0)),
    ]),
  )
  let context = @native.InstructionContext(
    builder,
    [],
    [],
    [],
    [],
    [],
    None,
    [],
    fn(_) { () },
  )
  let call = @native_types.NativeCall(
    External(symbol),
    Signature([I32], []),
    Platform,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=true,
      cancellation_safepoint=false,
    ),
  )
  context.finish_call(call, builder.parameters())
  assert_true(context.status() is None)
  builder.return_([])
  try builder.finish() catch {
    InvalidCallAbi(message~) =>
      assert_true(message.contains("supported compile-time constant"))
  } noraise {
    _ => fail("dynamic hidden root count escaped final ABI validation")
  }
}
