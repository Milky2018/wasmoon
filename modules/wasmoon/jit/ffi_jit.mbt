///|
/// JIT runtime FFI for executable memory management and code execution
/// Uses the Wasmoon-owned JIT facade for native runtime operations.

// ============ Trap Handling ============

///|
/// Terminal failure reported by a JIT invocation.
#derive(Debug)
pub suberror JITTrap {
  JITTrap(@wasmoon_jit.JITTrapKind, String)
  JITUncaughtException(@wasmoon_jit.NativeUncaughtException)
  JITNativeFiberFailure(String)
  JITExit(Int32)
  JITCancelled
  JITResourceLimit(@runtime.ResourceKind)
}

///|
fn native_call_error(
  context : @wasmoon_jit.NativeJITContext,
  code : Int32,
) -> JITTrap {
  if @wasmoon_jit.is_wasi_exit_trap_code(code) {
    return JITExit(context.take_wasi_exit_code())
  }
  match @wasmoon_jit.JITTrapKind::from_code(code) {
    InvocationCancelled => JITCancelled
    GcByteQuotaExceeded => JITResourceLimit(GcBytes)
    GcIdentityQuotaExceeded => JITResourceLimit(GcObjects)
    PendingWorkQuotaExceeded => JITResourceLimit(PendingWork)
    kind => JITTrap(kind, kind.message())
  }
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for JITTrap with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

// ============ JIT Context Wrapper ============

///|
/// JIT execution context (JIT ABI) - GC managed
/// Uses Standard on-demand loading from vmctx:
/// Module-shaped offsets are selected before compilation and retained by the
/// loaded artifact for instance allocation.
/// Only pinned vmctx is cached; all other values are loaded on-demand.
/// Memory is automatically freed when the object is garbage collected
priv struct JITContext {
  ctx : @wasmoon_jit.NativeJITContext
  entries : @wasmoon_jit.EntryTrampolineBindings
}

///|
/// Create a new JIT context - GC managed
fn JITContext::try_alloc(
  total_funcs : Int32,
  loaded : @wasmoon_jit.LoadedArtifact,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache,
  resource_budget~ : @runtime.ResourceBudget? = None,
) -> JITContext? {
  @wasmoon_jit.NativeJITContext::try_alloc(
    total_funcs,
    layout=loaded.context_layout(),
  ).map(fn(ctx) {
    let entries = entry_cache.bind(
      resource_budget.map(b => b.native_quota(CodeBytes)),
    )
    { ctx, entries, }
  })
}

///|
fn JITContext::close(self : JITContext) -> Unit {
  self.ctx.clear_hostcall_callback()
  self.ctx.clear_cancellation_callback()
  self.entries.clear()
}

// ============ Multi-value Return Support ============

///|
fn JITContext::entry_trampoline(
  self : JITContext,
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
) -> Int64 raise JITTrap {
  self.entries.address(param_types, result_types) catch {
    @wasmoon_jit.JitInstallError::CodeQuotaExceeded =>
      raise JITResourceLimit(CodeBytes)
    @wasmoon_jit.JitInstallError::TrampolineAllocationFailed(..) as err =>
      raise JITTrap(
        BackendFailure,
        "entry trampoline installation failed: \{Repr(err)}",
      )
    @wasmoon_jit.JitPipelineError::UnsupportedHostArchitecture(..) as err =>
      raise JITTrap(BackendFailure, "unsupported host target: \{err}")
    err =>
      raise JITTrap(
        BackendFailure,
        "entry trampoline generation failed: \{err}",
      )
  }
}

///|
/// Call a JIT function with multiple return values
/// Uses JIT-generated trampolines on-demand.
/// X19 = ctx_ptr (vmctx), all other values loaded on-demand from vmctx.
/// Returns 0 on success, trap code on error
fn JITContext::call_multi_return(
  self : JITContext,
  func_ptr : Int64,
  args : Array[Int64],
  param_types : ArrayView[@types.ValueType],
  results : Array[Int64],
  result_types : ArrayView[@types.ValueType],
  capture_exceptions~ : Bool = false,
) -> Unit raise JITTrap {
  let num_arg_slots = args.length() // Number of Int64 slots (V128 takes 2)
  let num_result_slots = @wasmoon_jit.count_entry_trampoline_slots(result_types)
  let trampoline_ptr = self.entry_trampoline(param_types, result_types)

  // Prepare values_vec: [args..., results...]
  // Each slot is 8 bytes (Int64), V128 uses 2 slots
  let values_len = num_arg_slots + num_result_slots
  let values_vec = FixedArray::make(values_len.max(1), 0L)

  // Copy args to values_vec
  for i in 0..<num_arg_slots {
    values_vec[i] = args[i]
  }

  // Call via trampoline (Standard: all ABI complexity in JIT code)
  // All production JIT calls use the native-fiber trap transport. The
  // configured stack size overrides its default budget when present.
  let trap_code = if capture_exceptions {
    let call = self.ctx.start_continuation(
      trampoline_ptr,
      func_ptr,
      values_vec,
      values_len,
      capture_exceptions=true,
    ) catch {
      error => raise JITNativeFiberFailure(error.to_string())
    }
    let event = call.continue_with() catch {
      error => {
        call.cancel() catch {
          _ => ()
        }
        raise JITNativeFiberFailure(error.to_string())
      }
    }
    match event {
      NativeJITCompleted => 0
      NativeJITTrapped(code) => {
        if @wasmoon_jit.JITTrapKind::from_code(code) is UncaughtException &&
          call.uncaught_exception() is Some(exception) {
          raise JITUncaughtException(exception)
        }
        code
      }
      NativeSuspended(_) => {
        call.cancel() catch {
          _ => ()
        }
        raise JITNativeFiberFailure("synchronous native entry suspended")
      }
    }
  } else {
    self.ctx.call_trampoline(
      trampoline_ptr, func_ptr, values_vec, values_len, true,
    ) catch {
      error => raise JITNativeFiberFailure(error.to_string())
    }
  }
  if trap_code != 0 {
    raise native_call_error(self.ctx, trap_code)
  }

  // Copy results back from values_vec (results start after args)
  // V128 results take 2 slots
  for i in 0..<num_result_slots {
    results[i] = values_vec[num_arg_slots + i]
  }
}

///|
priv struct JITContextContinuation {
  raw : @wasmoon_jit.NativeJITContinuation
  context : @wasmoon_jit.NativeJITContext
  values : FixedArray[Int64]
  num_arg_slots : Int32
  num_result_slots : Int32
  active : Array[Bool]
}

///|
priv enum JITContextContinuationEvent {
  Suspended(@wasmoon_jit.NativeSuspensionReason)
  Returned(Array[Int64])
}

///|
fn JITContext::start_continuation(
  self : JITContext,
  func_ptr : Int64,
  args : Array[Int64],
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  capture_exceptions~ : Bool = false,
) -> JITContextContinuation raise JITTrap {
  let num_arg_slots = args.length()
  let num_result_slots = @wasmoon_jit.count_entry_trampoline_slots(result_types)
  let values_len = num_arg_slots + num_result_slots
  let values = FixedArray::make(values_len.max(1), 0L)
  for i in 0..<num_arg_slots {
    values[i] = args[i]
  }
  let trampoline = self.entry_trampoline(param_types, result_types)
  let raw = self.ctx.start_continuation(
    trampoline,
    func_ptr,
    values,
    values_len,
    capture_exceptions~,
  ) catch {
    error => raise JITNativeFiberFailure(error.to_string())
  }
  {
    raw,
    context: self.ctx,
    values,
    num_arg_slots,
    num_result_slots,
    active: [true],
  }
}

///|
fn JITContextContinuation::advance(
  self : JITContextContinuation,
  retry_hostcall : Bool,
) -> JITContextContinuationEvent raise JITTrap {
  if !self.active[0] {
    raise JITTrap(BackendFailure, "native continuation is no longer active")
  }
  let event = self.raw.continue_after_hostcall(retry=retry_hostcall) catch {
    error => {
      self.active[0] = false
      raise JITNativeFiberFailure(error.to_string())
    }
  }
  match event {
    NativeSuspended(reason) => Suspended(reason)
    NativeJITTrapped(trap_code) => {
      self.active[0] = false
      if @wasmoon_jit.JITTrapKind::from_code(trap_code) is UncaughtException &&
        self.raw.uncaught_exception() is Some(exception) {
        raise JITUncaughtException(exception)
      }
      raise native_call_error(self.context, trap_code)
    }
    NativeJITCompleted => {
      self.active[0] = false
      let results : Array[Int64] = []
      for i in 0..<self.num_result_slots {
        results.push(self.values[self.num_arg_slots + i])
      }
      Returned(results)
    }
  }
}

///|
fn JITContextContinuation::cancel(
  self : JITContextContinuation,
) -> Unit raise JITTrap {
  if !self.active[0] {
    return
  }
  self.raw.cancel() catch {
    error => raise JITNativeFiberFailure(error.to_string())
  }
  self.active[0] = false
}

///|
fn JITContext::set_cooperative_scheduling(
  self : JITContext,
  enabled : Bool,
  quantum : Int32,
) -> Bool {
  if !self.ctx.set_cooperative_quantum(quantum) {
    return false
  }
  self.ctx.set_cooperative_scheduling(enabled)
  true
}
