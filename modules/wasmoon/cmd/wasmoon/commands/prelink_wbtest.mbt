///|
/// Keep the compiler's exact symbolic sites even for tail calls and calls
/// without safepoints. The compiler may emit functions out of index order.
priv struct PrelinkTrace(Map[Int32, @wasmoon_jit.NativeSnapshot])

///|
fn PrelinkTrace::observer(
  self : PrelinkTrace,
) -> @wasmoon_jit.JitDiagnosticsObserver? {
  Some({
    function_index: None,
    milkir: false,
    optimized: false,
    vcode: NoVCode,
    on_function: fn(event) {
      if event.native is Ok(native) {
        self.0[event.index] = native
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
  let object = self.0[f.identity.function_index].object
  { ..f, code: object.code(), relocations: object.relocations(), }
}
