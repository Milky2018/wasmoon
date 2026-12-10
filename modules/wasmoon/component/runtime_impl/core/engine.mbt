///|
/// Semantic shape of one core function call.
///
/// `CallbackStep` returns a callback code before the component scheduler
/// decides whether to invoke it again. `Stackful` may suspend without returning
/// from the core function and therefore requires a resumable execution stack.
#derive(Debug, Eq)
pub(all) enum CoreCallStyle {
  RunToCompletion
  CallbackStep
  Stackful
}

///|
/// Whether an execution adapter may select its native backend for this call.
///
/// This is deliberately separate from `CoreCallStyle`: execution semantics do
/// not change merely because an instance cannot use the native backend.
#derive(Debug, Eq)
pub(all) enum CoreBackendPolicy {
  PreferNative
  InterpreterOnly
}

///|
/// Whether this particular core entry must preserve its activation when a
/// canonical host intrinsic suspends.
///
/// This is independent of `CoreCallStyle`: a callback step normally returns a
/// callback code, but may still call a sync-lowered async import before it
/// returns.
#derive(Debug, Eq)
pub(all) enum CoreSuspensionPolicy {
  RunToReturn
  Resumable
}

///|
/// Typed contract passed from component execution to a core backend adapter.
#derive(Debug, Eq)
pub struct CoreExecutionRequest {
  style : CoreCallStyle
  backend : CoreBackendPolicy
  suspension : CoreSuspensionPolicy
}

///|
pub fn CoreExecutionRequest::CoreExecutionRequest(
  style : CoreCallStyle,
  backend : CoreBackendPolicy,
  suspension : CoreSuspensionPolicy,
) -> CoreExecutionRequest {
  { style, backend, suspension, }
}

///|
/// Why a core execution continuation stopped.
#derive(Debug, Eq)
pub(all) enum CoreSuspension {
  CooperativeYield
  Yield
  Wait(Int64)
}

///|
/// A suspended core computation.
///
/// The continuation owns the execution state needed to resume after the
/// suspension point. It is linear: continue it until the next suspension or
/// terminal return, or cancel it. `cancel` releases that state without
/// resuming it.
struct CoreContinuation {
  resume_fn : () -> CoreExecutionOutcome raise ComponentRuntimeError
  cancel_fn : () -> Unit
}

///|
pub fn CoreContinuation::CoreContinuation(
  continue_with : () -> CoreExecutionOutcome raise ComponentRuntimeError,
  cancel : () -> Unit,
) -> CoreContinuation {
  { resume_fn: continue_with, cancel_fn: cancel, }
}

///|
pub fn CoreContinuation::continue_execution(
  self : CoreContinuation,
) -> CoreExecutionOutcome raise ComponentRuntimeError {
  // Resumption is a new execution boundary, just like the initial core call.
  // Preserve canonical host errors independently of the engine's trap encoding.
  clear_canon_trap_message()
  (self.resume_fn)() catch {
    error => {
      if canon_host_exit.val is Some(status) {
        raise HostExit(status)
      }
      match canon_trap_message.val {
        Some(message) => raise CanonCallError(message)
        None => raise error
      }
    }
  }
}

///|
pub fn CoreContinuation::cancel(self : CoreContinuation) -> Unit {
  (self.cancel_fn)()
}

///|
pub impl Debug for CoreContinuation with fn to_repr(_self) {
  Repr::literal("<core-continuation>")
}

///|
/// Result of entering or resuming a core function.
#derive(Debug)
pub(all) enum CoreExecutionOutcome {
  Returned(Array[@types.Value])
  Suspended(CoreSuspension, CoreContinuation)
}

///|
/// Component-owned seam for core Wasm execution.
///
/// `register_instance` is called once after interpreter instantiation has
/// allocated the shared store objects. `invoke` may then select an interpreter
/// or JIT adapter according to the typed execution request. Implementations
/// are thread-confined to the Store supplied by the component linker.
struct CoreExecutionEngine {
  mut closed : Bool
  decode_fn : (@runtime.Store, Bytes) -> CoreModuleDefinition raise ComponentRuntimeError
  prepare_store_fn : (@runtime.Store) -> Unit raise @runtime.RuntimeError
  close_fn : () -> Unit
  register_rollback_fn : (@runtime.RollbackRegistrar) -> Unit
  register_definition_fn : (
    @runtime.Store,
    CoreModuleDefinition,
    @runtime.ModuleInstance,
  ) -> Unit raise ComponentRuntimeError
  invoke_fn : (
    @runtime.Store,
    @runtime.ModuleInstance,
    Int32,
    Array[@types.Value],
    CoreExecutionRequest,
  ) -> CoreExecutionOutcome raise ComponentRuntimeError
}

///|
/// An engine that accepts no further work.
///
/// Reported by a linker whose engine has already been released at terminal
/// close, so a late caller gets the same structured `Cancelled` it would get
/// from a closing lifecycle rather than reaching a closed engine.
pub fn closed_core_execution_engine() -> CoreExecutionEngine {
  CoreExecutionEngine::for_definitions(
    fn(_store, _module, _instance) raise ComponentRuntimeError {
      raise Cancelled
    },
    fn(
      _store,
      _instance,
      _func_idx,
      _args,
      _request,
    ) raise ComponentRuntimeError {
      raise Cancelled
    },
    decode=(_, _) => raise Cancelled,
    prepare_store=fn(_store) { () },
    close=fn() { () },
  )
}

///|
pub fn CoreExecutionEngine::CoreExecutionEngine(
  register_instance : (@runtime.Store, @types.Module, @runtime.ModuleInstance) -> Unit raise ComponentRuntimeError,
  invoke : (
    @runtime.Store,
    @runtime.ModuleInstance,
    Int32,
    Array[@types.Value],
    CoreExecutionRequest,
  ) -> CoreExecutionOutcome raise ComponentRuntimeError,
  prepare_store~ : (@runtime.Store) -> Unit raise @runtime.RuntimeError = fn(
    _store,
  ) {
    ()
  },
  register_rollback~ : (@runtime.RollbackRegistrar) -> Unit = fn(_registrar) {
    ()
  },
  close~ : () -> Unit = fn() { () },
) -> CoreExecutionEngine {
  CoreExecutionEngine::for_definitions(
    (store, definition, instance) => {
      register_instance(store, definition.syntax(), instance)
    },
    invoke,
    prepare_store~,
    register_rollback~,
    close~,
  )
}

///|
pub fn CoreExecutionEngine::for_definitions(
  register_definition : (
    @runtime.Store,
    CoreModuleDefinition,
    @runtime.ModuleInstance,
  ) -> Unit raise ComponentRuntimeError,
  invoke : (
    @runtime.Store,
    @runtime.ModuleInstance,
    Int32,
    Array[@types.Value],
    CoreExecutionRequest,
  ) -> CoreExecutionOutcome raise ComponentRuntimeError,
  decode~ : (@runtime.Store, Bytes) -> CoreModuleDefinition raise ComponentRuntimeError = CoreModuleDefinition::decode,
  prepare_store~ : (@runtime.Store) -> Unit raise @runtime.RuntimeError = fn(
    _store,
  ) {
    ()
  },
  register_rollback~ : (@runtime.RollbackRegistrar) -> Unit = fn(_registrar) {
    ()
  },
  close~ : () -> Unit = fn() { () },
) -> CoreExecutionEngine {
  {
    closed: false,
    decode_fn: decode,
    prepare_store_fn: prepare_store,
    close_fn: close,
    register_rollback_fn: register_rollback,
    register_definition_fn: register_definition,
    invoke_fn: invoke,
  }
}

///|
/// Release execution-engine resources after all calls and continuations end.
///
/// This operation is terminal and idempotent.
pub fn CoreExecutionEngine::close(self : CoreExecutionEngine) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  (self.close_fn)()
}

///|
pub fn CoreExecutionEngine::prepare_store(
  self : CoreExecutionEngine,
  store : @runtime.Store,
) -> Unit raise @runtime.RuntimeError {
  (self.prepare_store_fn)(store)
}

///|
pub fn CoreExecutionEngine::register_rollback(
  self : CoreExecutionEngine,
  registrar : @runtime.RollbackRegistrar,
) -> Unit {
  (self.register_rollback_fn)(registrar)
}

///|
/// Decode an embedded core module under the store budget and preserve its binary
/// identity for engines that record instruction locations.
pub fn CoreExecutionEngine::decode_module(
  self : CoreExecutionEngine,
  store : @runtime.Store,
  bytes : Bytes,
) -> CoreModuleDefinition raise ComponentRuntimeError {
  if self.closed {
    raise Cancelled
  }
  (self.decode_fn)(store, bytes)
}

///|
pub fn CoreExecutionEngine::register_instance(
  self : CoreExecutionEngine,
  store : @runtime.Store,
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> Unit raise ComponentRuntimeError {
  self.register_definition(store, HostModule(module_), instance)
}

///|
pub fn CoreExecutionEngine::register_definition(
  self : CoreExecutionEngine,
  store : @runtime.Store,
  definition : CoreModuleDefinition,
  instance : @runtime.ModuleInstance,
) -> Unit raise ComponentRuntimeError {
  if self.closed {
    raise Cancelled
  }
  store.check_instance(instance) catch {
    error => raise ComponentRuntimeError::from_core(error)
  }
  (self.register_definition_fn)(store, definition, instance)
}

///|
pub fn CoreExecutionEngine::invoke(
  self : CoreExecutionEngine,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  func_idx : Int32,
  args : Array[@types.Value],
  request : CoreExecutionRequest,
) -> CoreExecutionOutcome raise ComponentRuntimeError {
  store.check_instance(instance) catch {
    error => raise ComponentRuntimeError::from_core(error)
  }
  (self.invoke_fn)(store, instance, func_idx, args, request)
}

///|
pub impl Debug for CoreExecutionEngine with fn to_repr(_self) {
  Repr::literal("<core-execution-engine>")
}

///|
fn core_suspension_from_token(token : Int64) -> CoreSuspension {
  if token == -1L {
    Yield
  } else {
    Wait(token)
  }
}

///|
/// Consume the canonical suspension requested by the current host intrinsic.
///
/// Native execution adapters call this only while advancing a stackful core
/// invocation. Synchronous callers leave the marker for the ordinary canonical
/// trap path.
pub fn take_core_suspension() -> CoreSuspension? {
  match canon_suspend.val {
    Some(Yield) => {
      canon_suspend.val = None
      Some(Yield)
    }
    Some(Wait(waitable_set)) => {
      canon_suspend.val = None
      Some(Wait(waitable_set))
    }
    None => None
  }
}

///|
fn resume_interpreter_continuation(
  continuation : @executor.ExecutionContinuation,
) -> CoreExecutionOutcome raise ComponentRuntimeError {
  let outcome = continuation.continue_execution() catch {
    error => {
      match error {
        ResourceLimitExceeded(_)
        | ExecutionBudgetExceeded
        | ExecutionTimedOut
        | ExecutionCancelled => raise ComponentRuntimeError::from_core(error)
        _ => ()
      }
      if error is UncaughtException {
        raise UncaughtWasmException
      }
      if canon_host_exit.val is Some(status) {
        raise HostExit(status)
      }
      let message = match canon_trap_message.val {
        Some(message) => message
        None => error.to_string()
      }
      let debug = match canon_debug_message.val {
        Some(marker) => " [last=\{marker}]"
        None => ""
      }
      raise CanonCallError("\{message}\{debug}")
    }
  }
  interpreter_outcome(outcome)
}

///|
fn interpreter_outcome(
  outcome : @executor.ResumableCallOutcome,
) -> CoreExecutionOutcome raise ComponentRuntimeError {
  match outcome {
    Returned(results) => Returned(results)
    Suspended(reason, continuation) => {
      // The typed outcome now owns the suspension reason. Do not let the
      // process-local canonical marker classify a later, unrelated trap.
      canon_suspend.val = None
      Suspended(
        match reason {
          GuestEffect(_) => {
            continuation.cancel()
            raise CanonCallError("unhandled suspension")
          }
          HostCall(token) => core_suspension_from_token(token)
          CooperativeYield => CooperativeYield
          AtomicWait => Yield
        },
        CoreContinuation(
          fn() raise ComponentRuntimeError {
            resume_interpreter_continuation(continuation)
          },
          fn() { continuation.cancel() },
        ),
      )
    }
  }
}

///|
/// Default core execution adapter.
pub fn interpreter_core_execution_engine() -> CoreExecutionEngine {
  CoreExecutionEngine::for_definitions(
    fn(_store, _definition, _instance) { () },
    fn(store, instance, func_idx, args, request) raise ComponentRuntimeError {
      match request.suspension {
        RunToReturn => {
          let results = @executor.call_func_by_index(
            store, instance, func_idx, args,
          ) catch {
            error => raise component_core_error(error)
          }
          Returned(results)
        }
        Resumable => {
          let outcome = @executor.call_func_by_index_resumable(
            store,
            instance,
            func_idx,
            args,
            fn(_error) {
              match canon_suspend.val {
                Some(Yield) => Some(-1L)
                Some(Wait(waitable_set)) => Some(waitable_set)
                None => None
              }
            },
            cooperative=true,
          ) catch {
            error => raise component_core_error(error)
          }
          interpreter_outcome(outcome)
        }
      }
    },
  )
}
