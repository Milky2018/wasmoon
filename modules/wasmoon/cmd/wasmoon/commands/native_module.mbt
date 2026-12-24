///|
using @wasmoon_jit {verify_compiled_jit_artifact}

///|
priv struct PreparedNativeModule {
  lowered : @types.Module
  validated : @validator.ValidatedModule
  actual_memory_max : Int32?
  compile_roots : Array[Int32]
  local_compile_mask : Array[Bool]?
  instance_rewritten : Bool
}

///|
fn default_compile_roots(mod_ : @types.Module, entry : Int32?) -> Array[Int32] {
  match entry {
    Some(index) => [index]
    None => @compiler.export_compile_roots(mod_)
  }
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
  compute_mask~ : Bool = false,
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
  let compile_roots = default_compile_roots(lowered_mod, entry)
  Ok({
    lowered: lowered_mod,
    validated,
    actual_memory_max,
    compile_roots,
    local_compile_mask: if compute_mask {
      build_compile_mask(lowered_mod, compile_roots)
    } else {
      None
    },
    instance_rewritten: source_module is Some(_) && rewritten,
  })
}

///|
/// Probe only complete JIT images. A miss must leave compilation to Nova
/// without forcing deferred Section-10 body decoding on lazy evidence.
async fn bind_cached_jit(
  module_ : @types.Module,
  evidence : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  source : Bytes?,
  directory : String,
  closed_store~ : Bool,
  entry~ : Int32?,
  formbt~ : Bool = false,
) -> @core_jit.JITModuleContext? raise @runtime.RuntimeError {
  let preload = entry is None
  let force_subtype_indirect_check = if preload { Some(true) } else { None }
  let (lowered, validated, manifest) = if evidence.has_lazy_bodies() &&
    !@core_jit.has_aliased_mutable_globals_or_tags(module_, instance) {
    guard source is Some(bytes) else { return None }
    let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
      let mem = store.get_mem(instance.mem_addrs[0]) catch {
        _ => raise LinkErrorDetail("JIT strict mode: memory not found")
      }
      mem.get_limits().1
    } else {
      None
    }
    let manifest = @compiler.build_jit_lookup_manifest_from_declarations(
      module_,
      bytes,
      actual_memory_max~,
      compile_roots=Some(default_compile_roots(module_, entry)),
      force_subtype_indirect_check~,
      enable_cancellation=preload,
      nan_canonicalization=store.nan_canonicalization,
      formbt~,
      closed_table=!preload && use_closed_table(module_, closed_store~),
    ) catch {
      _ => return None
    }
    (module_, evidence, manifest)
  } else {
    let decoded = if evidence.has_lazy_bodies() {
      evidence.snapshot()
    } else {
      module_
    }
    let input = match
      prepare_native_module(
        decoded,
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
      compile_roots=Some(input.compile_roots),
      force_subtype_indirect_check~,
      enable_cancellation=preload,
      nan_canonicalization=store.nan_canonicalization,
      formbt~,
      closed_table=!preload && use_closed_table(input.lowered, closed_store~),
    ) catch {
      _ => return None
    }
    (input.lowered, input.validated, plan.manifest)
  }
  guard @wasmoon_jit.load_jit_cache_for_manifest(
      directory,
      manifest,
      @wasmoon_jit.jit_artifact_compatibility(manifest),
    )
    is Some(loaded) else {
    return None
  }
  match
    bind_native_module_context(
      lowered,
      instance,
      store,
      loaded,
      validated=Some(validated),
    ) {
    Ok(context) => {
      @logger.debug("JIT: cache hit (tiered)")
      Some(context)
    }
    Err(message) => raise LinkErrorDetail(message)
  }
}

///|
async fn compile_eager_preload(
  mod_ : @types.Module,
  prevalidated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  source_module : Bytes?,
  instruction_sources : Array[Array[@types.InstructionSource]],
  formbt : Bool,
  dump_on_trap : Bool,
  skip_lookup~ : Bool = false,
  cache_dir_override~ : String? = None,
  on_cache_hit~ : ((Bool) -> Unit)? = None,
) -> Result[@core_jit.JITModuleContext, String] noraise {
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
    dump_on_trap~,
    formbt~,
    cache_dir=run_cache_directory(
      source_module is Some(_),
      dump_on_trap~,
      cache_dir_override~,
    ),
    actual_memory_max=input.actual_memory_max,
    compile_roots=Some(input.compile_roots),
    force_subtype_indirect_check=Some(true),
    enable_cancellation=true,
    nan_canonicalization=store.nan_canonicalization,
    instance_rewritten=input.instance_rewritten,
    skip_lookup=skip_lookup && !input.instance_rewritten,
    on_debug=if @logger.is_debug_enabled() { Some(@logger.debug) } else { None },
  ) catch {
    err => return Err("JIT strict mode: compilation failed: \{err}")
  }
  if on_cache_hit is Some(notify) {
    notify(result.cache_hit)
  }
  report_cache_write(result.write_result) |> ignore
  bind_native_module_context(
    input.lowered,
    instance,
    store,
    result.loaded,
    validated=Some(input.validated),
    debug_db=result.debug_db,
  )
}

///|
/// Compile and bind a native module before it can be called or exported.
fn compile_native_module_context(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  on_loaded : (Int32) -> Unit,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  features~ : @validator.WasmFeatures = WasmFeatures(),
) -> Result[@core_jit.JITModuleContext, String] {
  let input = match
    prepare_native_module(
      mod_,
      instance,
      store,
      None,
      features,
      source_module,
      compute_mask=true,
    ) {
    Ok(value) => value
    Err(message) => return Err(message)
  }
  let (artifact, _) = @wasmoon_jit.compile_validated_module_to_jit(
    input.validated,
    debug=false,
    dump_on_trap=false,
    actual_memory_max=input.actual_memory_max,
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
    validated=Some(input.validated),
    on_loaded~,
  )
}

///|
fn bind_native_module_context(
  lowered_mod : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  loaded : @wasmoon_jit.LoadedArtifact,
  validated~ : @validator.ValidatedModule? = None,
  debug_db~ : @compiler.JITDebugDB? = None,
  load_error_prefix~ : String = "JIT strict mode: failed to create JIT module",
  on_loaded? : (Int32) -> Unit,
) -> Result[@core_jit.JITModuleContext, String] {
  let readonly_signatures = match validated {
    Some(evidence) =>
      @core_jit.build_validated_readonly_func_signatures(evidence)
    None => @core_jit.build_func_signatures(lowered_mod)
  }
  let name_resolver = match validated {
    Some(evidence) => Some(fn(idx) { evidence.jit_function_name_opt(idx) })
    None => {
      let explicit_names = @compiler.build_explicit_jit_function_names(
        lowered_mod,
      )
      Some(fn(idx) { explicit_names.get(idx) })
    }
  }
  let mask = instance.callable_function_mask()
  let resolve_import = @core_jit.jit_import_resolver(instance, store)
  let jm = @jit.JITModule::load_with_import_resolver(
    loaded,
    readonly_signatures,
    resolve_import,
    start=lowered_mod.start,
    debug_db~,
    name_resolver~,
    callable_mask=if mask.is_empty() { None } else { Some(mask) },
    resource_budget=store.resource_budget,
  ) catch {
    err => return Err("\{load_error_prefix}: \{err}")
  }
  if on_loaded is Some(notify) {
    notify(loaded.verified().metadata.functions.length())
  }
  let (jit_ctx, _) = @core_jit.bind_owned_jit_module_context(
    lowered_mod,
    jm,
    instance,
    store,
    require_fiber_stack=true,
  ) catch {
    error => return Err("JIT instance binding failed: \{Repr(error)}")
  }
  Ok(jit_ctx)
}
