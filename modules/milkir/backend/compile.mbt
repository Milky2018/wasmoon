///|
#derive(Debug)
pub suberror BackendCompileError {
  NativeLoweringFailed(cause~ : @milkir_native.NativeLowerError)
  X64LoweringFailed(cause~ : @x64.X64LowerError)
  X64CompileFailed(cause~ : @x64.X64CompileError)
  AArch64LoweringFailed(cause~ : @aarch64.AArch64LowerError)
  AArch64CompileFailed(cause~ : @aarch64.AArch64CompileError)
}

///|
pub impl Show for BackendCompileError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub extend BackendCompileError with Show::{to_string, output}

///|
pub extend BackendCompileError with Debug::{to_repr}

///|
fn lower_ir_type(ty : @milkir.Type) -> @native.ValueType {
  match ty {
    I32 => I32
    I64 => I64
    F32 => F32
    F64 => F64
    V128 => V128
    Ptr => Ptr64
    Ref | CallableRef | OpaqueRef => GcRef64
  }
}

///|
/// Compile a core MilkIR SSA function end-to-end into a target `UnlinkedCodeObject`.
pub fn compile_core_function(
  function : @milkir.Function,
  architecture : @code_object.Architecture,
  internal_abi : @vcode.InternalAbi,
  protocol~ : @native.CallProtocol = Platform,
  optimize~ : Bool = true,
) -> (@code_object.UnlinkedCodeObject, Int32) raise BackendCompileError {
  function.verify_core() catch {
    error =>
      raise NativeLoweringFailed(
        cause=@milkir_native.NativeLowerError::invalid_milkir(error.to_string()),
      )
  }
  if optimize {
    @optimize.optimize(function) |> ignore
  }
  let params = function.params.map(param => lower_ir_type(param.1))
  let results = function.results.map(lower_ir_type)
  let context = @vcode.LoweringContext(internal_abi)
  match architecture {
    X64 => {
      let session = @x64.DirectLoweringSession::new(
        function.name,
        protocol,
        params,
        results,
        context,
      ) catch {
        error => raise X64LoweringFailed(cause=error)
      }
      @milkir_native.lower_core_to_sink(function, session.sink()) catch {
        error => raise NativeLoweringFailed(cause=error)
      }
      let selected = session.finish_selected() catch {
        error => raise X64LoweringFailed(cause=error)
      }
      @x64.compile_selected(selected) catch {
        error => raise X64CompileFailed(cause=error)
      }
    }
    AArch64 => {
      let session = @aarch64.DirectLoweringSession::new(
        function.name,
        protocol,
        params,
        results,
        context,
      ) catch {
        error => raise AArch64LoweringFailed(cause=error)
      }
      @milkir_native.lower_core_to_sink(function, session.sink()) catch {
        error => raise NativeLoweringFailed(cause=error)
      }
      let selected = session.finish_selected() catch {
        error => raise AArch64LoweringFailed(cause=error)
      }
      @aarch64.compile_selected(selected) catch {
        error => raise AArch64CompileFailed(cause=error)
      }
    }
  }
}
