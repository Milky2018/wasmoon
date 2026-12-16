///|
#derive(Eq, Debug)
pub(all) enum NativeTarget {
  X64
  AArch64
}

///|
// One persistent allocator session belongs to exactly one target. Target-specific
// selection, validation errors, and linking rules stay behind this boundary.
priv enum NativeBackend {
  X64(@x64_target.CompilationSession)
  AArch64(@aarch64_target.CompilationSession)
}

///|
fn NativeBackend::new(
  target : NativeTarget,
  lse_atomic_add~ : Bool = false,
  x64_features~ : @x64_target.X64Features = @x64_target.X64Features::baseline(),
) -> NativeBackend {
  match target {
    X64 => X64(CompilationSession(features=x64_features))
    AArch64 => AArch64(CompilationSession(lse_atomic_add~))
  }
}

///|
fn NativeBackend::target(self : NativeBackend) -> NativeTarget {
  match self {
    X64(_) => X64
    AArch64(_) => AArch64
  }
}

///|
fn NativeBackend::emitted_cpu_features(
  self : NativeBackend,
) -> Array[@artifact.CpuFeature] {
  let features : Array[@artifact.CpuFeature] = []
  match self {
    X64(compilation) => {
      let used = compilation.emitted_features()
      let mut mask = 0
      if used.popcnt {
        mask = mask | X64_POPCNT_BIT
      }
      if used.lzcnt {
        mask = mask | X64_LZCNT_BIT
      }
      if used.bmi1 {
        mask = mask | X64_BMI1_BIT
      }
      if used.bmi2 {
        mask = mask | X64_BMI2_BIT
      }
      if used.avx {
        mask = mask | X64_AVX_BIT
      }
      if used.fma {
        mask = mask | X64_FMA_BIT
      }
      append_x64_features_from_mask(features, mask)
    }
    AArch64(compilation) =>
      if compilation.emitted_lse_atomic_add() {
        features.push({ name: AARCH64_LSE_FEATURE, })
      }
  }
  features
}

///|
fn native_lowering_context(
  target : NativeTarget,
) -> @vcode.LoweringContext raise JitPipelineError {
  let abi = wasm_internal_abi(target) catch {
    error =>
      match target {
        X64 => raise X64AbiInvalid(cause=error)
        AArch64 => raise AArch64AbiInvalid(cause=error)
      }
  }
  LoweringContext(abi)
}

///|
fn NativeBackend::compile(
  self : NativeBackend,
  name : String,
  protocol : @native.CallProtocol,
  signature : @native.Signature,
  context : @vcode.LoweringContext,
  lower : (@native_lowering.TargetSink) -> Unit raise JitPipelineError,
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
  countdown_calls? : @aarch64_target.CountdownCalls,
  preserve_live_for? : @native.ExternalSymbol,
  verify~ : () -> Bool = fn() { true },
  include_allocation~ : Bool = true,
  on_diagnostics~ : ((String, String) -> Unit)? = None,
) -> (@code_object.UnlinkedCodeObject, Int32) raise JitPipelineError {
  match self {
    X64(compilation) => {
      let session = @x64_target.DirectLoweringSession::new(
        name,
        protocol,
        signature.params,
        signature.results,
        context,
        features=compilation.features(),
        preserve_live_for?,
        on_event~,
      ) catch {
        error => raise X64LoweringFailed(cause=error)
      }
      lower(session.sink())
      let selected = session.finish_selected(verify_selected=verify()) catch {
        error => raise X64LoweringFailed(cause=error)
      }
      compilation.compile_selected(
        selected,
        on_event~,
        verify_allocation=verify(),
        include_allocation~,
        on_diagnostics~,
      ) catch {
        error => raise X64CompilationFailed(cause=error)
      }
    }
    AArch64(compilation) => {
      let session = @aarch64_target.DirectLoweringSession::new(
        name,
        protocol,
        signature.params,
        signature.results,
        context,
        preserve_live_for?,
        on_event~,
      ) catch {
        error => raise AArch64LoweringFailed(cause=error)
      }
      lower(session.sink())
      let selected = session.finish_selected(verify_selected=verify()) catch {
        error => raise AArch64LoweringFailed(cause=error)
      }
      compilation.compile_selected(
        selected,
        countdown_calls?,
        on_event~,
        verify_allocation=verify(),
        include_allocation~,
        on_diagnostics~,
      ) catch {
        error => raise AArch64CompilationFailed(cause=error)
      }
    }
  }
}
