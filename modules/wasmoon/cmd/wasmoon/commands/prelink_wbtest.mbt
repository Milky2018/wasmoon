///|
/// Keep the compiler's exact symbolic sites even for tail calls and calls
/// without safepoints. The compiler may emit functions out of index order.
priv struct PrelinkTrace(Map[Int32, @wasmoon_jit.JitPipelineDiagnostics])

///|
fn PrelinkTrace::observer(
  self : PrelinkTrace,
) -> @wasmoon_jit.JitDiagnosticsObserver? {
  Some({
    function_index: None,
    on_function: fn(index, _, _, result) {
      if result is Ok(native) {
        self.0[index] = native
      }
    },
  })
}

///|
fn PrelinkTrace::function(
  self : PrelinkTrace,
  artifact : @artifact.Artifact,
  index : Int32,
) -> @artifact.FunctionCode {
  let f = artifact.functions[index]
  let object = self.0[f.identity.function_index].unlinked
  { ..f, code: object.code(), relocations: object.relocations(), }
}
