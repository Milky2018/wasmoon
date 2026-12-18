///|
priv struct PreparedNativeModule {
  lowered : @types.Module
  validated : @validator.ValidatedModule
  actual_memory_max : Int32?
  local_compile_mask : Array[Bool]?
  instance_rewritten : Bool
}

///|
fn prepare_native_module(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  prevalidated : @validator.ValidatedModule?,
  features : @validator.WasmFeatures,
  source_module : Bytes?,
  entry~ : Int32? = None,
) -> Result[PreparedNativeModule, String] {
  let lowered_mod = @core_jit.rewrite_module_alias_indices_for_jit(
    mod_, instance,
  )
  let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
    let mem = store.get_mem(instance.mem_addrs[0]) catch {
      _ => return Err("JIT strict mode: memory not found")
    }
    let (_, max) = mem.get_limits()
    max
  } else {
    None
  }
  let rewritten = !physical_equal(mod_, lowered_mod)
  let validated = match prevalidated {
    Some(evidence) if !rewritten => evidence
    _ =>
      validate_module_for_execution(lowered_mod, features~) catch {
        error => return Err("JIT strict mode: \{error}")
      }
  }
  Ok({
    lowered: lowered_mod,
    validated,
    actual_memory_max,
    local_compile_mask: match entry {
      Some(index) => build_compile_mask(lowered_mod, [index])
      None => build_export_compile_mask(lowered_mod)
    },
    instance_rewritten: source_module is Some(_) && rewritten,
  })
}

///|
/// Probe only complete JIT images. A miss must leave compilation to Nova.
async fn bind_cached_jit(
  module_ : @types.Module,
  evidence : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  source : Bytes?,
  options : RunOptions,
  entry~ : Int32?,
) -> @core_jit.JITModuleContext? raise @runtime.RuntimeError {
  guard options.explore_output is None &&
    run_cache_directory(source, options.dump_on_trap) is Some(directory) else {
    return None
  }
  let preload = entry is None
  let input = match
    prepare_native_module(
      module_,
      instance,
      store,
      Some(evidence),
      evidence.features(),
      source,
      entry~,
    ) {
    Ok(input) => input
    Err(message) => raise LinkErrorDetail(message)
  }
  let plan = @compiler.CompilationPlan::prepare(
    input.validated,
    source_module=source,
    instance_rewritten=input.instance_rewritten,
    actual_memory_max=input.actual_memory_max,
    options.opt_level,
    local_compile_mask=input.local_compile_mask,
    force_subtype_indirect_check=if preload { Some(true) } else { None },
    enable_cancellation=preload,
    nan_canonicalization=options.nan_canonicalization,
    formbt=options.formbt,
    closed_table=!preload &&
      use_closed_table(
        input.lowered,
        closed_store=options.preloads.is_empty(),
        opt_level=options.opt_level,
      ),
  ) catch {
    _ => return None
  }
  guard @wasmoon_jit.load_jit_cache_for_manifest(
      directory,
      plan.manifest,
      @wasmoon_jit.jit_artifact_compatibility(plan.manifest),
    )
    is Some(loaded) else {
    return None
  }
  match
    bind_native_module_context(
      input.lowered,
      instance,
      store,
      loaded,
      _ => false,
      use_subtype_indirect_check=preload ||
        module_indirect_subtype_check_reason(input.lowered) is Some(_),
    ) {
    Ok(context) => {
      @logger.debug("JIT: cache hit (tiered)")
      Some(context)
    }
    Err(message) => raise LinkErrorDetail(message)
  }
}

///|
async fn compile_preload(
  mod_ : @types.Module,
  prevalidated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  opt_level : Int32,
  source_module : Bytes?,
  instruction_sources : Array[Array[@types.InstructionSource]],
  formbt : Bool,
  dump_on_trap : Bool,
) -> Result[@core_jit.JITModuleContext, String] {
  let input = match
    prepare_native_module(
      mod_,
      instance,
      store,
      Some(prevalidated),
      prevalidated.features(),
      source_module,
    ) {
    Ok(value) => value
    Err(message) => return Err(message)
  }
  let result = @wasmoon_jit.load_or_compile_validated_jit(
    input.validated,
    source_module~,
    instruction_sources~,
    opt_level~,
    formbt~,
    cache_dir=run_cache_directory(source_module, dump_on_trap),
    actual_memory_max=input.actual_memory_max,
    local_compile_mask=input.local_compile_mask,
    force_subtype_indirect_check=Some(true),
    enable_cancellation=true,
    nan_canonicalization=store.nan_canonicalization,
    instance_rewritten=input.instance_rewritten,
    on_debug=if @logger.is_debug_enabled() { Some(@logger.debug) } else { None },
  ) catch {
    err => return Err("JIT strict mode: compilation failed: \{err}")
  }
  report_cache_write(result.write_result) |> ignore
  bind_native_module_context(input.lowered, instance, store, result.loaded, _ => {
    false
  })
}

///|
/// Compile and bind a native module before it can be called or exported.
fn compile_native_module_context(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  opt_level : Int32,
  on_loaded : (Int32) -> Unit,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  features~ : @validator.WasmFeatures = WasmFeatures(),
  classify_suspension : (@runtime.RuntimeError) -> Bool,
) -> Result[@core_jit.JITModuleContext, String] {
  let input = match
    prepare_native_module(mod_, instance, store, None, features, source_module) {
    Ok(value) => value
    Err(message) => return Err(message)
  }
  let (artifact, _) = @wasmoon_jit.compile_validated_module_to_jit(
    input.validated,
    debug=false,
    dump_on_trap=false,
    actual_memory_max=input.actual_memory_max,
    opt_level~,
    local_compile_mask=input.local_compile_mask,
    force_subtype_indirect_check=Some(true),
    formbt~,
    nan_canonicalization=store.nan_canonicalization,
    enable_cancellation=true,
    source_module~,
    instruction_sources~,
    instance_rewritten=input.instance_rewritten,
  ) catch {
    err => return Err("JIT strict mode: compilation failed: \{err}")
  }
  let loaded = verify_compiled_jit_artifact(artifact) catch {
    err =>
      return Err("JIT strict mode: artifact verification failed: \{Repr(err)}")
  }
  bind_native_module_context(
    input.lowered,
    instance,
    store,
    loaded,
    on_loaded~,
    classify_suspension,
  )
}

///|
fn bind_native_module_context(
  lowered_mod : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  loaded : @wasmoon_jit.LoadedArtifact,
  on_loaded? : (Int32) -> Unit,
  classify_suspension : (@runtime.RuntimeError) -> Bool,
  use_subtype_indirect_check~ : Bool = true,
) -> Result[@core_jit.JITModuleContext, String] {
  let readonly_signatures = @core_jit.build_readonly_func_signatures(
    lowered_mod,
  )
  let explicit_names = @compiler.build_explicit_jit_function_names(lowered_mod)
  let mask = instance.callable_function_mask()
  let resolve_import = @core_jit.jit_import_resolver(instance, store)
  let jm = @jit.JITModule::load_with_import_resolver(
    loaded,
    [],
    resolve_import,
    start=lowered_mod.start,
    name_resolver=Some(fn(idx) { explicit_names.get(idx) }),
    readonly_signatures=Some(readonly_signatures),
    callable_mask=if mask.is_empty() { None } else { Some(mask) },
    resource_budget=store.resource_budget,
  ) catch {
    err => return Err("JIT strict mode: failed to create JIT module: \{err}")
  }
  if on_loaded is Some(notify) {
    notify(loaded.verified().metadata.functions.length())
  }
  let (jit_ctx, _) = @core_jit.bind_owned_jit_module_context(
    lowered_mod,
    jm,
    instance,
    store,
    classify_suspension~,
    require_fiber_stack=true,
    use_subtype_indirect_check~,
  ) catch {
    error => return Err("JIT instance binding failed: \{Repr(error)}")
  }
  Ok(jit_ctx)
}
