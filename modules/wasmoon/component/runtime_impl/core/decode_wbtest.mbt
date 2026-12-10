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
