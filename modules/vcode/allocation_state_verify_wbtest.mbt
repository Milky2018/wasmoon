///|
test "UseDef requires the input and invalidates other copies of the old value" {
  let builder : Builder[Unit] = Builder("update", [I64])
  let entry = builder.entry_block()
  let value = builder.parameter(0)
  let metadata = InstructionMetadata::empty()
  let (update, _) = builder.append_body(
    entry,
    (),
    [Input::any(value), Input::any(value)],
    [],
    [],
    metadata,
  )
  let read = builder.set_terminator(
    entry,
    (),
    [Input::any(value)],
    [],
    [],
    metadata,
  )
  let function = builder.finish()
  // SSA builders emit separate uses and defs. Exercise the shared in-place role.
  function.operands[0] = { ..function.operands[0], role: UseDef, }
  let home = PhysicalReg(0, Int)
  let temp = PhysicalReg(1, Int)
  let allocation = Allocation::for_function(function)
  allocation.assign_value(value, Register(home)) |> ignore
  allocation.assign_operand(update, 0, temp) |> ignore
  allocation.assign_operand(update, 1, home) |> ignore
  allocation.assign_operand(read, 0, home) |> ignore
  try verify_allocated(function, allocation) catch {
    MissingReload(instruction~, operand=0) => assert_eq(instruction, update)
    error => fail("\{error}")
  } noraise {
    _ => fail("expected the read side of UseDef to require the input")
  }
  allocation.add_edit(
    Edit::register_move(function.before(update).unwrap(), value, home, temp),
  )
  |> ignore
  try verify_allocated(function, allocation) catch {
    MissingReload(instruction~, operand=0) => assert_eq(instruction, read)
    error => fail("\{error}")
  } noraise {
    _ => fail("expected the write side of UseDef to invalidate the old home")
  }
  allocation.assign_operand(read, 0, temp) |> ignore
  verify_allocated(function, allocation)
}
