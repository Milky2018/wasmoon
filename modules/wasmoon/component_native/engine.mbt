///|
#derive(Debug, Eq)
pub(all) enum NativeComponentExecutionEvent {
  RunToReturn
  Resumable
  ExplicitInterpreter
}

///|
priv enum ComponentCoreRoute {
  Native
  Interpreter
}

///|
fn component_core_route(
  request : @runtime_impl.CoreExecutionRequest,
) -> ComponentCoreRoute {
  if request.backend is InterpreterOnly {
    Interpreter
  } else {
    Native
  }
}

///|
priv struct ComponentJITContext {
  core : @core_jit.JITModuleContext
  funcrefs : @core_jit.FuncrefRegistration
  pending_suspension : Ref[@runtime_impl.CoreSuspension?]
  suspension_enabled : Ref[Bool]
}

///|
fn ComponentJITContext::close(self : ComponentJITContext) -> Unit {
  self.funcrefs.release()
  self.core.close()
}

///|
fn component_jit_error(
  error : @core_jit.JITCoreCallError,
) -> @runtime_impl.ComponentRuntimeError {
  match error {
    Exit(code) => HostExit(code)
    Cancelled => Cancelled
    HostInvocation(error) =>
      @runtime_impl.ComponentRuntimeError::from_core(error)
    UncaughtException => UncaughtWasmException
    Trap(Unreachable, _) =>
      CanonCallError("wasm trap: wasm `unreachable` instruction executed")
    Trap(_, message) => CanonCallError("wasm trap: \{message}")
    error => CanonCallError("component JIT invocation failed: \{error}")
  }
}

///|
fn component_native_outcome(
  context : ComponentJITContext,
  outcome : @core_jit.JITCoreCallOutcome,
) -> @runtime_impl.CoreExecutionOutcome raise @runtime_impl.ComponentRuntimeError {
  match outcome {
    NativeCoreReturned(results) => {
      context.pending_suspension.val = None
      Returned(results)
    }
    NativeCoreSuspended(native_reason, native_continuation) => {
      let reason : @runtime_impl.CoreSuspension = match native_reason {
        HostCall => {
          guard context.pending_suspension.val is Some(reason) else {
            native_continuation.cancel()
            raise CanonCallError(
              "native core execution suspended without a canonical reason",
            )
          }
          reason
        }
        CooperativeYield => CooperativeYield
        AtomicWait => Yield
      }
      context.pending_suspension.val = None
      Suspended(
        reason,
        CoreContinuation(
          fn() raise @runtime_impl.ComponentRuntimeError {
            context.pending_suspension.val = None
            context.suspension_enabled.val = true
            defer {
              context.suspension_enabled.val = false
            }
            let resumed = native_continuation.continue_execution() catch {
              error => raise component_jit_error(error)
            }
            component_native_outcome(context, resumed)
          },
          fn() { native_continuation.cancel() },
        ),
      )
    }
  }
}

///|
fn native_component_session_with_contexts(
  opt_level : Int32,
  on_execution : (NativeComponentExecutionEvent) -> Unit,
  formbt~ : Bool = false,
  prepared_code~ : NativeComponentCode? = None,
  on_compile~ : () -> Unit = fn() { () },
) -> (@runtime_impl.CoreExecutionEngine, Map[Int32, ComponentJITContext]) {
  let contexts : Map[Int32, ComponentJITContext] = Map([])
  // Distinct binaries can decode to the same AST with different instruction
  // offsets. Match the decoded definition as well as its current contents.
  let definitions : Map[Bytes, Array[(@types.Module, Bytes)]] = Map([])
  let rollback_registrar : Ref[@runtime.RollbackRegistrar?] = Ref(None)
  let interpreter = @runtime_impl.interpreter_core_execution_engine()
  let target = try @wasmoon_jit.host_native_target() catch {
    _ => None
  } noraise {
    value => Some(value)
  }
  let owner : Ref[@runtime.StoreIdentity?] = Ref(None)
  let closed = Ref(false)
  fn check_store(store : @runtime.Store) -> Unit raise @runtime.RuntimeError {
    if closed.val || store.is_closed() {
      raise StoreClosed
    }
    if owner.val is Some(identity) {
      guard identity.matches(store) else { raise ForeignStore }
    } else {
      owner.val = Some(store.identity())
    }
  }
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(store, module_, instance) raise @runtime_impl.ComponentRuntimeError {
      check_store(store) catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
      if contexts.get(instance.store_index()) is Some(existing) {
        existing.core.bind_instance(store, instance) catch {
          error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
        }
        return
      }
      guard target is Some(target) else {
        raise NativeEngineUnavailable(
          "the host architecture has no Wasmoon native component target",
        )
      }
      let pending_suspension : Ref[@runtime_impl.CoreSuspension?] = Ref(None)
      let suspension_enabled = Ref(false)
      let mut source_bytes = None
      if definitions.get(@encoder.encode_bytes(module_)) is Some(entries) {
        for i = entries.length() - 1; i >= 0; i = i - 1 {
          let (decoded, bytes) = entries[i]
          if physical_equal(decoded, module_) {
            source_bytes = Some(bytes)
            break
          }
        }
      }
      let (core, funcrefs) = load_component_jit_context(
        module_,
        instance,
        store,
        target,
        opt_level,
        fn(_error) {
          if !suspension_enabled.val {
            return false
          }
          match @runtime_impl.take_core_suspension() {
            Some(reason) => {
              pending_suspension.val = Some(reason)
              true
            }
            None => false
          }
        },
        formbt~,
        source_bytes~,
        prepared_code~,
        on_compile~,
      )
      let instance_idx = instance.store_index()
      let context = { core, funcrefs, pending_suspension, suspension_enabled, }
      contexts[instance_idx] = context
      if rollback_registrar.val is Some(registrar) {
        registrar.on_rollback(fn() {
          if contexts.get(instance_idx) is Some(active_context) {
            active_context.close()
            contexts.remove(instance_idx)
          }
        })
      }
    },
    fn(
      store,
      instance,
      function_index,
      arguments,
      request,
    ) raise @runtime_impl.ComponentRuntimeError {
      check_store(store) catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
      if component_core_route(request) is Interpreter {
        let outcome = interpreter.invoke(
          store, instance, function_index, arguments, request,
        )
        on_execution(ExplicitInterpreter)
        return outcome
      }
      guard contexts.get(instance.store_index()) is Some(context) else {
        raise NativeCompilationFailed(
          "native context is missing for core instance \{instance.store_index()}",
        )
      }
      context.pending_suspension.val = None
      context.suspension_enabled.val = request.suspension is Resumable
      context.core.jit_module.set_cooperative_scheduling(
        request.suspension is Resumable,
      )
      |> ignore
      defer {
        context.suspension_enabled.val = false
      }
      let outcome = context.core.call_core_func_resumable(
        store, instance, function_index, arguments,
      ) catch {
        error => raise component_jit_error(error)
      }
      if request.suspension is Resumable {
        on_execution(Resumable)
        component_native_outcome(context, outcome)
      } else {
        on_execution(RunToReturn)
        match outcome {
          NativeCoreReturned(results) => Returned(results)
          NativeCoreSuspended(_, continuation) => {
            continuation.cancel()
            raise CanonCallError(
              "native run-to-return core execution unexpectedly suspended",
            )
          }
        }
      }
    },
    module_decoded=(store, module_, bytes) => {
      check_store(store) catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
      let key = @encoder.encode_bytes(module_)
      let entries = definitions.get_or_init(key, fn() { [] })
      entries.push((module_, bytes))
      if rollback_registrar.val is Some(registrar) {
        registrar.on_rollback(fn() {
          entries.pop() |> ignore
          if entries.is_empty() {
            definitions.remove(key)
          }
        })
      }
    },
    prepare_store=fn(store) raise @runtime.RuntimeError {
      check_store(store)
      store.enable_c_heap()
    },
    register_rollback=fn(registrar) {
      rollback_registrar.val = Some(registrar)
      registrar.on_finish(fn() { rollback_registrar.val = None })
    },
    close=fn() {
      if closed.val {
        return
      }
      closed.val = true
      owner.val = None
      for _, context in contexts {
        context.close()
      }
      contexts.clear()
      definitions.clear()
    },
  )
  (engine, contexts)
}

///|
pub fn open_native_component_session(
  opt_level~ : Int32 = 2,
  formbt~ : Bool = false,
  on_execution~ : (NativeComponentExecutionEvent) -> Unit = fn(_event) { () },
) -> @runtime_impl.CoreExecutionEngine {
  let normalized_level = if opt_level < 0 {
    0
  } else if opt_level > 3 {
    3
  } else {
    opt_level
  }
  let (engine, _) = native_component_session_with_contexts(
    normalized_level,
    on_execution,
    formbt~,
  )
  engine
}
