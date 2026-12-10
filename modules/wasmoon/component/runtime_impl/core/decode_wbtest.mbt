///|
test "closed engines reject decoding before parsing the input" {
  let store = @runtime.Store()
  defer store.close()
  let lifecycle = CoreExecutionLifecycle()
  lifecycle.begin_close()
  let closing = interpreter_core_execution_engine().with_lifecycle(lifecycle)
  let closed = interpreter_core_execution_engine()
  closed.close()
  for engine in [closed_core_execution_engine(), closing, closed] {
    try engine.decode_module(store, b"bad") catch {
      Cancelled => ()
      error => raise error
    } noraise {
      _ => fail("closed engine accepted a module")
    }
  }
}

///|
test "closed engines reject module registration" {
  let store = @runtime.Store()
  defer store.close()
  let instance = @runtime.ModuleInstance()
  store.register_instance(instance) |> ignore
  let engine = interpreter_core_execution_engine()
  let definition = engine.decode_module(store, b"\x00asm\x01\x00\x00\x00")
  engine.close()
  try engine.register_definition(store, definition, instance) catch {
    Cancelled => ()
    error => raise error
  } noraise {
    _ => fail("closed engine accepted registration")
  }
}
