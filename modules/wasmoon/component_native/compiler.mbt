///|
fn validate_component_core_module(
  module_ : @types.Module,
) -> @validator.ValidatedModule raise @runtime_impl.ComponentRuntimeError {
  @validator.ValidatedModule::new_with_context(
    module_,
    features=WasmFeatures(stack_switching=true),
  ) catch {
    error =>
      raise NativeCompilationFailed("core module validation failed: \{error}")
  }
}

///|
fn compile_component_artifact(
  validated : @validator.ValidatedModule,
  target : @wasmoon_jit.NativeTarget,
  actual_memory_max : Int32?,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  nan_canonicalization~ : Bool,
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
  let (artifact, _) = @wasmoon_jit.compile_validated_module_to_jit(
    validated,
    nan_canonicalization~,
    debug=false,
    dump_on_trap=false,
    actual_memory_max~,
    force_subtype_indirect_check=Some(true),
    enable_cancellation=true,
    source_module~,
    instance_rewritten~,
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
  classify_suspension : (@runtime.RuntimeError) -> Bool,
  engine~ : @core_jit.Engine = Eager,
  tier_budget? : Int32,
  formbt~ : Bool = false,
  prepared_code~ : NativeComponentCode? = None,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache = EntryTrampolineCache(),
  on_compile~ : () -> Unit = fn() { () },
) -> @core_jit.JITModuleContext raise @runtime_impl.ComponentRuntimeError {
  // Checkpoints and compile hooks may reenter caller code. Keep effect proofs,
  // compiled bodies and the later installation metadata on the same snapshot.
  let (module_, source_bytes, instruction_sources) = match definition {
    HostModule(m) => (m.snapshot(), None, [])
    BinaryModule(decoded) =>
      (
        definition.syntax(),
        Some(decoded.bytes()),
        decoded.instruction_sources(),
      )
  }
  store.check_instance(instance) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  fn checkpoint() -> Unit raise @runtime_impl.ComponentRuntimeError {
    if store.execution_scope() is Some(scope) {
      scope.check() catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
    }
  }
  checkpoint()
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
  let lowered_module = @core_jit.rewrite_module_alias_indices_for_jit(
    module_, instance,
  )
  let rewritten = !physical_equal(lowered_module, module_)
  let prepared = match (prepared_code, source_bytes) {
    (Some(code), Some(bytes)) if code.target == target &&
      code.formbt == formbt &&
      code.nan_canonicalization == store.nan_canonicalization &&
      !rewritten => code.artifacts.get((bytes, actual_memory_max))
    _ => None
  }
  if prepared is None && engine is (Tiered | Nova) {
    on_compile()
    let validated = validate_component_core_module(module_)
    return @core_jit.bind_nova(
      store,
      validated,
      instance,
      budget=if engine is Tiered {
        Some(tier_budget.unwrap_or(@core_jit.DEFAULT_TIERED_BUDGET))
      } else {
        None
      },
      adaptive_budget=engine is Tiered && tier_budget is None,
      enable_cancellation=true,
      formbt=engine is Tiered && formbt,
      source_module=source_bytes,
      instruction_sources~,
      force_subtype_indirect_check=Some(true),
      classify_suspension~,
    ) catch {
      LinkErrorDetail(msg) => raise NativeCompilationFailed(msg)
      error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
    }
  }
  let (loaded, signatures, name_resolver) = match prepared {
    Some(cached) =>
      (
        cached.loaded,
        cached.signatures,
        Some(fn(index : Int32) -> String? {
          if index >= 0 && index < cached.function_names.length() {
            cached.function_names[index]
          } else {
            None
          }
        }),
      )
    None => {
      on_compile()
      let validated = validate_component_core_module(lowered_module)
      let loaded = verify_component_artifact(
        compile_component_artifact(
          validated,
          target,
          actual_memory_max,
          source_module=source_bytes,
          instance_rewritten=source_bytes is Some(_) && rewritten,
          nan_canonicalization=store.nan_canonicalization,
          instruction_sources~,
          checkpoint~,
          formbt~,
        ),
      )
      (
        loaded,
        @core_jit.build_validated_readonly_func_signatures(validated),
        Some(fn(index) { validated.jit_function_name_opt(index) }),
      )
    }
  }
  let jit_module = @jit.JITModule::load_with_import_resolver(
    loaded,
    signatures,
    @core_jit.jit_import_resolver(instance, store),
    resource_budget=store.resource_budget,
    entry_cache~,
    name_resolver~,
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
