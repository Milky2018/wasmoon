///|
/// Structured failure while invoking a prepared JIT module context.
#derive(Debug, Eq)
pub(all) suberror JITCoreCallError {
  FunctionUnavailable(Int32)
  ArgumentTypeMismatch(Int32)
  ResultTypeMismatch(Int32)
  Trap(@wasmoon_jit.JITTrapKind, String)
  UncaughtException
  NativeFiberFailure(String)
  Cancelled
  Exit(Int32)
  HostInvocation(@runtime.RuntimeError)
  GcSetupFailed(String)
  ExecutionStateFailure(@wasmoon_jit.NativeExecutionStateError)
}

///|
pub impl Show for JITCoreCallError with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
/// Validate Store-owned arguments and encode the typed native entry slots.
pub fn encode_jit_entry_args(
  args : Array[@types.Value],
  func_idx : Int32,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Array[Int64] raise JITCoreCallError {
  let signature = @executor.validate_call_arguments(
    store, instance, func_idx, args,
  ) catch {
    error => raise HostInvocation(error)
  }
  let param_types = signature.params
  let slots : Array[Int64] = []
  for i, ty in param_types {
    let encoded = encode_value(ty, args[i], store, jit_module, instance) catch {
      error => raise HostInvocation(error)
    }
    match encoded {
      Some(encoded) => slots.append(encoded)
      None => raise ArgumentTypeMismatch(i)
    }
  }
  slots
}

///|
/// Decode typed native results using their Store identities and object kinds.
/// Vector results consume two consecutive slots; extra or missing slots fail.
pub fn decode_jit_entry_results(
  results : Array[Int64],
  result_types : ArrayView[@types.ValueType],
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Array[@types.Value] raise JITCoreCallError {
  let values : Array[@types.Value] = []
  let mut slot = 0
  for i, ty in result_types {
    let needed = if ty is V128 { 2 } else { 1 }
    if slot + needed > results.length() {
      raise ResultTypeMismatch(i)
    }
    let value : @types.Value = match ty {
      I32 => I32(@types.FromInt64::from_int64_bits(results[slot]))
      I64 => I64(@types.FromInt64::from_int64_bits(results[slot]))
      F32 => F32(@types.FromInt64::from_int64_bits(results[slot]))
      F64 => F64(@types.FromInt64::from_int64_bits(results[slot]))
      V128 =>
        V128(@types.int64_pair_to_v128_le(results[slot], results[slot + 1]))
      _ =>
        decode_ref_value(ty, results[slot], store, jit_module, instance) catch {
          error => raise HostInvocation(error)
        }
    }
    values.push(value)
    slot = slot + needed
  }
  if slot != results.length() {
    raise ResultTypeMismatch(result_types.length())
  }
  values
}

///|
fn prepare_jit_core_environment(
  context : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  scope : @runtime.ExecutionScope?,
) -> Bool raise JITCoreCallError {
  store.check_instance(instance) catch {
    error => raise HostInvocation(error)
  }
  guard context.jit_module.set_execution_scope(scope) else {
    raise HostInvocation(ExecutionLimitsUnavailable)
  }
  errdefer context.jit_module.set_execution_scope(None) |> ignore
  match store.native_heap() {
    Some(heap) => {
      try {
        let environment = match context.gc_environment {
          Some(environment) => environment
          None => {
            let environment = context.jit_module.prepare_gc_environment(
              context.module_types[:],
              context.canonical_type_indices[:],
              context.func_type_indices[:],
            )
            context.gc_environment = Some(environment)
            environment
          }
        }
        context.jit_module.setup_gc_environment(heap, environment)
      } catch {
        error => raise GcSetupFailed(error.to_string())
      }
      context.jit_module.set_gc_heap(heap.get_ptr())
      store.begin_gc_tracing()
      true
    }
    None => false
  }
}

///|
fn finish_jit_core_environment(
  context : JITModuleContext,
  store : @runtime.Store,
  gc_active : Bool,
) -> Unit {
  defer (if gc_active { store.end_gc_tracing() })
  defer context.jit_module.set_execution_scope(None) |> ignore
  if gc_active {
    context.jit_module.teardown_gc()
  }
}

///|
fn JITModuleContext::map_jit_call_error(
  self : JITModuleContext,
  error : @compiled_jit.JITTrap,
  invocation_id : Int64,
  scope : @runtime.ExecutionScope?,
) -> JITCoreCallError {
  match error {
    JITUncaughtException(exception) => {
      exception.close()
      UncaughtException
    }
    JITTrap(kind, message) =>
      match self.async_host_errors.get(invocation_id) {
        Some(host_error) => {
          self.async_host_errors.remove(invocation_id)
          HostInvocation(host_error)
        }
        None if kind is UncaughtException => UncaughtException
        None => Trap(kind, message)
      }
    JITNativeFiberFailure(message) => NativeFiberFailure(message)
    JITCancelled =>
      if scope is Some(scope) && scope.failure() is Some(error) {
        HostInvocation(error)
      } else {
        Cancelled
      }
    JITResourceLimit(kind) => HostInvocation(ResourceLimitExceeded(kind))
    JITExit(code) => Exit(code)
  }
}

///|
fn JITModuleContext::clear_async_host_state(
  self : JITModuleContext,
  invocation_id : Int64,
) -> Unit {
  match self.imported_wasm_continuations.get(invocation_id) {
    Some(pending) => {
      self.imported_wasm_continuations.remove(invocation_id)
      pending.continuation.cancel()
    }
    None => ()
  }
  self.async_host_drivers.remove(invocation_id)
  self.async_host_errors.remove(invocation_id)
}

///|
/// Result of entering or resuming a stackful native core call.
pub(all) enum JITCoreCallOutcome {
  NativeCoreReturned(Array[@types.Value])
  NativeCoreSuspended(@wasmoon_jit.NativeSuspensionReason, JITCoreContinuation)
}

///|
/// Exception-aware synchronous result. A thrown value is a Store-local ExnRef
/// with an owned root: inspect it through Store::borrow_rooted_value/get_exn,
/// and close it when discarded. Payload references remain live with the root.
pub(all) enum JITCoreCallWithExceptionResult {
  Returned(Array[@types.Value])
  Thrown(@runtime.RootedValue)
}

///|
/// Invoke while preserving an uncaught guest exception separately from traps,
/// host failures, cancellation and resource exhaustion.
pub fn JITModuleContext::call_core_func_with_exception(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> JITCoreCallWithExceptionResult raise JITCoreCallError {
  self.call_core_func_impl(store, instance, func_idx, args, true)
}

///|
/// A rooted escaping exception or the ordinary resumable call outcome.
pub(all) enum JITCoreCallWithExceptionOutcome {
  Returned(Array[@types.Value])
  Suspended(@wasmoon_jit.NativeSuspensionReason, JITCoreContinuation)
  Thrown(@runtime.RootedValue)
}

///|
fn exception_outcome(
  outcome : JITCoreCallOutcome,
) -> JITCoreCallWithExceptionOutcome {
  match outcome {
    NativeCoreReturned(values) => Returned(values)
    NativeCoreSuspended(reason, continuation) => Suspended(reason, continuation)
  }
}

///|
fn legacy_outcome(
  outcome : JITCoreCallWithExceptionOutcome,
) -> JITCoreCallOutcome raise JITCoreCallError {
  match outcome {
    Returned(values) => NativeCoreReturned(values)
    Suspended(reason, continuation) => NativeCoreSuspended(reason, continuation)
    Thrown(exception) => {
      exception.close()
      raise UncaughtException
    }
  }
}

///|
fn root_uncaught_exception(
  store : @runtime.Store,
  exception : @wasmoon_jit.NativeUncaughtException,
) -> @runtime.RootedValue raise JITCoreCallError {
  defer exception.close()
  guard !store.is_closed() else { raise HostInvocation(StoreClosed) }
  guard exception.reference() is Some(reference) else {
    raise HostInvocation(InvalidHandle)
  }
  let value = store.decode_native_exception(reference) catch {
    error => raise HostInvocation(error)
  }
  store.root_raw_value(value) catch {
    error => raise HostInvocation(error)
  }
}

///|
/// Product-owned native core continuation retained by Component Async.
struct JITCoreContinuation {
  context : JITModuleContext
  store : @runtime.Store
  instance : @runtime.ModuleInstance
  result_types : Array[@types.ValueType]
  call : @compiled_jit.JITCallContinuation
  invocation : @wasmoon_jit.NativeInvocationHandle
  active : Array[Bool]
  scope : @runtime.ExecutionScope?
}

///|
fn JITCoreContinuation::finish(
  self : JITCoreContinuation,
  outcome : @compiled_jit.JITContinuationOutcome,
) -> JITCoreCallOutcome raise JITCoreCallError {
  match outcome {
    JITSuspended(reason, _) => {
      self.invocation.park() catch {
        error => {
          self.context.clear_async_host_state(self.invocation.id())
          self.invocation.release_if_live()
          self.active[0] = false
          raise ExecutionStateFailure(error)
        }
      }
      NativeCoreSuspended(reason, self)
    }
    JITReturned(raw_results) => {
      self.active[0] = false
      self.context.clear_async_host_state(self.invocation.id())
      self.invocation.complete() catch {
        error => {
          self.invocation.release_if_live()
          raise ExecutionStateFailure(error)
        }
      }
      NativeCoreReturned(
        decode_jit_entry_results(
          raw_results,
          self.result_types,
          self.store,
          self.context.jit_module,
          self.instance,
        ),
      )
    }
  }
}

///|
pub fn JITCoreContinuation::continue_execution(
  self : JITCoreContinuation,
) -> JITCoreCallOutcome raise JITCoreCallError {
  legacy_outcome(self.continue_execution_with_exception())
}

///|
/// Resume an exception-aware call. The capture mode is fixed at entry.
pub fn JITCoreContinuation::continue_execution_with_exception(
  self : JITCoreContinuation,
) -> JITCoreCallWithExceptionOutcome raise JITCoreCallError {
  if !self.active[0] {
    raise Trap(BackendFailure, "native core continuation is no longer active")
  }
  self.invocation.reactivate() catch {
    error => raise ExecutionStateFailure(error)
  }
  let gc_active = {
    errdefer {
      self.context.clear_async_host_state(self.invocation.id())
      self.invocation.release_if_live()
      self.active[0] = false
    }
    prepare_jit_core_environment(
      self.context,
      self.store,
      self.instance,
      self.scope,
    )
  }
  let outcome = self.call.continue_execution() catch {
    JITUncaughtException(exception) => {
      defer {
        finish_jit_core_environment(self.context, self.store, gc_active)
        self.context.clear_async_host_state(self.invocation.id())
        self.invocation.release_if_live()
        self.active[0] = false
      }
      return Thrown(root_uncaught_exception(self.store, exception))
    }
    error => {
      finish_jit_core_environment(self.context, self.store, gc_active)
      self.invocation.release_if_live()
      self.active[0] = false
      let mapped = self.context.map_jit_call_error(
        error,
        self.invocation.id(),
        self.scope,
      )
      self.context.clear_async_host_state(self.invocation.id())
      raise mapped
    }
  }
  finish_jit_core_environment(self.context, self.store, gc_active)
  exception_outcome(self.finish(outcome))
}

///|
pub fn JITCoreContinuation::cancel(self : JITCoreContinuation) -> Unit {
  if !self.active[0] {
    return
  }
  self.call.cancel() catch {
    _ => ()
  }
  self.context.clear_async_host_state(self.invocation.id())
  self.invocation.release_if_live()
  self.active[0] = false
}

///|
/// Enter one function on a native fiber and retain its machine stack if an
/// imported canonical hostcall suspends.
fn JITModuleContext::start_core_func_resumable(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
  capture_exceptions~ : Bool = false,
  async_host_driver~ : @runtime.AsyncHostCallDriver? = None,
) -> JITCoreCallWithExceptionOutcome raise JITCoreCallError {
  self.bind_instance(store, instance) catch {
    error => raise HostInvocation(error)
  }
  guard self.jit_module.get_func(func_idx) is Some(func) else {
    raise FunctionUnavailable(func_idx)
  }
  let encoded_args = encode_jit_entry_args(
    args,
    func_idx,
    store,
    self.jit_module,
    instance,
  )
  let scope = store.execution_scope()
  let pending_work = store.resource_budget.map(budget => {
    budget.reserve(PendingWork, 1L)
  }) catch {
    error => raise HostInvocation(error)
  }
  let invocation = store.native_execution.begin(release=fn() {
    if pending_work is Some(lease) {
      lease.release()
    }
  }) catch {
    error => raise ExecutionStateFailure(error)
  }
  let invocation_id = invocation.id()
  if async_host_driver is Some(driver) {
    self.async_host_drivers.set(invocation_id, driver)
  }
  let gc_active = {
    errdefer {
      self.clear_async_host_state(invocation_id)
      invocation.release_if_live()
    }
    prepare_jit_core_environment(self, store, instance, scope)
  }
  let outcome = self.jit_module.start_continuation_call(
    func,
    encoded_args,
    capture_exceptions~,
  ) catch {
    JITUncaughtException(exception) => {
      defer {
        finish_jit_core_environment(self, store, gc_active)
        self.clear_async_host_state(invocation_id)
        invocation.release_if_live()
      }
      return Thrown(root_uncaught_exception(store, exception))
    }
    error => {
      finish_jit_core_environment(self, store, gc_active)
      invocation.release_if_live()
      let mapped = self.map_jit_call_error(error, invocation_id, scope)
      self.clear_async_host_state(invocation_id)
      raise mapped
    }
  }
  finish_jit_core_environment(self, store, gc_active)
  match outcome {
    JITSuspended(_, call) => {
      let continuation : JITCoreContinuation = {
        context: self,
        store,
        instance,
        result_types: func.result_types[:].to_owned(),
        call,
        invocation,
        active: [true],
        scope,
      }
      exception_outcome(continuation.finish(outcome))
    }
    JITReturned(raw_results) => {
      self.clear_async_host_state(invocation_id)
      invocation.complete() catch {
        error => {
          invocation.release_if_live()
          raise ExecutionStateFailure(error)
        }
      }
      Returned(
        decode_jit_entry_results(
          raw_results,
          func.result_types,
          store,
          self.jit_module,
          instance,
        ),
      )
    }
  }
}

///|
pub fn JITModuleContext::call_core_func_resumable(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> JITCoreCallOutcome raise JITCoreCallError {
  legacy_outcome(
    self.start_core_func_resumable(store, instance, func_idx, args),
  )
}

///|
/// Enter on a native fiber, retaining an uncaught exception and its references.
pub fn JITModuleContext::call_core_func_resumable_with_exception(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> JITCoreCallWithExceptionOutcome raise JITCoreCallError {
  self.start_core_func_resumable(
    store,
    instance,
    func_idx,
    args,
    capture_exceptions=true,
  )
}

///|
/// Invoke one function through a prepared JIT module context.
///
/// This is the shared entry-call seam used by WAST and component adapters. It
/// keeps globals and tables coherent with interpreter-visible store state and
/// scopes the C-heap registration to the native invocation. Raw reference
/// indices must originate in the supplied Store; kind, liveness, nullability
/// and concrete subtyping are checked before native execution.
pub fn JITModuleContext::call_core_func(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> Array[@types.Value] raise JITCoreCallError {
  match self.call_core_func_impl(store, instance, func_idx, args, false) {
    Returned(values) => values
    Thrown(exception) => {
      exception.close()
      raise UncaughtException
    }
  }
}

///|
fn JITModuleContext::call_core_func_impl(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
  capture_exceptions : Bool,
) -> JITCoreCallWithExceptionResult raise JITCoreCallError {
  self.bind_instance(store, instance) catch {
    error => raise HostInvocation(error)
  }
  guard self.jit_module.get_func(func_idx) is Some(func) else {
    raise FunctionUnavailable(func_idx)
  }
  let encoded_args = encode_jit_entry_args(
    args,
    func_idx,
    store,
    self.jit_module,
    instance,
  )
  let scope = store.execution_scope()
  let gc_active = prepare_jit_core_environment(self, store, instance, scope)
  defer finish_jit_core_environment(self, store, gc_active)
  let pending_work = store.resource_budget.map(budget => {
    budget.reserve(PendingWork, 1L)
  }) catch {
    error => raise HostInvocation(error)
  }
  let invocation = store.native_execution.begin(release=fn() {
    if pending_work is Some(lease) {
      lease.release()
    }
  }) catch {
    error => raise ExecutionStateFailure(error)
  }
  let invocation_id = invocation.id()
  defer self.clear_async_host_state(invocation_id)
  defer invocation.release_if_live()
  let raw_results = self.jit_module.call_with_context(
    func,
    encoded_args,
    capture_exceptions~,
  ) catch {
    JITUncaughtException(exception) =>
      return Thrown(root_uncaught_exception(store, exception))
    error => raise self.map_jit_call_error(error, invocation_id, scope)
  }
  invocation.complete() catch {
    error => raise ExecutionStateFailure(error)
  }
  Returned(
    decode_jit_entry_results(
      raw_results,
      func.result_types,
      store,
      self.jit_module,
      instance,
    ),
  )
}

///|
fn normalize_async_jit_call_error(error : Error) -> JITCoreCallError {
  match error {
    FunctionUnavailable(_) as call_error => call_error
    ArgumentTypeMismatch(_) as call_error => call_error
    ResultTypeMismatch(_) as call_error => call_error
    UncaughtException => UncaughtException
    Trap(_, _) as call_error => call_error
    NativeFiberFailure(_) as call_error => call_error
    Cancelled => Cancelled
    Exit(_) as call_error => call_error
    HostInvocation(_) as call_error => call_error
    GcSetupFailed(_) as call_error => call_error
    ExecutionStateFailure(_) as call_error => call_error
    @runtime.RuntimeError::AsyncHostCallCancelled => Cancelled
    _ => HostInvocation(@runtime.normalize_async_host_error(error))
  }
}

///|
/// Call JIT-compiled Wasm while allowing asynchronous host imports to park its
/// native fiber until their futures are ready.
pub async fn JITModuleContext::call_core_func_async(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> Array[@types.Value] raise JITCoreCallError {
  match self.call_core_func_async_impl(store, instance, func_idx, args, false) {
    Returned(values) => values
    Thrown(exception) => {
      exception.close()
      raise UncaughtException
    }
  }
}

///|
/// Invoke through asynchronous host imports with a rooted exception result.
pub async fn JITModuleContext::call_core_func_async_with_exception(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
) -> JITCoreCallWithExceptionResult raise JITCoreCallError {
  self.call_core_func_async_impl(store, instance, func_idx, args, true)
}

///|
async fn JITModuleContext::call_core_func_async_impl(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
  capture_exceptions : Bool,
) -> JITCoreCallWithExceptionResult raise JITCoreCallError {
  @runtime.with_async_host_call_driver(async fn(driver) raise Error {
    let mut outcome = self.start_core_func_resumable(
      store,
      instance,
      func_idx,
      args,
      async_host_driver=Some(driver),
      capture_exceptions~,
    )
    for ;; {
      match outcome {
        Returned(values) => return Returned(values)
        Thrown(exception) => return Thrown(exception)
        Suspended(reason, continuation) => {
          errdefer continuation.cancel()
          match reason {
            HostCall => driver.wait_pending()
            CooperativeYield => @async.sleep(0)
            AtomicWait => @async.sleep(1)
          }
          outcome = continuation.continue_execution_with_exception()
        }
      }
    }
  }) catch {
    error => raise normalize_async_jit_call_error(error)
  }
}
