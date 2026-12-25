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
    let input = prepare_native_module(
      decoded,
      instance,
      store,
      evidence,
      source,
      entry~,
    )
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
  let context = bind_loaded_artifact(
    lowered,
    instance,
    store,
    loaded,
    validated=Some(validated),
  )
  @logger.debug("JIT: cache hit (tiered)")
  Some(context)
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
) -> @core_jit.JITModuleContext raise @runtime.RuntimeError {
  let input = prepare_native_module(
    mod_, instance, store, prevalidated, source_module,
  )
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
    err => raise LinkErrorDetail("JIT strict mode: compilation failed: \{err}")
  }
  if on_cache_hit is Some(notify) {
    notify(result.cache_hit)
  }
  report_cache_write(result.write_result) |> ignore
  bind_loaded_artifact(
    input.lowered,
    instance,
    store,
    result.loaded,
    validated=Some(input.validated),
    debug_db=result.debug_db,
  )
}
