///|
test "frames preserve the callee-saved temporary used by late parallel moves" {
  // Returning the two integer arguments in reverse order forces a transfer cycle.
  let abi = InternalAbi::new(7, 12, [0, 1], [], [0, 1], [])
  let params : Array[@native.ValueType] = [Ptr64, I64, I64]
  let results : Array[@native.ValueType] = [I64, I64]
  let session = DirectLoweringSession::new(
    "swap_integer_results",
    Internal,
    params,
    results,
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new(params, session.sink())
  let args = builder.parameters()
  builder.return_([args[2], args[1]])
  builder.finish()
  let function = session.finish_selected().constructed.function
  let allocation = allocate(function)
  let frame = plan_frame(function, allocation)
  assert_true(
    frame.saved_registers().any(saved => saved.0 == int_transfer_scratch()),
  )
  emit(function, allocation, frame) |> ignore
}

///|
test "x64 integer homes prefer all caller-saved registers before RBX" {
  let integer_homes = allocatable_physical_regs().filter(reg => reg.class == Int)
  debug_inspect(
    integer_homes.map(reg => reg.id),
    content="[0, 1, 2, 6, 7, 8, 9, 3, 12, 13, 14]",
  )
}
