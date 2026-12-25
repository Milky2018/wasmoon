///|
/// Get the basename from a file path (last component after /)
fn get_basename(path : String) -> String {
  // Find last '/' character
  let mut last_slash = -1
  for i in 0..<path.length() {
    if path.code_unit_at(i) == '/' {
      last_slash = i
    }
  }
  if last_slash == -1 {
    path
  } else if last_slash == path.length() - 1 {
    // Trailing slash, find previous
    let mut prev_slash = -1
    for i in 0..<last_slash {
      if path.code_unit_at(i) == '/' {
        prev_slash = i
      }
    }
    path[prev_slash + 1:last_slash].to_owned()
  } else {
    path[last_slash + 1:].to_owned()
  }
}

///|
/// Format a Value for output
fn format_value(v : @types.Value) -> String {
  match v {
    I32(n) => n.to_string()
    I64(n) => n.to_string()
    F32(f) => f.to_string()
    F64(d) => d.to_string()
    ContRef(handle) => "contref:\{handle}"
    FuncRef(idx) => "funcref:\{idx}"
    ExternRef(idx) => "externref:\{idx}"
    V128(bytes) => {
      let mut hex = "v128:"
      for i in 0..<bytes.length() {
        hex = hex + @types.to_hex_byte(bytes[i].to_int())
      }
      hex
    }
    Null => "null"
    StructRef(idx) => "struct:\{idx}"
    ArrayRef(idx) => "array:\{idx}"
    I31(n) => "i31:\{n}"
    ExnRef(idx) => "exn:\{idx}"
  }
}

///|
using @compiler {find_exported_func_idx, use_closed_table}

///|
using @core_jit {
  bind_loaded_artifact,
  default_compile_roots,
  prepare_native_module,
}

///|
pub using @core_jit {type Engine}

///|
priv struct LoadedRunModule {
  module_ : @types.Module
  validated : @validator.ValidatedModule
  bytes : Bytes?
  sources : Array[Array[@types.InstructionSource]]
  skeleton : @parser.ModuleSkeleton?
  cached_loaded : @wasmoon_jit.LoadedArtifact?
  cache_probed : Bool
}

///|
priv struct PreloadInput {
  name : String
  loaded : LoadedRunModule
}

///|
priv suberror LoadRunInputError {
  LoadFailed(String)
  ReportPathIsPreload
  ValidateFailed(String)
}

///|
/// Check engine restrictions for every input before a preload start can run.
fn validate_run_input(
  module_ : @types.Module,
  features : @validator.WasmFeatures,
) -> @validator.ValidatedModule raise {
  let validated = validate_module_for_execution(module_, features~)
  if features.stack_switching && features.gc {
    @executor.validate_continuation_gc_storage(module_)
  }
  validated
}

///|
async fn load_run_module_input(
  path : String,
  options : RunOptions,
  preload~ : Bool,
  func_name~ : String,
  closed_store~ : Bool,
  run_metrics~ : RunMetrics?,
  cache_dir_override~ : String? = None,
) -> LoadedRunModule raise LoadRunInputError {
  let {
    engine,
    features,
    nan_canonicalization,
    formbt,
    dump_on_trap,
    explore_output,
    debug,
    ..
  } = options
  let use_jit = !(engine is Interp)
  fn finalize_decoded_module(
    mod_ : @types.Module,
    bytes : Bytes?,
    sources : Array[Array[@types.InstructionSource]],
    cache_probed : Bool,
  ) -> LoadedRunModule raise LoadRunInputError {
    if !preload {
      @logger.debug(
        "Module loaded: \{mod_.codes.length()} functions, \{mod_.imports.length()} imports",
      )
      record_run_phase(run_metrics, "read_and_parse")
    }
    let validated = validate_run_input(mod_, features) catch {
      e => raise ValidateFailed(e.to_string())
    }
    if !preload {
      record_run_phase(run_metrics, "validate")
    }
    {
      module_: mod_,
      validated,
      bytes,
      sources,
      skeleton: None,
      cached_loaded: None,
      cache_probed,
    }
  }
  let raw_input = read_core_input(path) catch { e => raise LoadFailed("\{e}") }
  if preload &&
    explore_output is Some(file) &&
    (@fs.exists(file) catch { _ => false }) &&
    (@fs.realpath(file) catch { _ => file }) ==
    (@fs.realpath(path) catch { _ => path }) {
    raise ReportPathIsPreload
  }
  match raw_input {
    Wat(content) => {
      let mod_ = @core_wat.parse(content) catch {
        e => raise LoadFailed("\{ParseWatError(e.to_string())}")
      }
      finalize_decoded_module(mod_, None, [], false)
    }
    Wasm(bytes) => {
      if !use_jit {
        let mod_ = @parser.parse_module(bytes) catch {
          e => raise LoadFailed("\{ParseModuleError(e.to_string())}")
        }
        return finalize_decoded_module(mod_, Some(bytes), [], false)
      }
      let skeleton = @parser.parse_module_skeleton(bytes) catch {
        e => raise LoadFailed("\{ParseModuleError(e.to_string())}")
      }
      let decl_mod = skeleton.declarations()
      let entry = if preload {
        None
      } else {
        find_exported_func_idx(decl_mod, func_name)
      }
      let wants_complete_image = preload ||
        entry is Some(_) ||
        (engine is Eager && decl_mod.start is Some(_))
      let imports_memory = decl_mod.imports.any(i => i.desc is Memory(_))
      let mut cache_probed = false
      let resolved_cache_dir = match cache_dir_override {
        Some(dir) => Some(dir)
        None => run_jit_cache_location().map(location => location.directory)
      }
      if engine is (Eager | Tiered) &&
        explore_output is None &&
        wants_complete_image &&
        !imports_memory &&
        should_use_run_jit_cache(
          dump_on_trap~,
          perf_metrics_enabled=@perf.enabled(),
        ) &&
        resolved_cache_dir is Some(cache_dir) {
        if !preload {
          record_run_phase(run_metrics, "read_and_parse")
        }
        let actual_memory_max = match decl_mod.memories.get(0) {
          Some(mem) => @types.memory_max_pages32(mem.limits.max)
          None => None
        }
        let compile_roots = default_compile_roots(decl_mod, entry)
        let closed_table = !preload && use_closed_table(decl_mod, closed_store~)
        let cached = @wasmoon_jit.try_load_skeleton_jit_cache(
          skeleton,
          cache_dir,
          features~,
          actual_memory_max~,
          compile_roots=Some(compile_roots),
          force_subtype_indirect_check=if preload { Some(true) } else { None },
          enable_cancellation=preload,
          nan_canonicalization~,
          formbt~,
          closed_table~,
          on_debug=if (!preload && debug) || @logger.is_debug_enabled() {
            Some(@logger.debug)
          } else {
            None
          },
          on_stage=if preload {
            fn(_) { () }
          } else {
            stage => {
              match stage {
                Lookup =>
                  record_run_phase(run_metrics, "jit_plan_and_cache_lookup")
                Compile => record_run_phase(run_metrics, "compile")
                Verify => record_run_phase(run_metrics, "artifact_verify")
              }
            }
          },
        ) catch {
          @validator.ValidationError::_ as err =>
            raise ValidateFailed(
              "\{ValidateModuleError(@options.validation_message(err))}",
            )
          _ => None
        }
        cache_probed = true
        if cached is Some(hit) {
          if features.stack_switching &&
            features.gc &&
            hit.validated.uses_continuation_gc_storage() {
            let full_mod = hit.validated.try_snapshot() catch {
              err =>
                raise ValidateFailed(
                  "\{ValidateModuleError(@options.validation_message(err))}",
                )
            }
            @executor.validate_continuation_gc_storage(full_mod) catch {
              e => raise ValidateFailed(e.to_string())
            }
          }
          if !preload {
            @logger.debug(
              "Module loaded: \{decl_mod.funcs.length()} functions, \{decl_mod.imports.length()} imports (skeleton cache hit)",
            )
            record_run_phase(run_metrics, "validate")
          }
          return {
            module_: decl_mod,
            validated: hit.validated,
            bytes: Some(bytes),
            sources: [],
            skeleton: Some(skeleton),
            cached_loaded: Some(hit.loaded),
            cache_probed: true,
          }
        }
        if !preload {
          record_run_phase(run_metrics, "jit_plan_and_cache_lookup")
        }
      }
      if engine is (Nova | Tiered) && explore_output is None {
        if !preload && !cache_probed {
          record_run_phase(run_metrics, "read_and_parse")
        }
        let validated = @validator.ValidatedModule::from_skeleton(
          skeleton,
          features~,
          with_context=true,
        ) catch {
          Parse(e) => raise LoadFailed("\{ParseModuleError(e.to_string())}")
          Validate(err) =>
            raise ValidateFailed(
              "\{ValidateModuleError(@options.validation_message(err))}",
            )
        }
        if features.stack_switching &&
          features.gc &&
          validated.uses_continuation_gc_storage() {
          raise ValidateFailed(
            @runtime.RuntimeError::UnsupportedGcContinuationStorage.to_string(),
          )
        }
        if !preload {
          @logger.debug(
            "Module loaded: \{decl_mod.funcs.length()} functions, \{decl_mod.imports.length()} imports",
          )
          record_run_phase(run_metrics, "validate")
        }
        return {
          module_: validated.header_snapshot(),
          validated,
          bytes: Some(bytes),
          sources: [],
          skeleton: Some(skeleton),
          cached_loaded: None,
          cache_probed,
        }
      }
      let (full_mod, sources) = skeleton.decode_all_bodies_with_sources() catch {
        e => raise LoadFailed("\{ParseModuleError(e.to_string())}")
      }
      finalize_decoded_module(full_mod, Some(bytes), sources, cache_probed)
    }
  }
}

///|
pub(all) struct RunOptions {
  invoke : String?
  func_args : Array[String]
  wasm_args : Array[String]
  preloads : Array[String]
  dirs : Array[String]
  readonly_dirs : Array[String]
  envs : Array[String]
  wasi_options : Array[String]
  debug : Bool
  dump_on_trap : Bool
  engine : Engine
  enable_dwarf : Bool
  explore_output : String?
  features : @validator.WasmFeatures
  nan_canonicalization : Bool
  formbt : Bool
}

///|
/// Validate all inputs under the same policy before binding the shared Store.
pub async fn run_with_options(
  wasm_path : String,
  options : RunOptions,
) -> Int32 {
  run_with_options_in_cache(wasm_path, options)
}

///|
async fn run_with_options_in_cache(
  wasm_path : String,
  options : RunOptions,
  cache_dir_override~ : String? = None,
  on_cache_hit~ : ((Bool, Bool) -> Unit)? = None,
) -> Int32 {
  let {
    invoke,
    func_args,
    wasm_args,
    preloads,
    dirs,
    readonly_dirs,
    envs,
    wasi_options,
    debug,
    dump_on_trap,
    engine,
    enable_dwarf,
    explore_output,
    features,
    nan_canonicalization,
    formbt,
  } = options
  let run_metrics = begin_run_metrics()
  defer @async.protect_from_cancel(() => finish_run_metrics(run_metrics))
  if debug {
    @logger.enable_debug()
  }
  @logger.debug("Loading module: \{wasm_path}")
  let use_jit = !(engine is Interp)
  let use_nova = engine is (Nova | Tiered)
  @logger.debug("Engine: \{engine.name()}")
  let wasi = @options.parse_wasi(
    wasi_options,
    grants=!dirs.is_empty() || !readonly_dirs.is_empty() || !envs.is_empty(),
  ) catch {
    OptionError(message) => {
      @logger.error(message)
      return 2
    }
  }
  let mappings = []
  for (entries, read_only) in [(dirs, false), (readonly_dirs, true)] {
    for dir in entries {
      guard @options.parse_dir_mapping(dir) is Some((host, guest)) else {
        let flag = if read_only { "--dir-ro" } else { "--dir" }
        @logger.error(
          "invalid \{flag} format '\{dir}', expected HOST_DIR or HOST_DIR::GUEST_DIR",
        )
        return 2
      }
      mappings.push((host, guest, read_only))
    }
  }
  let variables = []
  let explicit_keys : Map[String, Bool] = Map([])
  for entry in envs {
    guard @options.split_assignment(entry) is Some((name, value)) else {
      @logger.error("invalid --env format '\{entry}', expected NAME=VALUE")
      return 2
    }
    variables.push((name, value))
    explicit_keys[name] = true
  }
  let paths = []
  for preload in preloads {
    guard @options.split_assignment(preload) is Some((name, path)) &&
      !path.is_empty() else {
      @logger.error("invalid preload format '\{preload}', expected NAME=PATH")
      return 2
    }
    paths.push((name, path))
  }
  let func_name = invoke.unwrap_or("_start")
  let closed_store = preloads.is_empty()
  let inputs : Array[PreloadInput] = []
  for (name, path) in paths {
    let loaded = load_run_module_input(
      path,
      options,
      preload=true,
      func_name~,
      closed_store~,
      run_metrics~,
      cache_dir_override~,
    ) catch {
      LoadFailed(e) => {
        @logger.error("loading preload module '\{name}': \{e}")
        return 1
      }
      ReportPathIsPreload => {
        @logger.error("report path is a preloaded module")
        return 1
      }
      ValidateFailed(e) => {
        @logger.error("preload '\{name}' (\{path}): \{e}")
        return 1
      }
    }
    inputs.push({ name, loaded, })
  }
  // Load main module
  let main_input = load_run_module_input(
    wasm_path,
    options,
    preload=false,
    func_name~,
    closed_store~,
    run_metrics~,
    cache_dir_override~,
  ) catch {
    LoadFailed(e) => {
      @logger.error("loading main module: \{e}")
      return 1
    }
    ReportPathIsPreload => return 1
    ValidateFailed(e) => {
      @logger.error("module '\{wasm_path}': \{e}")
      return 1
    }
  }
  let mod_ = main_input.module_
  let wasm_binary = main_input.bytes
  let validated = main_input.validated
  // Create linker for module linking
  let linker = @runtime.Linker::with_store(Store(nan_canonicalization~)) catch {
    error => {
      @logger.error("Failed to initialize runtime: \{error}")
      return 1
    }
  }
  defer linker.close()
  // Choose the shared representation before any initializer can allocate.
  let needs_heap = validated.declares_gc_objects() ||
    inputs.any(input => input.loaded.validated.declares_gc_objects())
  if use_jit && needs_heap {
    linker.get_store().enable_c_heap() catch {
      error => {
        @logger.error("Failed to initialize native GC heap: \{error}")
        return 1
      }
    }
  }

  let store = linker.get_store()
  let needs_wasi = wasi.cli &&
    (
      imports_wasi(mod_) ||
      inputs.any(input => imports_wasi(input.loaded.module_))
    )
  if run_metrics is Some(metrics) {
    metrics.native_heap = store.native_heap() is Some(_)
    metrics.wasi = needs_wasi
  }
  let exclusive_input = needs_wasi &&
    wasi.stdin &&
    @host_io.claim_exclusive_input(0) == 0
  defer (if exclusive_input { @host_io.release_exclusive_input(0) })
  let wasi_ctx = if needs_wasi {
    // Build WASI context with directory mappings and environment variables
    let wasi_builder = @wasi.WasiContextBuilder()
    // argv[0] is the basename of the wasm file (like wasmtime), followed by wasm_args
    let program_name = get_basename(wasm_path)
    let wasi_args = [program_name] + wasm_args
    wasi_builder.args(wasi_args) |> ignore
    for (host, guest, read_only) in mappings {
      if read_only {
        wasi_builder.preopen_dir_readonly(host, guest) |> ignore
      } else {
        wasi_builder.preopen_dir(host, guest) |> ignore
      }
    }
    for (name, value) in variables {
      wasi_builder.env(name, value) |> ignore
    }
    // Handle inherit-env option
    if wasi.inherit_env {
      @logger.debug("Inheriting host environment variables")
      let host_envs = @env.get_env_vars()
      let mut inherited_count = 0
      for key, value in host_envs {
        // Keep explicit --env values authoritative when keys overlap.
        if !explicit_keys.contains(key) {
          wasi_builder.env(key, value) |> ignore
          inherited_count = inherited_count + 1
        }
      }
      @logger.debug("Inherited \{inherited_count} host environment variables")
    }
    // Handle inherit-stdin/stdout/stderr options
    if wasi.stdin {
      @logger.debug("Inheriting stdin from host")
      wasi_builder.inherit_stdin() |> ignore
    }
    if wasi.stdout {
      @logger.debug("Inheriting stdout from host")
      wasi_builder.inherit_stdout() |> ignore
    } else {
      wasi_builder.stdout(_ => ()) |> ignore
    }
    if wasi.stderr {
      @logger.debug("Inheriting stderr from host")
      wasi_builder.inherit_stderr() |> ignore
    } else {
      wasi_builder.stderr(_ => ()) |> ignore
    }
    let wasi_ctx = wasi_builder.build()

    // Register WASI functions
    @wasi.register_wasi(linker, wasi_ctx) catch {
      error => {
        @logger.error("Failed to register WASI imports: \{error}")
        return 1
      }
    }
    Some(wasi_ctx)
  } else {
    None
  }
  let mut dwarf_builder : @wasmoon_jit.DWARFBuilder? = None
  let contexts : Array[@core_jit.JITModuleContext] = []
  let contexts_by_instance : Map[Int32, @core_jit.JITModuleContext] = Map([])
  let entry = find_exported_func_idx(mod_, func_name)
  let tiered_caches = if engine is Tiered {
    let has_binary = (entry is Some(_) && wasm_binary is Some(_)) ||
      inputs.any(input => input.loaded.bytes is Some(_))
    run_cache_directory(has_binary, cache_dir_override~).map(
      @wasmoon_jit.TieredCaches::new,
    )
  } else {
    None
  }
  defer @async.protect_from_cancel(() => {
    guard tiered_caches is Some(caches) else { return }
    for cache in caches.values() {
      let tick = @perf.tick_now()
      if report_cache_write(cache.flush()) is Some(true) && debug {
        @logger.debug("Tiered cache write: \{@perf.elapsed_us(tick)} us")
      }
    }
  })
  let stats = @jit.NovaStats::new()
  fn close_context(ctx : @core_jit.JITModuleContext) -> Unit {
    if debug && use_nova {
      stats.add_module(ctx.jit_module)
    }
    ctx.close()
  }
  defer {
    for i in 0..<contexts.length() {
      close_context(contexts[contexts.length() - 1 - i])
    }
    if stats.baseline > 0 || stats.experimental > 0 || stats.cached > 0 {
      @logger.debug(
        "Nova: \{stats.baseline} baseline, \{stats.promoted} promoted, \{stats.experimental} experimental, \{stats.osr} OSR, \{stats.cached} cached",
      )
    }
  }
  async fn instantiate(
    loaded_input : LoadedRunModule,
    preload : Bool,
  ) -> @runtime.ModuleInstance raise @runtime.RuntimeError {
    let mut module_ = loaded_input.module_
    let mut evidence = loaded_input.validated
    let bytes = loaded_input.bytes
    let mut sources = loaded_input.sources
    let mut cached_artifact = loaded_input.cached_loaded
    let mut cache_probed = loaded_input.cache_probed
    let imports = linker.build_imports()
    guard use_jit else {
      return @executor.instantiate_validated_module_with_imports(
        store, evidence, imports,
      )
    }
    store.with_async_instantiation(async fn() raise @runtime.RuntimeError {
      let instance = @executor.instantiate_validated_module_with_imports_unstarted(
        store, evidence, imports,
      )
      if @core_jit.has_aliased_mutable_globals_or_tags(module_, instance) {
        if (cached_artifact is Some(_) || evidence.has_lazy_bodies()) &&
          loaded_input.skeleton is Some(skeleton) {
          let (full_mod, full_sources) = skeleton.decode_all_bodies_with_sources() catch {
            err => raise InvalidModule(err.to_string())
          }
          let full_validated = validate_run_input(full_mod, features) catch {
            err => raise InvalidModule(err.to_string())
          }
          module_ = full_mod
          evidence = full_validated
          sources = full_sources
        }
        cached_artifact = None
        cache_probed = false
      }
      let caches = if bytes is Some(_) && (preload || entry is Some(_)) {
        tiered_caches
      } else {
        None
      }
      let cached = if engine is Tiered && cached_artifact is Some(loaded) {
        let context = bind_loaded_artifact(
          module_,
          instance,
          store,
          loaded,
          validated=Some(evidence),
        )
        @logger.debug("JIT: cache hit (tiered)")
        Some(context)
      } else if !cache_probed && caches is Some(group) {
        bind_cached_jit(
          module_,
          evidence,
          instance,
          store,
          bytes,
          group.directory,
          closed_store~,
          entry=if preload { None } else { entry },
          formbt~,
        )
      } else {
        None
      }
      let ctx = if engine is Eager {
        if preload {
          let ctx = match cached_artifact {
            Some(loaded) => {
              if on_cache_hit is Some(notify) {
                notify(true, true)
              }
              bind_loaded_artifact(
                module_,
                instance,
                store,
                loaded,
                validated=Some(evidence),
              )
            }
            None =>
              compile_eager_preload(
                module_,
                evidence,
                instance,
                store,
                bytes,
                sources,
                formbt,
                dump_on_trap,
                skip_lookup=cache_probed,
                cache_dir_override~,
                on_cache_hit=on_cache_hit.map(notify => hit => notify(true, hit)),
              )
          }
          if @perf.enabled() {
            write_compile_metrics(@perf.export_json())
          }
          ctx
        } else {
          if entry is None && evidence.start() is None {
            return instance
          }
          if !check_jit_import_support(module_, instance, store) {
            raise LinkErrorDetail(
              "Eager mode does not support these imports. Please re-run with --engine interp.",
            )
          }
          let ctx = match cached_artifact {
            Some(loaded) => {
              if on_cache_hit is Some(notify) {
                notify(false, true)
              }
              report_run_jit_cache(false, None)
              record_run_phase(run_metrics, "cache_write_and_report")
              bind_loaded_artifact(
                module_,
                instance,
                store,
                loaded,
                validated=Some(evidence),
                load_error_prefix="Failed to load JIT module",
              )
            }
            None =>
              compile_eager_main(
                module_,
                evidence,
                instance,
                store,
                entry,
                debug~,
                dump_on_trap~,
                bytes,
                run_metrics,
                sources,
                formbt~,
                closed_store~,
                skip_lookup=cache_probed,
                cache_dir_override~,
                on_cache_hit=on_cache_hit.map(notify => {
                  hit => notify(false, hit)
                }),
                explore=explore_output.map(output => {
                  path: wasm_path,
                  entry: func_name,
                  output,
                }),
              )
          }
          errdefer close_context(ctx)
          if enable_dwarf {
            dwarf_builder = Some(
              ctx.jit_module.register_dwarf(verbose=@logger.is_debug_enabled()) catch {
                error =>
                  raise LinkErrorDetail(
                    "Failed to register JIT debug metadata: \{error}",
                  )
              },
            )
          }
          record_run_phase(run_metrics, "jit_load_and_prepare")
          ctx
        }
      } else if cached is Some(ctx) {
        ctx
      } else {
        @core_jit.bind_engine(
          store,
          evidence,
          instance,
          engine~,
          tier_budget=@core_jit.DEFAULT_TIERED_BUDGET,
          source_module=bytes,
          instruction_sources=sources,
          formbt=engine is Tiered && formbt,
          closed_store=!preload && closed_store,
        ).unwrap()
      }
      errdefer close_context(ctx)
      if cached is None && caches is Some(group) {
        let tick = @perf.tick_now()
        if ctx.jit_module.open_tiered_cache(group) && debug {
          @logger.debug("Tiered cache lookup: \{@perf.elapsed_us(tick)} us")
        }
      }
      if engine is Tiered {
        if on_cache_hit is Some(notify) {
          notify(preload, cached is Some(_))
        }
        if !preload {
          report_run_jit_cache(false, None, cache_hit=cached is Some(_))
        }
      }
      if debug && evidence.start() is Some(index) {
        @logger.debug("Native start: function \{index}")
      }
      ctx.run_start(store, instance, evidence, lookup_owner=owner => {
        contexts_by_instance.get(owner.store_index())
      }) catch {
        error if engine is Eager &&
          ctx.jit_module.get_last_trap_report() is Some(_) => {
          report_eager_trap(
            ctx.jit_module,
            error.to_string(),
            if preload {
              None
            } else {
              dwarf_builder
            },
          )
          raise error
        }
        error => raise error
      }
      contexts_by_instance.set(instance.store_index(), ctx)
      contexts.push(ctx)
      instance
    })
  }
  for input in inputs {
    let name = input.name
    let preload_instance = instantiate(input.loaded, true) catch {
      HostExit(code) => return code
      e => {
        @logger.error("instantiating preload module '\{name}': \{e}")
        explain_disabled_wasi(e, wasi.cli)
        return 1
      }
    }
    linker.register(name, preload_instance) catch {
      error => {
        @logger.error("Failed to register preloaded module: \{error}")
        return 1
      }
    }
  }
  record_run_phase(run_metrics, "host_setup_and_preloads")
  let instance = instantiate(main_input, false) catch {
    HostExit(code) => return code
    e => {
      @logger.error("instantiating module: \{e}")
      explain_disabled_wasi(e, wasi.cli)
      return 1
    }
  }
  if wasi_ctx is Some(ctx) && ctx.exit_code is Some(status) {
    return status
  }
  record_run_phase(run_metrics, "instantiate_including_start")
  @logger.debug("Module instantiated successfully")
  @logger.debug("Calling function: \{func_name}")
  // Find the function type to parse arguments correctly
  if entry is Some(func_idx) {
    let ft = instance.validated_func_type_at(
      instance.func_type_indices[func_idx],
    )
    // Parse arguments according to function type
    let args = parse_func_args(ft.params, func_args) catch {
      e => {
        @logger.error("parsing arguments: \{e}")
        return 1
      }
    }
    let results = match engine {
      Nova | Tiered | Eager => {
        let ctx = contexts[contexts.length() - 1]
        defer record_run_phase(run_metrics, "invoke_including_hostcalls")
        let resolved = @core_jit.resolve_core_call(
          store,
          instance,
          Some(ctx),
          func_idx,
          lookup_owner=owner => contexts_by_instance.get(owner.store_index()),
        ) catch {
          error => {
            @logger.error(error.to_string())
            return 1
          }
        }
        match resolved {
          Native(target_instance, target_ctx, target_idx) =>
            target_ctx.call_core_func(store, target_instance, target_idx, args) catch {
              Exit(status) => return status
              err => {
                match err {
                  Trap(_, message) if engine is Eager =>
                    report_eager_trap(
                      target_ctx.jit_module,
                      message,
                      dwarf_builder,
                    )
                  HostInvocation(error) => @logger.error(error.to_string())
                  UncaughtException =>
                    @logger.error("JIT Trap: uncaught exception")
                  _ => @logger.error(err.to_string())
                }
                return 1
              }
            }
          Host(target_instance, target_idx) => {
            let values = @executor.call_func_by_index(
              store, target_instance, target_idx, args,
            ) catch {
              HostExit(code) => return code
              e => {
                @logger.error("\{e}")
                return 1
              }
            }
            if wasi_ctx is Some(ctx) && ctx.exit_code is Some(status) {
              return status
            }
            values
          }
        }
      }
      Interp => {
        let results = @executor.call_exported_func(
          store, instance, func_name, args,
        ) catch {
          HostExit(code) => return code
          e => {
            @logger.error("\{e}")
            return 1
          }
        }
        if wasi_ctx is Some(ctx) && ctx.exit_code is Some(status) {
          return status
        }
        results
      }
    }
    if !results.is_empty() {
      println(results.map(format_value).join(" "))
    }
  } else if invoke is Some(name) {
    @logger.error("function '\{name}' not found")
    return 1
  }
  0
}

///|
fn explain_disabled_wasi(error : @runtime.RuntimeError, enabled : Bool) -> Unit {
  if !enabled && error is UnknownImport("wasi_snapshot_preview1", _) {
    @logger.plain_error(
      "help: enable the Preview 1 host with -S cli=y or supply the import with --preload",
    )
  }
}

///|
fn imports_wasi(module_ : @types.Module) -> Bool {
  module_.imports.any(i => i.mod_name == "wasi_snapshot_preview1")
}

///|
priv struct RunJitCacheLocation {
  directory : String
  parent : String?
}

///|
fn resolve_run_jit_cache_location(
  os : @artifact.OperatingSystemAbi?,
  env : Map[String, String],
) -> RunJitCacheLocation? {
  match env.get("WASMOON_JIT_CACHE_DIR") {
    Some(directory) if directory.length() > 0 =>
      return Some({ directory, parent: None, })
    _ => ()
  }
  match os {
    Some(MacOS) =>
      match env.get("HOME") {
        Some(home) if home.length() > 0 =>
          Some({
            directory: "\{home}/Library/Caches/wasmoon",
            parent: Some("\{home}/Library/Caches"),
          })
        _ => None
      }
    Some(LinuxGnu | LinuxMusl) =>
      match env.get("XDG_CACHE_HOME") {
        Some(base) if base.length() > 0 =>
          Some({ directory: "\{base}/wasmoon", parent: Some(base), })
        _ =>
          match env.get("HOME") {
            Some(home) if home.length() > 0 =>
              Some({
                directory: "\{home}/.cache/wasmoon",
                parent: Some("\{home}/.cache"),
              })
            _ => None
          }
      }
    Some(WindowsMsvc) =>
      match env.get("LOCALAPPDATA") {
        Some(base) if base.length() > 0 =>
          Some({
            directory: "\{base}/wasmoon/cache",
            parent: Some("\{base}/wasmoon"),
          })
        _ => None
      }
    None => None
  }
}

///|
fn run_jit_cache_location() -> RunJitCacheLocation? {
  let os = Some(@wasmoon_jit.host_operating_system_abi()) catch { _ => None }
  resolve_run_jit_cache_location(os, @env.get_env_vars())
}

///|
async fn ensure_run_jit_cache_dir(
  location : RunJitCacheLocation,
) -> Bool noraise {
  @wasmoon_jit.ensure_jit_cache_dir(location.directory, parent=location.parent)
}

///|
// Opt-in evidence for benchmarks, independent of cache filesystem changes.
async fn report_run_jit_cache(
  fresh : Bool,
  write_succeeded : Bool?,
  cache_hit~ : Bool = !fresh,
) -> Unit noraise {
  guard @env.get_env_var("WASMOON_JIT_CACHE_REPORT") is Some(path) else {
    return
  }
  let report : Json = {
    "schema_version": 1,
    "freshly_compiled": fresh,
    "cache_hit": cache_hit,
    "cache_write_succeeded": match write_succeeded {
      Some(value) => Json(value)
      None => null
    },
  }
  @fs.write_text(path, report.stringify()) catch {
    message => @logger.warn("Failed to write JIT cache report: \{message}")
  }
}

///|
fn should_use_run_jit_cache(
  dump_on_trap~ : Bool,
  perf_metrics_enabled~ : Bool,
) -> Bool {
  !dump_on_trap && !perf_metrics_enabled
}

///|
async fn run_cache_directory(
  has_binary : Bool,
  dump_on_trap~ : Bool = false,
  cache_dir_override~ : String? = None,
) -> String? noraise {
  if !has_binary ||
    !should_use_run_jit_cache(
      dump_on_trap~,
      perf_metrics_enabled=@perf.enabled(),
    ) {
    return None
  }
  match cache_dir_override {
    Some(dir) =>
      if @wasmoon_jit.ensure_jit_cache_dir(dir) {
        Some(dir)
      } else {
        None
      }
    None =>
      if run_jit_cache_location() is Some(location) &&
        ensure_run_jit_cache_dir(location) {
        Some(location.directory)
      } else {
        None
      }
  }
}

///|
fn report_cache_write(result : Result[Unit, String]?) -> Bool? {
  result.map(write => {
    match write {
      Ok(_) => true
      Err(message) => {
        @logger.warn("Failed to write JIT cache: \{message}")
        false
      }
    }
  })
}

///|
priv struct RunExploration {
  path : String
  entry : String
  output : String
}

///|
/// Bind the main module before its start function can execute.
async fn compile_eager_main(
  mod_ : @types.Module,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  entry : Int32?,
  debug~ : Bool,
  dump_on_trap~ : Bool,
  wasm_binary : Bytes?,
  run_metrics : RunMetrics?,
  instruction_sources : Array[Array[@types.InstructionSource]],
  formbt~ : Bool = false,
  closed_store~ : Bool = false,
  skip_lookup~ : Bool = false,
  cache_dir_override~ : String? = None,
  on_cache_hit~ : ((Bool) -> Unit)? = None,
  explore~ : RunExploration? = None,
) -> @core_jit.JITModuleContext raise @runtime.RuntimeError {
  @logger.debug("JIT: Compiling module...")
  let input = prepare_native_module(
    mod_,
    instance,
    store,
    validated,
    wasm_binary,
    entry~,
  )
  let mod_ = input.lowered
  let closed_table = use_closed_table(mod_, closed_store~)
  let report = explore.map(request => {
    @explorer.Report(
      mod_,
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
    if report is Some(r) && explore is Some(request) {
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
  let result = @wasmoon_jit.load_or_compile_validated_jit(
    input.validated,
    source_module=wasm_binary,
    cache_dir=if explore is None {
      run_cache_directory(
        wasm_binary is Some(_),
        dump_on_trap~,
        cache_dir_override~,
      )
    } else {
      None
    },
    diagnostics=report.map(r => r.observer(None)),
    actual_memory_max=input.actual_memory_max,
    compile_roots=Some(input.compile_roots),
    instance_rewritten=input.instance_rewritten,
    nan_canonicalization=store.nan_canonicalization,
    formbt~,
    closed_table~,
    instruction_sources~,
    dump_on_trap~,
    skip_lookup=skip_lookup && !input.instance_rewritten && explore is None,
    on_debug=if debug || @logger.is_debug_enabled() {
      Some(@logger.debug)
    } else {
      None
    },
    on_stage=stage => {
      match stage {
        Lookup => record_run_phase(run_metrics, "jit_plan_and_cache_lookup")
        Compile => record_run_phase(run_metrics, "compile")
        Verify => record_run_phase(run_metrics, "artifact_verify")
      }
    },
  ) catch {
    @wasmoon_jit.JITCompileError::_ as err if report is Some(r) => {
      r.failed(err)
      write_report(None)
      raise LinkErrorDetail("JIT compilation failed: \{err}")
    }
    err => raise LinkErrorDetail("JIT compilation failed: \{err}")
  }
  if @perf.enabled() {
    write_compile_metrics(@perf.export_json())
  }
  let loaded = result.loaded
  let debug_db = result.debug_db
  if report is Some(_) {
    write_report(Some(loaded.artifact()))
  }
  if on_cache_hit is Some(notify) {
    notify(result.cache_hit)
  }
  report_run_jit_cache(
    !result.cache_hit,
    report_cache_write(result.write_result),
  )
  record_run_phase(run_metrics, "cache_write_and_report")
  bind_loaded_artifact(
    mod_,
    instance,
    store,
    loaded,
    validated=Some(input.validated),
    debug_db~,
    load_error_prefix="Failed to load JIT module",
  )
}

///|
async fn report_eager_trap(
  jm : @jit.JITModule,
  message : String,
  dwarf_builder : @wasmoon_jit.DWARFBuilder?,
) -> Unit noraise {
  let msg = if jm.get_last_trap_report() is Some(report) &&
    report.dump is Some(dump) {
    try @fs.write_text(dump.filename, dump.contents) catch {
      _ => message
    } noraise {
      _ => "\{message} (dump=\{dump.filename})"
    }
  } else {
    message
  }
  @logger.error("JIT Trap: \{msg}")
  if dwarf_builder is Some(dwarf) {
    let frames = dwarf.capture_backtrace()
    if frames.length() > 0 {
      @logger.error("Backtrace:")
      for line in dwarf.format_backtrace(frames).split("\n") {
        if line.length() > 0 {
          println(line)
        }
      }
    }
  }
}

///|
/// Parse function arguments according to parameter types
fn parse_func_args(
  params : ArrayView[@types.ValueType],
  args : Array[String],
) -> Array[@types.Value] raise CliError {
  if args.length() != params.length() {
    raise FuncArgNumError(params.length(), args.length())
  }
  let result : Array[@types.Value] = []
  for i, param in params {
    let arg = args[i]
    let value = match param {
      I32 => {
        let n = @string.parse_int(arg) catch {
          _ => {
            // Try parsing as unsigned
            let u = @string.parse_uint(arg) catch {
              _ => raise ArgTypeError(I32, arg)
            }
            u.reinterpret_as_int()
          }
        }
        @types.Value::I32(n)
      }
      I64 => {
        let n = @string.parse_int64(arg) catch {
          _ => {
            let u = @string.parse_uint64(arg) catch {
              _ => raise ArgTypeError(I64, arg)
            }
            u.reinterpret_as_int64()
          }
        }
        I64(n)
      }
      F32 => {
        let n = @string.parse_double(arg) catch {
          _ => raise ArgTypeError(F32, arg)
        }
        F32(Float::from_double(n))
      }
      F64 => {
        let n = @string.parse_double(arg) catch {
          _ => raise ArgTypeError(F64, arg)
        }
        F64(n)
      }
      t => raise UnsupportedArgTypeError(t, arg)
    }
    result.push(value)
  }
  result
}

///|
/// Check if all imports are supported by JIT trampolines
fn unsupported_jit_imports(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> Array[String] {
  let unsupported : Array[String] = []
  let mut func_imp_idx = 0
  for imp in mod_.imports {
    if imp.desc is Func(_) {
      let func_addr = if func_imp_idx < instance.func_addrs.length() {
        instance.func_addrs[func_imp_idx]
      } else {
        -1
      }
      let supported = if func_addr < 0 {
        false
      } else {
        match store.get_func_inst_opt(func_addr) {
          Some(HostFunc(_) | ThrowingHostFunc(_)) => true
          Some(WasmFunc(_)) =>
            store.lookup_jit_funcref_ptr(func_addr) is Some(_)
          Some(AsyncHostFunc(_)) | None => false
        }
      }
      if !supported {
        unsupported.push("\{imp.mod_name}.\{imp.name}")
      }
      func_imp_idx = func_imp_idx + 1
    }
  }
  unsupported
}

///|
fn check_jit_import_support(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> Bool {
  let unsupported = unsupported_jit_imports(mod_, instance, store)
  if unsupported.length() > 0 {
    let joined = unsupported.join(", ")
    @logger.debug("JIT: unsupported imports: \{joined}")
    false
  } else {
    true
  }
}
