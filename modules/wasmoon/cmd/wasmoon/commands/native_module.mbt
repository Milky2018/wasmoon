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
/// Unified Eager compilation/cache-load and binding pipeline for both preloaded
/// modules and the main `wasmoon run` module.
async fn compile_or_load_eager_module(
  mod_ : @types.Module,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  preload~ : Bool,
  entry~ : Int32? = None,
  debug~ : Bool = false,
  dump_on_trap~ : Bool = false,
  source_module~ : Bytes? = None,
  run_metrics~ : RunMetrics? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  formbt~ : Bool = false,
  closed_store~ : Bool = false,
  skip_lookup~ : Bool = false,
  cache_dir_override~ : String? = None,
  on_cache_hit~ : ((Bool) -> Unit)? = None,
  explore~ : RunExploration? = None,
) -> @core_jit.JITModuleContext raise @runtime.RuntimeError {
  if !preload {
    @logger.debug("JIT: Compiling module...")
  }
  let effective_entry = if preload { None } else { entry }
  let input = prepare_native_module(
    mod_,
    instance,
    store,
    validated,
    source_module,
    entry=effective_entry,
  )
  let lowered = input.lowered
  let closed_table = !preload && use_closed_table(lowered, closed_store~)
  let effective_explore = if preload { None } else { explore }
  let report = effective_explore.map(request => {
    @explorer.Report(
      lowered,
      request.path,
      [],
      html=true,
      entry=Some(request.entry),
      formbt~,
      closed_table~,
      memory_max=input.actual_memory_max,
      cancellation=false,
      canonicalize_nans=store.nan_canonicalization,
      sources=instruction_sources,
      running=true,
    )
  })
  async fn write_report(
    artifact : @artifact.Artifact?,
  ) -> Unit raise @runtime.RuntimeError {
    if report is Some(r) && effective_explore is Some(request) {
      for message in r.errors {
        @logger.error(message)
      }
      write_explore_report(
        request.path,
        true,
        r.render(artifact),
        Some(request.output),
      ) catch {
        err => raise LinkErrorDetail("writing report: \{err}")
      }
      if !r.errors.is_empty() {
        raise LinkErrorDetail("compilation report contains errors")
      }
    }
  }
  let compile_error_prefix = if preload {
    "JIT strict mode: compilation failed"
  } else {
    "JIT compilation failed"
  }
  let result = @wasmoon_jit.load_or_compile_validated_jit(
    input.validated,
    source_module~,
    instruction_sources~,
    dump_on_trap~,
    formbt~,
    cache_dir=if effective_explore is None {
      run_cache_directory(
        source_module is Some(_),
        dump_on_trap~,
        cache_dir_override~,
      )
    } else {
      None
    },
    diagnostics=report.map(r => r.observer(None)),
    actual_memory_max=input.actual_memory_max,
    compile_roots=Some(input.compile_roots),
    force_subtype_indirect_check=if preload { Some(true) } else { None },
    enable_cancellation=preload,
    nan_canonicalization=store.nan_canonicalization,
    closed_table~,
    instance_rewritten=input.instance_rewritten,
    skip_lookup=skip_lookup &&
      !input.instance_rewritten &&
      effective_explore is None,
    on_debug=if (!preload && debug) || @logger.is_debug_enabled() {
      Some(@logger.debug)
    } else {
      None
    },
    on_stage=if preload {
      _ => ()
    } else {
      stage => {
        match stage {
          Lookup => record_run_phase(run_metrics, "jit_plan_and_cache_lookup")
          Compile => record_run_phase(run_metrics, "compile")
          Verify => record_run_phase(run_metrics, "artifact_verify")
        }
      }
    },
  ) catch {
    @wasmoon_jit.JITCompileError::_ as err if report is Some(r) => {
      r.failed(err)
      write_report(None)
      raise LinkErrorDetail("\{compile_error_prefix}: \{err}")
    }
    err => raise LinkErrorDetail("\{compile_error_prefix}: \{err}")
  }
  if @perf.enabled() {
    write_compile_metrics(@perf.export_json())
  }
  if report is Some(_) {
    write_report(Some(result.loaded.artifact()))
  }
  if on_cache_hit is Some(notify) {
    notify(result.cache_hit)
  }
  let write_succeeded = report_cache_write(result.write_result)
  if !preload {
    report_run_jit_cache(!result.cache_hit, write_succeeded)
    record_run_phase(run_metrics, "cache_write_and_report")
  }
  bind_loaded_artifact(
    lowered,
    instance,
    store,
    result.loaded,
    validated=Some(input.validated),
    debug_db=result.debug_db,
    load_error_prefix=if preload {
      "JIT strict mode: failed to create JIT module"
    } else {
      "Failed to load JIT module"
    },
  )
}
