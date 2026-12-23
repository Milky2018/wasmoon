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
using @compiler {
  build_compile_mask,
  build_jit_function_names,
  find_exported_func_idx,
  module_indirect_subtype_check_reason,
  use_closed_table,
}

///|
priv struct PreloadInput {
  name : String
  module_ : @types.Module
  validated : @validator.ValidatedModule
  bytes : Bytes?
  sources : Array[Array[@types.InstructionSource]]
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
pub(all) enum Engine {
  Interp
  Eager
  Nova
  Tiered
}

///|
fn Engine::name(self : Engine) -> String {
  match self {
    Interp => "interp"
    Nova => "nova"
    Tiered => "tiered"
    Eager => "eager"
  }
}

///|
/// Validate all inputs under the same policy before binding the shared Store.
pub async fn run_with_options(
  wasm_path : String,
  options : RunOptions,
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
  let inputs : Array[PreloadInput] = []
  for (name, path) in paths {
    let (module_, bytes, sources) = load_module_with_binary_from_path(
      path,
      collect_sources=use_jit,
    ) catch {
      e => {
        @logger.error("loading preload module '\{name}': \{e}")
        return 1
      }
    }
    if explore_output is Some(file) &&
      @fs.exists(file) &&
      @fs.realpath(file) == @fs.realpath(path) {
      @logger.error("report path is a preloaded module")
      return 1
    }
    let validated = validate_run_input(module_, features) catch {
      e => {
        @logger.error("preload '\{name}' (\{path}): \{e}")
        return 1
      }
    }
    inputs.push({ name, module_, validated, bytes, sources, })
  }
  // Load main module
  let (mod_, wasm_binary, instruction_sources) = load_module_with_binary_from_path(
    wasm_path,
    collect_sources=use_jit,
  ) catch {
    e => {
      @logger.error("loading main module: \{e}")
      return 1
    }
  }
  @logger.debug(
    "Module loaded: \{mod_.codes.length()} functions, \{mod_.imports.length()} imports",
  )
  record_run_phase(run_metrics, "read_and_parse")
  let validated = validate_run_input(mod_, features) catch {
    e => {
      @logger.error("module '\{wasm_path}': \{e}")
      return 1
    }
  }
  record_run_phase(run_metrics, "validate")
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
    inputs.any(input => input.validated.declares_gc_objects())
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
    (imports_wasi(mod_) || inputs.any(input => imports_wasi(input.module_)))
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
  let func_name = invoke.unwrap_or("_start")
  let entry = find_exported_func_idx(mod_, func_name)
  let tiered_caches = if engine is Tiered {
    let has_binary = (entry is Some(_) && wasm_binary is Some(_)) ||
      inputs.any(input => input.bytes is Some(_))
    run_cache_directory(has_binary).map(@wasmoon_jit.TieredCaches::new)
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
    module_ : @types.Module,
    evidence : @validator.ValidatedModule,
    bytes : Bytes?,
    sources : Array[Array[@types.InstructionSource]],
    preload : Bool,
  ) -> @runtime.ModuleInstance raise @runtime.RuntimeError {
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
      let caches = if bytes is Some(_) && (preload || entry is Some(_)) {
        tiered_caches
      } else {
        None
      }
      let cached = if caches is Some(group) {
        bind_cached_jit(
          module_,
          evidence,
          instance,
          store,
          bytes,
          group.directory,
          closed_store=preloads.is_empty(),
          entry=if preload { None } else { entry },
        )
      } else {
        None
      }
      let ctx = if engine is Eager {
        if preload {
          let ctx = match
            compile_eager_preload(
              module_, evidence, instance, store, bytes, sources, formbt, dump_on_trap,
            ) {
            Ok(ctx) => ctx
            Err(message) => raise LinkErrorDetail(message)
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
          let ctx = compile_eager_main(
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
            closed_store=preloads.is_empty(),
            explore=explore_output.map(output => {
              path: wasm_path,
              entry: func_name,
              output,
            }),
          )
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
        @core_jit.bind_nova(
          store,
          evidence,
          instance,
          source_module=bytes,
          instruction_sources=sources,
          budget=if engine is Tiered { Some(32_000_000) } else { None },
        )
      }
      errdefer close_context(ctx)
      if cached is None && caches is Some(group) {
        let tick = @perf.tick_now()
        if ctx.jit_module.open_tiered_cache(group) && debug {
          @logger.debug("Tiered cache lookup: \{@perf.elapsed_us(tick)} us")
        }
      }
      if !preload && engine is Tiered {
        report_run_jit_cache(false, None, cache_hit=cached is Some(_))
      }
      if debug && evidence.start() is Some(index) {
        @logger.debug("Native start: function \{index}")
      }
      ctx.run_start(store, instance, evidence) catch {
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
      contexts.push(ctx)
      instance
    })
  }
  for input in inputs {
    let name = input.name
    let preload_instance = instantiate(
      input.module_,
      input.validated,
      input.bytes,
      input.sources,
      true,
    ) catch {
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
  let instance = instantiate(
    mod_, validated, wasm_binary, instruction_sources, false,
  ) catch {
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
        ctx.call_core_func(store, instance, func_idx, args) catch {
          Exit(status) => return status
          err => {
            match err {
              Trap(_, message) if engine is Eager =>
                report_eager_trap(ctx.jit_module, message, dwarf_builder)
              HostInvocation(error) => @logger.error(error.to_string())
              UncaughtException => @logger.error("JIT Trap: uncaught exception")
              _ => @logger.error(err.to_string())
            }
            return 1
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
) -> String? noraise {
  if has_binary &&
    should_use_run_jit_cache(
      dump_on_trap~,
      perf_metrics_enabled=@perf.enabled(),
    ) &&
    run_jit_cache_location() is Some(location) &&
    ensure_run_jit_cache_dir(location) {
    Some(location.directory)
  } else {
    None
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
  explore~ : RunExploration? = None,
) -> @core_jit.JITModuleContext raise @runtime.RuntimeError {
  @logger.debug("JIT: Compiling module...")
  let input = match
    prepare_native_module(
      mod_,
      instance,
      store,
      Some(validated),
      validated.features(),
      wasm_binary,
      entry~,
    ) {
    Ok(input) => input
    Err(message) => raise LinkErrorDetail(message)
  }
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
      run_cache_directory(wasm_binary is Some(_), dump_on_trap~)
    } else {
      None
    },
    diagnostics=report.map(r => r.observer(None)),
    actual_memory_max=input.actual_memory_max,
    local_compile_mask=input.local_compile_mask,
    instance_rewritten=input.instance_rewritten,
    nan_canonicalization=store.nan_canonicalization,
    formbt~,
    closed_table~,
    instruction_sources~,
    dump_on_trap~,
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
  report_run_jit_cache(
    !result.cache_hit,
    report_cache_write(result.write_result),
  )
  record_run_phase(run_metrics, "cache_write_and_report")
  let jm = @jit.JITModule::load_with_import_resolver(
    loaded,
    @core_jit.build_func_signatures(mod_),
    @core_jit.jit_import_resolver(instance, store),
    start=mod_.start,
    function_names=build_jit_function_names(mod_),
    debug_db~,
    resource_budget=store.resource_budget,
  ) catch {
    err => raise LinkErrorDetail("Failed to load JIT module: \{err}")
  }
  let (context, _) = @core_jit.bind_owned_jit_module_context(
    mod_,
    jm,
    instance,
    store,
    require_fiber_stack=true,
    use_subtype_indirect_check=module_indirect_subtype_check_reason(mod_)
      is Some(_),
  ) catch {
    error =>
      raise LinkErrorDetail("JIT instance binding failed: \{Repr(error)}")
  }
  context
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
