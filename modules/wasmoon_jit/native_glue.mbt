///|
/// Stable, read-only renderings of the final native compilation checkpoints.
/// Concrete target instruction, allocation, and frame types remain owned by
/// their target modules and do not cross this diagnostics facade.
#derive(Debug)
pub struct JitPipelineDiagnostics {
  unlinked : @code_object.UnlinkedCodeObject
  target_vcode : String
  allocated_vcode : String
  code_object : String
  machine_code : String
}

///|
/// The object owns its bytes and source maps. Text is optional and the
/// target's reusable allocation state never escapes its compilation.
pub struct NativeSnapshot {
  object : @code_object.UnlinkedCodeObject
  target_vcode : String?
  allocated_vcode : String?
}

///|
pub(all) enum VCodeDetail {
  NoVCode
  Selected
  Allocated
}

///|
pub(all) struct NativeObserver {
  detail : VCodeDetail
  on_native : (NativeSnapshot) -> Unit
}

///|
pub fn NativeSnapshot::machine_code(self : NativeSnapshot) -> String {
  self.object.code().map(byte => @types.to_hex_byte(byte.to_int())).join(" ")
}

///|
pub fn NativeSnapshot::code_object(self : NativeSnapshot) -> String {
  let object = self.object
  let architecture = match object.architecture() {
    AArch64 => "aarch64"
    X64 => "x64"
  }
  (
    $|code-object \{architecture}
    $|  code-size: \{object.code_size()}
    $|  relocations: \{Repr(object.relocations())}
    $|  sources: \{Repr(object.sources())}
    $|  traps: \{Repr(object.traps())}
    $|  safepoints: \{Repr(object.safepoints())}
    $|  unwind: \{Repr(object.unwind())}
    $|  bytes: \{self.machine_code()}
  )
}

///|
#derive(Debug)
pub suberror JitPipelineError {
  NativeLoweringFailed(cause~ : @milkir_native.NativeLowerError)
  AArch64AbiInvalid(cause~ : @aarch64_target.InternalAbiError)
  X64AbiInvalid(cause~ : @x64_target.InternalAbiError)
  AArch64LoweringFailed(cause~ : @aarch64_target.AArch64LowerError)
  X64LoweringFailed(cause~ : @x64_target.X64LowerError)
  AArch64CompilationFailed(cause~ : @aarch64_target.AArch64CompileError)
  X64CompilationFailed(cause~ : @x64_target.X64CompileError)
  UnsupportedHostArchitecture(tag~ : Int32)
  UnsupportedHostOsAbi(tag~ : Int32)
  InvalidFunctionIndex(index~ : Int32)
}

///|
pub impl Show for JitPipelineError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
/// Compile platform-entry MilkIR into a full symbolic code object and frame size.
/// Linking remains owned by the selected target's link plan.
pub fn NativeCompiler::compile_core(
  self : NativeCompiler,
  function : @milkir.Function,
) -> (@code_object.UnlinkedCodeObject, Int32) raise JitPipelineError {
  let signature = @milkir_native.function_signature(function)
  let context = native_lowering_context(self.backend.target())
  self.backend.compile(function.name, Platform, signature, context, sink => {
    @milkir_native.lower_core_to_sink(function, sink) catch {
      error => raise NativeLoweringFailed(cause=error)
    }
  })
}
