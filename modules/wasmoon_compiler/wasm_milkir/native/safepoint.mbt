///|
/// Expand only after semantic optimization and leaf inlining. A poll is an
/// effectful boundary even when its countdown avoids the runtime call. The
/// slow call uses the ordinary precise-root and conservative reentry contract.
fn lower_safepoint_poll(
  context : @milkir_native.InstructionContext,
  environment : Environment,
) -> Unit {
  if environment.poll_budget_offset is Some(offset) {
    lower_bound_poll(context, environment, offset)
    return
  }
  emit_slow_poll(context, environment, context.environment()[0])
  context.finish_void()
}

///|
fn load_poll_budget_address(
  context : @milkir_native.InstructionContext,
  vmctx : @lowering.Value,
  offset : Int32,
) -> @lowering.Value {
  if offset < -256 || offset >= 0 {
    return heap_load(context, vmctx, offset, Ptr64)
  }
  // The prefix precedes the context pointer. Encode the byte displacement
  // directly so native targets can use a signed-offset load.
  context.emit(
    Load(
      LoadSpec(
        W64,
        None,
        Ptr64,
        offset.to_int64().reinterpret_as_uint64(),
        Little,
        None,
      ),
    ),
    [vmctx],
    [Ptr64],
  )[0]
}

///|
fn lower_bound_poll(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  offset : Int32,
) -> Unit {
  let slow = context.create_block([])
  let done = context.create_block([])
  if environment.debit_bound_counter {
    let vmctx = context.environment()[0]
    context.branch_bound_counter(vmctx, offset, slow, done)
    context.switch_to_block(slow)
    emit_slow_poll(context, environment, vmctx)
    context.jump(done, [])
    context.switch_to_block(done)
    context.finish_void()
    return
  }
  let decrement = context.create_block([])
  let boundary = context.create_block([])
  let vmctx = context.environment()[0]
  let address = load_poll_budget_address(context, vmctx, offset)
  require_poll_pointer(context, address, slow)
  let budget = heap_load(context, address, 0, I32)
  context.branch_int_compare_immediate(
    SignedGreaterThan,
    budget,
    1UL,
    decrement,
    [],
    boundary,
    [],
  )
  context.switch_to_block(decrement)
  let remaining = context.emit(IntBinaryImmediate(Sub, 1UL), [budget], [I32])[0]
  heap_store(context, address, 0, remaining, I32)
  context.jump(done, [])
  context.switch_to_block(boundary)
  context.branch_int_compare_immediate(Equal, budget, 1UL, slow, [], done, [])
  context.switch_to_block(slow)
  emit_slow_poll(context, environment, vmctx)
  context.jump(done, [])
  context.switch_to_block(done)
  context.finish_void()
}

///|
fn emit_slow_poll(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  vmctx : @lowering.Value,
) -> Unit {
  context.emit_call(
    NativeCall(
      External((environment.runtime_symbol)(CancelPoll)),
      Signature([Ptr64], []),
      Platform,
      @native_types.CallBehavior::conservative(),
    ),
    [vmctx],
    [],
  )
  |> ignore
}
