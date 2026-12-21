///|
priv suberror CommandFailure {
  CommandFailure(Int32)
}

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
pub using @wasmoon_jit {
  type CompileStage,
  type CompileProgress,
  type JITCompileError,
  type ValidatedJITInput,
  compile_module,
  compile_module_to_jit,
  verify_compiled_jit_artifact,
  build_jit_function_names,
}

///|
using @wasmoon_jit {module_indirect_subtype_check_reason}

///|
using @compiler {build_compile_mask, use_closed_table, find_exported_func_idx}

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
  use_jit : Bool
  opt_level : Int32
  enable_dwarf : Bool
  explore_output : String?
  features : @validator.WasmFeatures
  nan_canonicalization : Bool
  formbt : Bool
}

///|
/// Compatibility entry point for callers using the original command arguments.
pub async fn run_wasm(
  wasm_path : String,
  invoke : String?,
  func_args : Array[String],
  wasm_args : Array[String],
  preloads : Array[String],
  dirs : Array[String],
  envs : Array[String],
  wasi_options : Array[String],
  debug~ : Bool,
  dump_on_trap~ : Bool,
  use_jit~ : Bool,
  opt_level : Int32,
  enable_dwarf : Bool,
  readonly_dirs~ : Array[String] = [],
  explore_output~ : String? = None,
  formbt~ : Bool = false,
) -> Int32 {
  run_with_options(wasm_path, {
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
    use_jit,
    opt_level,
    enable_dwarf,
    explore_output,
    features: WasmFeatures(),
    nan_canonicalization: false,
    formbt,
  })
}

///|
pub(all) enum NovaMode {
  Baseline
  Tiered
}

///|
/// Validate all inputs under the same policy before binding the shared Store.
pub async fn run_with_options(
  wasm_path : String,
  options : RunOptions,
  nova~ : NovaMode? = None,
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
    use_jit,
    opt_level,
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
  let jit_status = if use_jit { "enabled" } else { "disabled" }
  @logger.debug("JIT: \{jit_status}")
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
      guard parse_dir_mapping(dir) is Some((host, guest)) else {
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
    guard split_assignment(entry) is Some((name, value)) else {
      @logger.error("invalid --env format '\{entry}', expected NAME=VALUE")
      return 2
    }
    variables.push((name, value))
    explicit_keys[name] = true
  }
  let paths = []
  for preload in preloads {
    guard split_assignment(preload) is Some((name, path)) && !path.is_empty() else {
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
  let preload_contexts : Array[@core_jit.JITModuleContext] = []
  let tiered_caches : Map[String, @wasmoon_jit.TieredCache] = Map([])
  defer @async.protect_from_cancel(() => {
    for cache in tiered_caches.values() {
      let tick = @perf.tick_now()
      if report_cache_write(cache.flush()) is Some(true) && debug {
        @logger.debug("Tiered cache write: \{@perf.elapsed_us(tick)} us")
      }
    }
  })
  let mut baseline = 0
  let mut optimized = 0
  let mut experimental = 0
  let mut osr = 0
  let mut cached_bodies = 0
  fn close_context(ctx : @core_jit.JITModuleContext) -> Unit {
    if debug && nova is Some(_) {
      let (compiled, promoted) = ctx.jit_module.nova_counts()
      baseline += compiled
      optimized += promoted
      experimental += ctx.jit_module.nova_experimental_count()
      osr += ctx.jit_module.nova_osr_count()
      cached_bodies += ctx.jit_module.nova_cached_count()
    }
    ctx.close()
  }
  defer {
    for i in 0..<preload_contexts.length() {
      close_context(preload_contexts[preload_contexts.length() - 1 - i])
    }
    if baseline > 0 || experimental > 0 || cached_bodies > 0 {
      @logger.debug(
        "Nova: \{baseline} baseline, \{optimized} promoted, \{experimental} experimental, \{osr} OSR, \{cached_bodies} cached",
      )
    }
  }
  let func_name = invoke.unwrap_or("_start")
  let entry = find_exported_func_idx(mod_, func_name)
  async fn instantiate(
    module_ : @types.Module,
    evidence : @validator.ValidatedModule,
    bytes : Bytes?,
    sources : Array[Array[@types.InstructionSource]],
    preload : Bool,
  ) -> @runtime.ModuleInstance raise @runtime.RuntimeError {
    let imports = linker.build_imports()
    guard nova is Some(mode) else {
      return @executor.instantiate_validated_module_with_imports(
        store, evidence, imports,
      )
    }
    store.with_async_instantiation(async fn() raise @runtime.RuntimeError {
      let instance = @executor.instantiate_validated_module_with_imports_unstarted(
        store, evidence, imports,
      )
      let cache_dir = if mode is Tiered &&
        options.explore_output is None &&
        (preload || entry is Some(_)) {
        run_cache_directory(bytes, options.dump_on_trap)
      } else {
        None
      }
      let cached = if cache_dir is Some(directory) {
        bind_cached_jit(
          module_,
          evidence,
          instance,
          store,
          bytes,
          options,
          directory,
          entry=if preload { None } else { entry },
        )
      } else {
        None
      }
      let ctx = if cached is Some(ctx) {
        ctx
      } else {
        @core_jit.bind_nova(
          store,
          evidence,
          instance,
          source_module=bytes,
          instruction_sources=sources,
          budget=if mode is Tiered { Some(32_000_000) } else { None },
        )
      }
      errdefer close_context(ctx)
      if cached is None && cache_dir is Some(directory) {
        let tick = @perf.tick_now()
        if ctx.jit_module.open_tiered_cache(directory, tiered_caches) && debug {
          @logger.debug("Tiered cache lookup: \{@perf.elapsed_us(tick)} us")
        }
      }
      if !preload && mode is Tiered {
        report_run_jit_cache(false, None, cache_hit=cached is Some(_))
      }
      ctx.run_start(store, instance, evidence)
      preload_contexts.push(ctx)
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
    if use_jit && nova is None {
      match
        compile_preload(
          input.module_,
          input.validated,
          preload_instance,
          store,
          opt_level,
          input.bytes,
          input.sources,
          formbt,
          dump_on_trap,
        ) {
        Ok(context) => {
          preload_contexts.push(context)
          if @perf.enabled() {
            write_compile_metrics(@perf.export_json())
          }
        }
        Err(message) => {
          @logger.error("Compiling preload module '\{name}': \{message}")
          return 1
        }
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
    // Call the function
    if nova is Some(_) {
      let ctx = preload_contexts[preload_contexts.length() - 1]
      let results = ctx.call_core_func(store, instance, func_idx, args) catch {
        Exit(status) => return status
        err => {
          @logger.error(
            match err {
              HostInvocation(error) => error.to_string()
              _ => err.to_string()
            },
          )
          return 1
        }
      }
      if !results.is_empty() {
        println(results.map(format_value).join(" "))
      }
    } else if use_jit {
      if !check_jit_import_support(mod_, instance, store) {
        @logger.error(
          "JIT mode is not supported for this module (unsupported imports). " +
          "Please re-run with --no-jit.",
        )
        return 1
      }

      // JIT execution path
      let jit_results = run_with_jit(
        mod_,
        validated,
        instance,
        store,
        func_idx,
        args,
        debug~,
        dump_on_trap~,
        wasm_binary,
        opt_level,
        enable_dwarf,
        run_metrics,
        instruction_sources,
        formbt~,
        closed_store=preloads.is_empty(),
        explore=explore_output.map(output => {
          path: wasm_path,
          entry: func_name,
          output,
        }),
      ) catch {
        CommandFailure(status) => return status
      }
      if jit_results.length() > 0 {
        // Print all results separated by spaces
        let strs = jit_results.map(format_value)
        println(strs.join(" "))
      }
    } else {
      // Interpreter execution path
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
      // Print results
      if results.length() > 0 {
        let result_strs = results.map(format_value)
        println(result_strs.join(" "))
      }
    }
    // No exported function found, check if there's a start function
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
  binary : Bytes?,
  dump_on_trap : Bool,
) -> String? noraise {
  if binary is Some(_) &&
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
/// Run a function using JIT compilation
async fn run_with_jit(
  mod_ : @types.Module,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  func_idx : Int32,
  args : Array[@types.Value],
  debug~ : Bool,
  dump_on_trap~ : Bool,
  wasm_binary : Bytes?,
  opt_level : Int32,
  enable_dwarf : Bool,
  run_metrics : RunMetrics?,
  instruction_sources : Array[Array[@types.InstructionSource]],
  formbt~ : Bool = false,
  closed_store~ : Bool = false,
  explore~ : RunExploration? = None,
) -> Array[@types.Value] raise CommandFailure {
  @logger.debug("JIT: Compiling module...")
  let input = match
    prepare_native_module(
      mod_,
      instance,
      store,
      Some(validated),
      validated.features(),
      wasm_binary,
      entry=Some(func_idx),
    ) {
    Ok(input) => input
    Err(message) => {
      @logger.error(message)
      raise CommandFailure(1)
    }
  }
  let mod_ = input.lowered
  let closed_table = use_closed_table(mod_, closed_store~, opt_level~)
  let report = explore.map(request => {
    @explorer.Report(
      mod_,
      request.path,
      [],
      html=true,
      entry=Some(request.entry),
      opt_level~,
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
  ) -> Unit raise CommandFailure {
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
        err => {
          @logger.error("writing report: \{err}")
          raise CommandFailure(1)
        }
      }
      if !r.errors.is_empty() {
        raise CommandFailure(1)
      }
    }
  }
  let result = @wasmoon_jit.load_or_compile_validated_jit(
    input.validated,
    source_module=wasm_binary,
    cache_dir=if explore is None {
      run_cache_directory(wasm_binary, dump_on_trap)
    } else {
      None
    },
    diagnostics=report.map(r => r.observer(None)),
    opt_level~,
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
      raise CommandFailure(1)
    }
    err => {
      @logger.error("JIT compilation failed: \{err}")
      raise CommandFailure(1)
    }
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
  // Build func_signatures array for JITModule::load
  let func_signatures = @core_jit.build_func_signatures(mod_)
  let resolve_import = @core_jit.jit_import_resolver(instance, store)
  // Load JIT module
  let jit_module_result : Result[@jit.JITModule, @jit.JITModuleLoadError] = try
    @jit.JITModule::load_with_import_resolver(
      loaded,
      func_signatures,
      resolve_import,
      function_names=build_jit_function_names(mod_),
      debug_db~,
      resource_budget=store.resource_budget,
    )
  catch {
    e => Err(e)
  } noraise {
    jm => Ok(jm)
  }
  match jit_module_result {
    Err(err) => {
      @logger.error("Failed to load JIT module: \{err}")
      raise CommandFailure(1)
    }
    Ok(jm) => {
      defer jm.close()
      // Register DWARF debug info with debugger if enabled
      // The DWARF info must stay registered for the duration of JIT execution
      let dwarf_builder : @wasmoon_jit.DWARFBuilder? = if enable_dwarf {
        Some(
          jm.register_dwarf(verbose=@logger.is_debug_enabled()) catch {
            error => {
              @logger.error("Failed to register JIT debug metadata: \{error}")
              raise CommandFailure(1)
            }
          },
        )
      } else {
        None
      }
      let (context, _) = @core_jit.bind_owned_jit_module_context(
        mod_,
        jm,
        instance,
        store,
        classify_suspension=fn(_) { false },
        require_fiber_stack=true,
        use_subtype_indirect_check=module_indirect_subtype_check_reason(mod_)
          is Some(_),
      ) catch {
        error => {
          @logger.error("JIT instance binding failed: \{Repr(error)}")
          raise CommandFailure(1)
        }
      }
      defer context.close()
      // Find and call the function
      let jit_func = jm.get_func(func_idx)
      match jit_func {
        Some(f) => {
          // Convert args to Int64 using shared helper
          let i64_args = @core_jit.encode_jit_entry_args(
            args,
            f.func_idx,
            store,
            jm,
            instance,
          ) catch {
            error => {
              @logger.error("JIT argument transfer failed: \{error}")
              raise CommandFailure(1)
            }
          }
          @logger.debug("JIT: Calling function \{func_idx}")
          let heap = store.native_heap()
          if heap is Some(_) {
            store.begin_gc_tracing()
          }
          defer (if heap is Some(_) { store.end_gc_tracing() })
          // Set up GC heap for JIT execution if c_heap is available
          match heap {
            Some(heap) => {
              // Compute canonical type indices for proper type equivalence checking
              let (types, groups) = store.current_type_graph()
              let canonical = @types.compute_canonical_type_indices(
                types,
                type_rec_groups=groups,
              )
              // Provide func_type_indices + func_table_ptr so libcalls can infer funcref types
              // (e.g. table.fill) and ref.test can resolve tagged-pointer funcrefs.
              jm.setup_gc(
                heap,
                types,
                canonical,
                instance.func_type_indices[:].to_owned(),
              ) catch {
                err => {
                  @logger.error("JIT GC setup failed: \{err}")
                  raise CommandFailure(1)
                }
              }
            }
            None => ()
          }
          defer jm.teardown_gc()
          record_run_phase(run_metrics, "jit_load_and_prepare")
          let results = try {
            defer record_run_phase(run_metrics, "invoke_including_hostcalls")
            jm.call_with_context(f, i64_args)
          } catch {
            JITExit(code) => raise CommandFailure(code)
            JITUncaughtException(exception) => {
              exception.close()
              @logger.error("JIT Trap: uncaught exception")
              raise CommandFailure(1)
            }
            JITTrap(_, msg) => {
              let msg = if jm.get_last_trap_report() is Some(report) &&
                report.dump is Some(dump) {
                try @fs.write_text(dump.filename, dump.contents) catch {
                  _ => msg
                } noraise {
                  _ => "\{msg} (dump=\{dump.filename})"
                }
              } else {
                msg
              }
              // Sync globals back to interpreter store even on trap.

              // Capture and display backtrace if DWARF is enabled
              match dwarf_builder {
                Some(dwarf) => {
                  let frames = dwarf.capture_backtrace()
                  if frames.length() > 0 {
                    @logger.error("JIT Trap: \{msg}")
                    @logger.error("Backtrace:")
                    let bt = dwarf.format_backtrace(frames)
                    // Print backtrace lines without the logger prefix
                    for line in bt.split("\n") {
                      if line.length() > 0 {
                        println(line)
                      }
                    }
                  } else {
                    @logger.error("JIT Trap: \{msg}")
                  }
                }
                None => @logger.error("JIT Trap: \{msg}")
              }
              // NOTE: Memory and globals are now freed by JITContext finalizer (GC-managed)
              raise CommandFailure(1)
            }
            JITResourceLimit(kind) => {
              @logger.error("Host resource limit exceeded: \{Repr(kind)}")
              raise CommandFailure(1)
            }
            JITNativeFiberFailure(message) => {
              @logger.error("JIT native-fiber failure: \{message}")
              raise CommandFailure(1)
            }
            JITCancelled => {
              @logger.error("JIT invocation cancelled")
              raise CommandFailure(1)
            }
          }
          // Sync JIT globals back to interpreter store for consistency.

          // Convert Int64 results to Value using shared helper
          let values = @core_jit.decode_jit_entry_results(
            results,
            f.result_types,
            store,
            jm,
            instance,
          ) catch {
            error => {
              @logger.error("JIT result transfer failed: \{error}")
              raise CommandFailure(1)
            }
          }
          values
        }
        None => {
          @logger.error("Function \{func_idx} not found in JIT module")
          raise CommandFailure(1)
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
