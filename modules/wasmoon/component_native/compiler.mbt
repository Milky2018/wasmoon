///|
fn rewrite_component_alias_indices(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> @types.Module {
  @core_jit.rewrite_module_alias_indices_for_jit(module_, instance)
}

///|
fn component_function_name(module_ : @types.Module, index : Int32) -> String {
  for export_ in module_.exports {
    if export_.desc is Func(exported) && exported == index {
      return export_.name
    }
  }
  "func_\{index}"
}

///|
fn compile_component_artifact(
  module_ : @types.Module,
  target : @wasmoon_jit.NativeTarget,
  actual_memory_max : Int32?,
  opt_level : Int32,
  source_bytes~ : Bytes,
  nan_canonicalization~ : Bool,
  rewritten_binary~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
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
    nan_canonicalization~,
    debug=false,
    dump_on_trap=false,
    actual_memory_max~,
    opt_level~,
    force_subtype_indirect_check=Some(true),
    enable_cancellation=true,
    stack_switching=true,
    source_module=Some(source_bytes),
    rewritten_binary~,
    instruction_sources~,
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
    LoweringFailed(func_idx, msg) | NovaExperimental(func_idx, msg) =>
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
fn verify_component_artifact(
  artifact : @artifact.Artifact,
) -> @wasmoon_jit.LoadedArtifact raise @runtime_impl.ComponentRuntimeError {
  @wasmoon_jit.verify_compiled_jit_artifact(artifact) catch {
    error =>
      raise NativeCompilationFailed(
        "compiled artifact verification failed: \{Repr(error)}",
      )
  }
}

///|
fn load_component_jit_context(
  definition : @runtime_impl.CoreModuleDefinition,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  target : @wasmoon_jit.NativeTarget,
  opt_level : Int32,
  classify_suspension : (@runtime.RuntimeError) -> Bool,
  formbt~ : Bool = false,
  prepared_code~ : NativeComponentCode? = None,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache = EntryTrampolineCache(),
  on_compile~ : () -> Unit = fn() { () },
) -> @core_jit.JITModuleContext raise @runtime_impl.ComponentRuntimeError {
  // Checkpoints and compile hooks may reenter caller code. Keep effect proofs,
  // compiled bodies and the later installation metadata on the same snapshot.
  let (module_, source_bytes) = match definition {
    HostModule(m) => (m.snapshot(), None)
    BinaryModule(decoded) => (definition.syntax(), Some(decoded.bytes()))
  }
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
  let rewritten_binary = if physical_equal(lowered_module, module_) {
    None
  } else {
    Some(@encoder.encode_bytes(lowered_module))
  }
  let prepared = match (prepared_code, source_bytes) {
    (Some(code), Some(bytes)) if code.target == target &&
      code.opt_level == opt_level &&
      code.formbt == formbt &&
      code.nan_canonicalization == store.nan_canonicalization &&
      rewritten_binary is None => code.artifacts.get((bytes, actual_memory_max))
    _ => None
  }
  let loaded = match prepared {
    Some(loaded) => loaded
    None => {
      on_compile()
      let instruction_sources = match definition {
        BinaryModule(decoded) => decoded.instruction_sources()
        HostModule(_) => []
      }
      verify_component_artifact(
        compile_component_artifact(
          lowered_module,
          target,
          actual_memory_max,
          opt_level,
          source_bytes=source_bytes.unwrap_or_else(() => {
            @encoder.encode_bytes(module_)
          }),
          rewritten_binary~,
          nan_canonicalization=store.nan_canonicalization,
          instruction_sources~,
          checkpoint~,
          formbt~,
        ),
      )
    }
  }
  let jit_module = @jit.JITModule::load_with_import_resolver(
    loaded,
    @core_jit.build_func_signatures(lowered_module),
    @core_jit.jit_import_resolver(instance, store),
    resource_budget=store.resource_budget,
    entry_cache~,
    function_names=Array::makei(
      @types.count_func_imports(lowered_module.imports) +
      lowered_module.funcs.length(),
      fn(index) { component_function_name(lowered_module, index) },
    ),
  ) catch {
    CodeQuotaExceeded => raise ResourceLimitExceeded(CodeBytes)
    ContextAllocationFailed(..) as error =>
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
  let (context, _) = @core_jit.bind_owned_jit_module_context(
    lowered_module,
    jit_module,
    instance,
    store,
    classify_suspension~,
  ) catch {
    GlobalInit(error)
    | SegmentInit(error)
    | FuncrefRegistration(error)
    | MemoryInit(error)
    | TableInit(error)
    | HostcallDispatcher(error) =>
      raise @runtime_impl.ComponentRuntimeError::from_core(error)
    FiberStackConfiguration =>
      raise NativeCompilationFailed(
        "JIT native fiber stack configuration failed",
      )
  }
  context
}
