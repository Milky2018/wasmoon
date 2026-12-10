///|
fn rewrite_component_alias_indices(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> @types.Module {
  @core_jit.rewrite_module_alias_indices_for_jit(module_, instance)
}

///|
fn compile_component_artifact(
  module_ : @types.Module,
  target : @wasmoon_jit.NativeTarget,
  actual_memory_max : Int32?,
  opt_level : Int32,
  formbt~ : Bool = false,
  checkpoint~ : () -> Unit raise @runtime_impl.ComponentRuntimeError,
) -> @artifact.Artifact raise @runtime_impl.ComponentRuntimeError {
  checkpoint()
  let pending_cancel : Ref[@runtime_impl.ComponentRuntimeError?] = {
    val: None,
  }
  let check_cancel = fn() -> Bool {
    if pending_cancel.val is Some(_) {
      return true
    }
    try {
      checkpoint()
      false
    } catch {
      error => {
        pending_cancel.val = Some(error)
        true
      }
    }
  }
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
    actual_memory_max~,
    opt_level~,
    force_subtype_indirect_check=Some(true),
    enable_cancellation=true,
    formbt~,
    target=Some(target),
    identity_namespace="component-core-module",
    check_cancel~,
  ) catch {
    Cancelled =>
      match pending_cancel.val {
        Some(error) => raise error
        None => raise NativeCompilationFailed("component compilation cancelled")
      }
    ValidationFailed(msg) =>
      raise NativeCompilationFailed("core module validation failed: \{msg}")
    ManifestFailed(msg) =>
      raise NativeCompilationFailed("artifact manifest failed: \{msg}")
    OptimizationFailed(func_idx, msg) =>
      raise NativeCompilationFailed(
        "core function \{func_idx} optimization failed: \{msg}",
      )
    LoweringFailed(func_idx, msg) =>
      raise NativeCompilationFailed(
        "core function \{func_idx} compilation failed: \{msg}",
      )
    ParseFailed(msg) | TargetFailed(msg) => raise NativeCompilationFailed(msg)
  }
  if pending_cancel.val is Some(error) {
    raise error
  }
  artifact
}

///|
fn load_component_jit_context(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  target : @wasmoon_jit.NativeTarget,
  opt_level : Int32,
  classify_suspension : (@runtime.RuntimeError) -> Bool,
  formbt~ : Bool = false,
  prepared_code~ : NativeComponentCode? = None,
  on_compile~ : () -> Unit = fn() { () },
) -> (@core_jit.JITModuleContext, @core_jit.FuncrefRegistration) raise @runtime_impl.ComponentRuntimeError {
  let module_ = module_.snapshot()
  store.check_instance(instance) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  let lowered_module = rewrite_component_alias_indices(module_, instance)
  let actual_memory_max = if instance.mem_addrs.length() > 0 {
    let memory = store.get_mem(instance.mem_addrs[0]) catch {
      error =>
        raise NativeCompilationFailed(
          "cannot inspect component memory limits: \{error}",
        )
    }
    memory.get_limits().1
  } else {
    None
  }
  fn checkpoint() -> Unit raise @runtime_impl.ComponentRuntimeError {
    if store.execution_scope() is Some(scope) {
      scope.check() catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
    }
  }
  checkpoint()
  let prepared = match prepared_code {
    Some(code) if code.target == target &&
      code.opt_level == opt_level &&
      code.formbt == formbt =>
      code.artifacts.get(
        (@encoder.encode_bytes(lowered_module), actual_memory_max),
      )
    _ => None
  }
  let artifact = match prepared {
    Some(artifact) => artifact
    None => {
      on_compile()
      compile_component_artifact(
        lowered_module,
        target,
        actual_memory_max,
        opt_level,
        checkpoint~,
        formbt~,
      )
    }
  }
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact) catch {
    error =>
      raise NativeCompilationFailed(
        "compiled artifact verification failed: \{Repr(error)}",
      )
  }
  let jit_module = @jit.JITModule::load_artifact_with_imports(
    loaded,
    @core_jit.build_func_signatures(lowered_module),
    @core_jit.build_external_imports_for_jit(lowered_module, instance, store),
    resource_budget=store.resource_budget,
    function_names=@wasmoon_jit.build_jit_function_names(lowered_module),
  ) catch {
    CodeQuotaExceeded => raise ResourceLimitExceeded(CodeBytes)
    ContextAllocationFailed(..)
    | ImportTrampolineAllocationFailed(..) as error =>
      raise ResourceExhausted(error.to_string())
    ArtifactInstallationFailed(cause~) as error =>
      match cause {
        CodeQuotaExceeded => raise ResourceLimitExceeded(CodeBytes)
        AllocationFailed(_) | TrampolineAllocationFailed(_) =>
          raise ResourceExhausted(error.to_string())
        _ =>
          raise NativeCompilationFailed(
            "artifact installation failed: \{error}",
          )
      }
    error =>
      raise NativeCompilationFailed("artifact installation failed: \{error}")
  }
  errdefer jit_module.close()
  @core_jit.bind_owned_jit_module_context(
    lowered_module,
    jit_module,
    instance,
    store,
    classify_suspension~,
  ) catch {
    GlobalInit(error) | SegmentInit(error) =>
      raise NativeCompilationFailed("reference transfer failed: \{error}")
    FuncrefRegistration(error)
    | MemoryInit(error)
    | TableInit(error)
    | HostcallDispatcher(error) =>
      raise @runtime_impl.ComponentRuntimeError::from_core(error)
    FiberStackConfiguration =>
      raise NativeCompilationFailed(
        "JIT native fiber stack configuration failed",
      )
  }
}
