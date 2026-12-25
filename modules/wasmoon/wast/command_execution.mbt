///|
/// Instantiation and compilation finish before the selected engine runs start.
priv struct PreparedWastModule {
  validated : @validator.ValidatedModule
  instance : @runtime.ModuleInstance
  jit : @core_jit.JITModuleContext?
  name : String?
}

///|
priv enum EphemeralWastFailure {
  JitBuildFailure(String)
  ExecutionFailure(WastRunnerError)
}

///|
fn prepare_wast_module_validated(
  ctx : WastContext,
  validated : @validator.ValidatedModule,
  name : String?,
  cooperative~ : Bool = false,
) -> Result[PreparedWastModule, EphemeralWastFailure] {
  let before_instances = ctx.store.counts().instances
  let instance = @executor.instantiate_validated_module_with_imports_unstarted(
    ctx.store,
    validated,
    ctx.build_imports(),
  ) catch {
    error => {
      // Active element segments run after `store.publish_core_instance()`, so a
      // later segment OOB trap can leave funcrefs pointing at this partial
      // instance inside imported tables. Bind it so native indirect calls work.
      if ctx.engine.is_native() &&
        ctx.store.counts().instances > before_instances {
        if (Some(ctx.store.get_instance(ctx.store.counts().instances - 1)) catch {
            _ => None
          })
          is Some(partial_instance) {
          match
            ctx.bind_instance_engine(validated, partial_instance, cooperative~) {
            Ok(_) => ()
            Err(message) => return Err(JitBuildFailure(message))
          }
        }
      }
      return Err(ExecutionFailure(classify_runtime_failure(error)))
    }
  }
  let jit = match ctx.bind_instance_engine(validated, instance, cooperative~) {
    Ok(bound) => bound
    Err(message) => return Err(JitBuildFailure(message))
  }
  Ok({ validated, instance, jit, name, })
}

///|
fn prepare_wast_module_or_raise(
  ctx : WastContext,
  validated : @validator.ValidatedModule,
  name : String?,
  cooperative~ : Bool = false,
) -> PreparedWastModule raise WastRunnerError {
  match prepare_wast_module_validated(ctx, validated, name, cooperative~) {
    Ok(prepared) => prepared
    Err(JitBuildFailure(message)) =>
      raise RuntimeError("JIT module compile failed: \{message}")
    Err(ExecutionFailure(error)) => raise error
  }
}

///|
fn publish_wast_module(
  ctx : WastContext,
  prepared : PreparedWastModule,
) -> Unit {
  ctx.modules.publish(prepared.instance, prepared.name)
  if prepared.name is Some(name) && ctx.register_named_modules {
    ctx.modules.register(name, prepared.instance)
  }
}

///|
fn call_interpreter_func_with_exception(
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  index : Int32,
  args : Array[@types.Value],
) -> Array[@types.Value] raise WastRunnerError {
  let outcome = @executor.call_func_by_index_with_exception(
    store, instance, index, args,
  ) catch {
    error => raise classify_runtime_failure(error)
  }
  match outcome {
    Returned(values) => values
    Thrown(_, _) => raise GuestException
    HostFailed(error) => raise RuntimeError(error.to_string())
  }
}

///|
/// Execute a module-indexed function under a native engine, never falling back
/// to `@executor` for guest `WasmFunc` bodies.
fn invoke_wast_native_func(
  ctx : WastContext,
  instance : @runtime.ModuleInstance,
  index : Int32,
  args : Array[@types.Value],
) -> Array[@types.Value] raise WastRunnerError {
  match
    resolve_wast_call(ctx, instance, ctx.jit_for_instance(instance), index) {
    (target_instance, Some(target_jit), target_index) =>
      target_jit.call_core_func(ctx.store, target_instance, target_index, args) catch {
        error => raise classify_jit_failure(error)
      }
    (target_instance, None, target_index) =>
      call_interpreter_func_with_exception(
        ctx.store,
        target_instance,
        target_index,
        args,
      )
  }
}

///|
fn run_prepared_wast_start(
  ctx : WastContext,
  prepared : PreparedWastModule,
) -> Unit raise WastRunnerError {
  guard prepared.validated.start() is Some(index) else { return }
  let (target_instance, target_jit, target_index) = resolve_wast_call(
    ctx,
    prepared.instance,
    prepared.jit,
    index,
  )
  let _ = match target_jit {
    Some(jit) =>
      jit.call_core_func(ctx.store, target_instance, target_index, []) catch {
        error => raise classify_jit_failure(error)
      }
    None =>
      call_interpreter_func_with_exception(
        ctx.store,
        target_instance,
        target_index,
        [],
      )
  }
}

///|
fn instantiate_ephemeral_wast_module(
  ctx : WastContext,
  validated : @validator.ValidatedModule,
) -> Result[Unit, EphemeralWastFailure] {
  let prepared = match prepare_wast_module_validated(ctx, validated, None) {
    Ok(value) => value
    Err(failure) => return Err(failure)
  }
  run_prepared_wast_start(ctx, prepared) catch {
    error => return Err(ExecutionFailure(error))
  }
  Ok(())
}

///|
fn instantiate_validated_script_module(
  ctx : WastContext,
  validated : @validator.ValidatedModule,
  name : String?,
) -> Unit raise WastRunnerError {
  let prepared = prepare_wast_module_or_raise(ctx, validated, name)
  run_prepared_wast_start(ctx, prepared)
  publish_wast_module(ctx, prepared)
}

///|
/// Resolve a call target in `ctx.engine`. In native mode, guest `WasmFunc`
/// targets always resolve to their defining `JITModuleContext`; only genuine
/// host functions return `None`.
fn resolve_wast_call(
  ctx : WastContext,
  instance : @runtime.ModuleInstance,
  jit : @core_jit.JITModuleContext?,
  index : Int32,
) -> (@runtime.ModuleInstance, @core_jit.JITModuleContext?, Int32) raise WastRunnerError {
  if !ctx.engine.is_native() {
    return (instance, None, index)
  }
  let resolved = @core_jit.resolve_core_call(ctx.store, instance, jit, index, lookup_owner=owner => {
    ctx.jit_for_instance(owner)
  }) catch {
    LinkErrorDetail(detail) => raise RuntimeError(detail)
    error => raise classify_runtime_failure(error)
  }
  match resolved {
    Native(target_instance, target_jit, target_index) =>
      (target_instance, Some(target_jit), target_index)
    Host(target_instance, target_index) => (target_instance, None, target_index)
  }
}

///|
fn classify_jit_failure(error : @core_jit.JITCoreCallError) -> WastRunnerError {
  match error {
    UncaughtException => GuestException
    Trap(UnhandledSuspension, _) => GuestSuspension
    Trap(StackExhaustion, message) => GuestExhaustion(message)
    Trap(_, message) => GuestTrap(message)
    error => RuntimeError(error.to_string())
  }
}
