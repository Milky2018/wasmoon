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
using @wasmoon_jit {
  build_jit_artifact_manifest,
  jit_artifact_compatibility,
  module_indirect_subtype_check_reason,
  normalize_opt_level,
}

///|
fn get_func_name(mod_ : @types.Module, func_idx : Int32) -> String {
  @wasmoon_jit.jit_function_name(mod_, func_idx)
}

///|
/// Run a WASM module
/// If invoke is specified, call that function with args
/// Otherwise, run the start function or _start export
pub fn run_wasm(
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
  formbt~ : Bool = false,
) -> Int32 {
  let run_metrics = begin_run_metrics()
  defer finish_run_metrics(run_metrics)
  if debug {
    @logger.enable_debug()
  }
  @logger.debug("Loading module: \{wasm_path}")
  let jit_status = if use_jit { "enabled" } else { "disabled" }
  @logger.debug("JIT: \{jit_status}")
  // Create linker for module linking
  let linker = @runtime.Linker() catch {
    error => {
      @logger.error("Failed to initialize runtime: \{error}")
      return 1
    }
  }
  defer linker.close()
  if use_jit {
    linker.get_store().enable_c_heap() catch {
      error => {
        @logger.error("Failed to initialize native GC heap: \{error}")
        return 1
      }
    }
  }

  // Parse WASI options
  let mut inherit_env = false
  // Match wasmtime CLI default: stdin is inherited unless explicitly disabled.
  let mut inherit_stdin = true
  let mut inherit_stdout = false
  let mut inherit_stderr = false
  for opt in wasi_options {
    // Support both "key" and "key=value" formats
    let (key, value) = parse_wasi_option(opt)
    match key {
      "inherit-env" => inherit_env = value != "false"
      "inherit-stdin" => inherit_stdin = value != "false"
      "inherit-stdout" => inherit_stdout = value != "false"
      "inherit-stderr" => inherit_stderr = value != "false"
      "common" =>
        // Enable common settings: inherit all stdio
        if value != "false" {
          inherit_stdin = true
          inherit_stdout = true
          inherit_stderr = true
        }
      _ => @logger.warn("unknown WASI option '\{key}'")
    }
  }

  // Build WASI context with directory mappings and environment variables
  let wasi_builder = @wasi.WasiContextBuilder()
  // argv[0] is the basename of the wasm file (like wasmtime), followed by wasm_args
  let program_name = get_basename(wasm_path)
  let wasi_args = [program_name] + wasm_args
  wasi_builder.args(wasi_args) |> ignore
  let explicit_env_keys : Map[String, Bool] = Map([])
  for dir in dirs {
    let mapping = parse_dir_mapping(dir)
    match mapping {
      Some((host_path, guest_path)) => {
        @logger.debug("Preopen dir: \{host_path} -> \{guest_path}")
        wasi_builder.preopen_dir(host_path, guest_path) |> ignore
      }
      None => {
        @logger.error(
          "invalid --dir format '\{dir}', expected HOST_DIR or HOST_DIR::GUEST_DIR",
        )
        return 1
      }
    }
  }
  for dir in readonly_dirs {
    guard parse_dir_mapping(dir) is Some((host, guest)) else {
      @logger.error(
        "invalid --dir-ro format '\{dir}', expected HOST_DIR or HOST_DIR::GUEST_DIR",
      )
      return 1
    }
    wasi_builder.preopen_dir_readonly(host, guest) |> ignore
  }
  for env_var in envs {
    let parsed = split_assignment(env_var)
    match parsed {
      Some((key, value)) => {
        @logger.debug("Environment: \{key}=\{value}")
        explicit_env_keys[key] = true
        wasi_builder.env(key, value) |> ignore
      }
      None => {
        @logger.error("invalid --env format '\{env_var}', expected NAME=VALUE")
        return 1
      }
    }
  }
  // Handle inherit-env option
  if inherit_env {
    @logger.debug("Inheriting host environment variables")
    let host_envs = @env.get_env_vars()
    let mut inherited_count = 0
    for key, value in host_envs {
      // Keep explicit --env values authoritative when keys overlap.
      if explicit_env_keys.get(key) is None {
        wasi_builder.env(key, value) |> ignore
        inherited_count = inherited_count + 1
      }
    }
    @logger.debug("Inherited \{inherited_count} host environment variables")
  }
  // Handle inherit-stdin/stdout/stderr options
  if inherit_stdin {
    @logger.debug("Inheriting stdin from host")
    wasi_builder.inherit_stdin() |> ignore
  }
  if inherit_stdout {
    @logger.debug("Inheriting stdout from host")
    wasi_builder.inherit_stdout() |> ignore
  }
  if inherit_stderr {
    @logger.debug("Inheriting stderr from host")
    wasi_builder.inherit_stderr() |> ignore
  }
  let wasi_ctx = wasi_builder.build()

  // Register WASI functions
  @wasi.register_wasi(linker, wasi_ctx) catch {
    error => {
      @logger.error("Failed to register WASI imports: \{error}")
      return 1
    }
  }
  // Register spectest module (standard test functions)
  let spectest_instance = @wast.create_spectest_module(linker.get_store()) catch {
    error => {
      @logger.error("Failed to initialize spectest imports: \{error}")
      return 1
    }
  }
  linker.register("spectest", spectest_instance) catch {
    error => {
      @logger.error("Failed to register spectest imports: \{error}")
      return 1
    }
  }
  let preload_contexts : Array[@core_jit.JITModuleContext] = []
  defer (for i in 0..<preload_contexts.length() {
    preload_contexts[preload_contexts.length() - 1 - i].close()
  })
  // Load preloaded modules
  for preload in preloads {
    // Parse NAME=PATH format
    let parts = split_assignment(preload)
    match parts {
      Some((name, path)) => {
        let preload_mod = load_module_from_path(path) catch {
          e => {
            @logger.error("loading preload module '\{name}': \{e}")
            return 1
          }
        }
        validate_module_for_execution(preload_mod) catch {
          e => {
            @logger.error("validating preload module '\{name}': \{e}")
            return 1
          }
        }
        let preload_instance = @executor.instantiate_with_linker(
          linker, name, preload_mod,
        ) catch {
          e => {
            @logger.error("instantiating preload module '\{name}': \{e}")
            return 1
          }
        }
        linker.register(name, preload_instance) catch {
          error => {
            @logger.error("Failed to register preloaded module: \{error}")
            return 1
          }
        }
        if use_jit {
          match
            compile_native_module_context(
              preload_mod,
              preload_instance,
              linker.get_store(),
              opt_level,
              fn(_count) { () },
              fn(_error) { false },
              formbt~,
            ) {
            Ok(context) => preload_contexts.push(context)
            Err(message) => {
              @logger.error("Compiling preload module '\{name}': \{message}")
              return 1
            }
          }
        }
      }
      None => {
        @logger.error("invalid preload format '\{preload}', expected NAME=PATH")
        return 1
      }
    }
  }
  record_run_phase(run_metrics, "host_setup_and_preloads")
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
  validate_module_for_execution(mod_) catch {
    e => {
      @logger.error("validating main module: \{e}")
      return 1
    }
  }
  record_run_phase(run_metrics, "validate")
  // Instantiate the main module
  // Note: instantiate_module_with_imports already handles:
  // - Data segment initialization
  // - Element segment initialization
  // - Start function execution
  let store = linker.get_store()
  let imports = linker.build_imports()
  let instance = @executor.instantiate_module_with_imports(store, mod_, imports) catch {
    HostExit(code) => return code
    e => {
      @logger.error("instantiating module: \{e}")
      return 1
    }
  }
  if wasi_ctx.exit_code is Some(status) {
    return status
  }
  record_run_phase(run_metrics, "instantiate_including_start")
  @logger.debug("Module instantiated successfully")
  // Determine which function to call
  let func_name = match invoke {
    Some(name) => name
    None => "_start" // Default to WASI-style entry point
  }
  @logger.debug("Calling function: \{func_name}")
  // Find the function type to parse arguments correctly
  let func_type = find_exported_func_type(mod_, func_name)
  if func_type is Some(ft) {
    // Parse arguments according to function type
    let args = parse_func_args(ft.params, func_args) catch {
      e => {
        @logger.error("parsing arguments: \{e}")
        return 1
      }
    }
    // Call the function
    if use_jit {
      if !check_jit_import_support(mod_, instance, store, debug) {
        @logger.error(
          "JIT mode is not supported for this module (unsupported imports). " +
          "Please re-run with --no-jit.",
        )
        return 1
      }

      // JIT execution path
      let jit_results = run_with_jit(
        mod_,
        instance,
        store,
        func_name,
        args,
        debug~,
        dump_on_trap~,
        wasm_binary,
        opt_level,
        enable_dwarf,
        run_metrics,
        instruction_sources,
        formbt~,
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
      if wasi_ctx.exit_code is Some(status) {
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
/// Parse WASI option in KEY or KEY=VALUE format
/// Returns (key, value) where value is "true" if not specified
fn parse_wasi_option(s : String) -> (String, String) {
  split_assignment(s).unwrap_or((s, "true"))
}

///|
/// Find the type of an exported function
fn find_exported_func_type(
  mod_ : @types.Module,
  func_name : String,
) -> @types.FuncType? {
  for exp in mod_.exports {
    if exp.name == func_name && exp.desc is Func(idx) {
      // Get the type index for this function
      // Account for imported functions
      let num_imports = @types.count_func_imports(mod_.imports)
      let type_idx = if idx < num_imports {
        // It's an imported function
        get_import_func_type_idx(mod_.imports, idx)
      } else {
        // It's a defined function
        let func_idx = idx - num_imports
        if func_idx < mod_.funcs.length() {
          Some(mod_.funcs[func_idx])
        } else {
          None
        }
      }
      if type_idx is Some(tidx) && tidx < mod_.types.length() {
        return Some(mod_.validated_func_type_at(tidx))
      }
    }
  }
  None
}

///|
/// Find the index of an exported function
fn find_exported_func_idx(mod_ : @types.Module, func_name : String) -> Int32? {
  for exp in mod_.exports {
    if exp.name == func_name && exp.desc is Func(idx) {
      return Some(idx)
    }
  }
  None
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
let run_jit_cache_version = "v\{@artifact.FORMAT_VERSION}"

///|
fn run_jit_cache_file(
  cache_dir : String,
  manifest : @artifact.CompatibilityManifest,
) -> String {
  let source_digest = manifest.module_identity.source_digest.bytes
  let semantic_digest = manifest.module_identity.semantic_features_digest.bytes
  let target_tag = match manifest.target.architecture {
    X64 => "x86_64"
    AArch64 => "aarch64"
  }
  let os_tag = match manifest.target.operating_system_abi {
    MacOS => "macos"
    LinuxGnu => "linux-gnu"
    LinuxMusl => "linux-musl"
    WindowsMsvc => "windows-msvc"
  }
  let opt_tag = match manifest.policy.optimization_level {
    O0 => "o0"
    O1 => "o1"
    O2 => "o2"
    O3 => "o3"
  }
  let code_model_tag = match manifest.policy.code_model {
    Small => "small"
    Large => "large"
  }
  let call_binding_tag = match manifest.policy.call_binding {
    StableEntry => "stable"
    DirectBody => "direct"
  }
  let cancellation_tag = if manifest.policy.cancellation_safepoints {
    "cancel"
  } else {
    "no-cancel"
  }
  let nan_tag = if manifest.policy.nan_canonicalization {
    "canonical-nan"
  } else {
    "native-nan"
  }
  let debug_tag = if manifest.policy.debug_info { "debug" } else { "no-debug" }
  let revision_tag = cache_revision_file_tag(manifest.codegen_revision)
  let feature_tag = manifest.required_cpu_features
    .map(feature => cache_revision_file_tag(feature.name))
    .join(".")
  let identity = "\{run_jit_cache_version}-\{target_tag}-\{os_tag}-\{opt_tag}-\{code_model_tag}-\{call_binding_tag}-\{cancellation_tag}-\{nan_tag}-\{debug_tag}-r\{revision_tag}-f\{feature_tag}-s\{digest_hex(source_digest)}-x\{digest_hex(semantic_digest)}.cwasm"
  // Hash the complete existing identity, rather than truncating any digest or
  // revision. Filenames stay bounded even as codegen revision strings grow.
  let key = digest_hex(
    Bytes::from_iter(@crypto.sha256(@utf8.encode(identity)).iter()),
  )
  let file_name = "\{run_jit_cache_version}-\{key}.cwasm"
  if cache_dir.has_suffix("/") {
    "\{cache_dir}\{file_name}"
  } else {
    "\{cache_dir}/\{file_name}"
  }
}

///|
fn cache_revision_file_tag(revision : String) -> String {
  let digits = "0123456789abcdef"
  let output = StringBuilder()
  for index in 0..<revision.length() {
    let value = revision.code_unit_at(index).to_int()
    for shift in [12, 8, 4, 0] {
      output.write_char(
        digits.code_unit_at((value >> shift) & 0x0F).to_int().unsafe_to_char(),
      )
    }
  }
  output.to_string()
}

///|
fn digest_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let output = StringBuilder()
  for byte in bytes {
    let value = byte.to_int()
    output.write_char(digits.code_unit_at(value >> 4).to_int().unsafe_to_char())
    output.write_char(
      digits.code_unit_at(value & 0x0F).to_int().unsafe_to_char(),
    )
  }
  output.to_string()
}

///|
fn ensure_run_jit_cache_dir(location : RunJitCacheLocation) -> Bool {
  match location.parent {
    Some(parent) if !@fs.path_exists(parent) =>
      @fs.create_dir(parent) catch {
        _ => return false
      }
    Some(parent) =>
      if !(@fs.is_dir(parent) catch { _ => false }) {
        return false
      }
    None => ()
  }
  if @fs.path_exists(location.directory) {
    @fs.is_dir(location.directory) catch {
      _ => false
    }
  } else {
    @fs.create_dir(location.directory) catch {
      _ => return false
    }
    true
  }
}

///|
fn load_run_jit_cache(
  cache_file : String,
  compatibility : @wasmoon_jit.ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> @wasmoon_jit.LoadedArtifact? {
  if !@fs.path_exists(cache_file) {
    return None
  }
  let bytes = @fs.read_file_to_bytes(cache_file) catch { _ => return None }
  let loaded = @wasmoon_jit.load_artifact(bytes, compatibility, limits~) catch {
    _ => {
      @fs.remove_file(cache_file) catch {
        _ => ()
      }
      return None
    }
  }
  Some(loaded)
}

///|
fn save_run_jit_cache(
  cache_file : String,
  artifact : @artifact.Artifact,
) -> Result[Unit, String] {
  let bytes = @artifact.encode(artifact) catch {
    err => return Err("\{Repr(err)}")
  }
  @fs.write_bytes_to_file(cache_file, bytes) catch {
    IOError(message) => return Err(message)
  }
  Ok(())
}

///|
// Opt-in evidence for benchmarks, independent of cache filesystem changes.
fn report_run_jit_cache(fresh : Bool, write_succeeded : Bool?) -> Unit {
  guard @env.get_env_var("WASMOON_JIT_CACHE_REPORT") is Some(path) else {
    return
  }
  let report : Json = {
    "schema_version": 1,
    "freshly_compiled": fresh,
    "cache_hit": !fresh,
    "cache_write_succeeded": match write_succeeded {
      Some(value) => Json(value)
      None => null
    },
  }
  @fs.write_string_to_file(path, report.stringify()) catch {
    IOError(message) =>
      @logger.warn("Failed to write JIT cache report: \{message}")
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
/// Get type index for an imported function
fn get_import_func_type_idx(
  imports : Array[@types.Import],
  idx : Int32,
) -> Int32? {
  let mut func_count = 0
  for imp in imports {
    if imp.desc is Func(type_idx) {
      if func_count == idx {
        return Some(type_idx)
      }
      func_count = func_count + 1
    }
  }
  None
}

///|
/// Run a function using JIT compilation
fn run_with_jit(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  func_name : String,
  args : Array[@types.Value],
  debug~ : Bool,
  dump_on_trap~ : Bool,
  wasm_binary : Bytes?,
  opt_level : Int32,
  enable_dwarf : Bool,
  run_metrics : RunMetrics?,
  instruction_sources : Array[Array[@types.InstructionSource]],
  formbt~ : Bool = false,
) -> Array[@types.Value] raise CommandFailure {
  @logger.debug("JIT: Compiling module...")
  // Get actual memory max from the store (for imported memories)
  // This is crucial for memory.grow to enforce the correct max limit
  let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
    let mem = store.get_mem(instance.mem_addrs[0]) catch {
      _ => {
        @logger.error("memory not found")
        raise CommandFailure(1)
      }
    }
    let (_, max) = mem.get_limits()
    max
  } else {
    None
  }
  let local_compile_mask = match find_exported_func_idx(mod_, func_name) {
    Some(func_idx) => build_compile_mask(mod_, [func_idx])
    None => None
  }
  let expected_manifest = build_jit_artifact_manifest(
    mod_,
    source_module=wasm_binary,
    formbt~,
    actual_memory_max~,
    opt_level,
    local_compile_mask~,
  ) catch {
    err => {
      @logger.error("Failed to build JIT artifact manifest: \{err}")
      raise CommandFailure(1)
    }
  }
  let compatibility = jit_artifact_compatibility(expected_manifest)
  let mut cache_path : String? = None
  let mut cached_artifact : @wasmoon_jit.LoadedArtifact? = None
  if should_use_run_jit_cache(
      dump_on_trap~,
      perf_metrics_enabled=@perf.enabled(),
    ) {
    match wasm_binary {
      Some(_) =>
        match run_jit_cache_location() {
          Some(location) if ensure_run_jit_cache_dir(location) => {
            let path = run_jit_cache_file(location.directory, expected_manifest)
            cache_path = Some(path)
            cached_artifact = load_run_jit_cache(path, compatibility)
            if cached_artifact is Some(_) && debug {
              @logger.debug("JIT: cache hit \{path}")
            }
          }
          _ => ()
        }
      None => ()
    }
  }
  record_run_phase(run_metrics, "jit_plan_and_cache_lookup")
  // Compile and verify the same v13 artifact shape used by persisted cache hits.
  let (loaded, debug_db, fresh_artifact) = match cached_artifact {
    Some(loaded) => (loaded, None, None)
    None => {
      let (artifact, debug_db) = compile_module_to_jit(
        mod_,
        debug~,
        dump_on_trap~,
        actual_memory_max~,
        opt_level~,
        local_compile_mask~,
        source_module=wasm_binary,
        formbt~,
        instruction_sources~,
        on_debug=if @logger.is_debug_enabled() {
          Some(@logger.debug)
        } else {
          None
        },
        on_warn=Some(@logger.warn),
      ) catch {
        err => {
          record_run_phase(run_metrics, "compile")
          @logger.error("JIT compilation failed: \{err}")
          raise CommandFailure(1)
        }
      }
      record_run_phase(run_metrics, "compile")
      let loaded = @wasmoon_jit.verify_artifact(artifact, compatibility) catch {
        err => {
          @logger.error("Fresh JIT artifact failed validation: \{Repr(err)}")
          raise CommandFailure(1)
        }
      }
      (loaded, debug_db, Some(artifact))
    }
  }
  record_run_phase(run_metrics, "artifact_verify")
  let mut cache_write_succeeded : Bool? = None
  if fresh_artifact is Some(artifact) && cache_path is Some(path) {
    match save_run_jit_cache(path, artifact) {
      Ok(_) => {
        cache_write_succeeded = Some(true)
        if debug {
          @logger.debug("JIT: cache write \{path}")
        }
      }
      Err(message) => {
        cache_write_succeeded = Some(false)
        @logger.warn("Failed to write JIT cache '\{path}': \{message}")
      }
    }
  }
  report_run_jit_cache(fresh_artifact is Some(_), cache_write_succeeded)
  record_run_phase(run_metrics, "cache_write_and_report")
  // Build func_signatures array for JITModule::load
  let func_signatures = build_jit_func_signatures(mod_)
  let external_imports = @core_jit.build_external_imports_for_jit(
    mod_, instance, store,
  )
  // Load JIT module
  let jit_module_result : Result[@jit.JITModule, @jit.JITModuleLoadError] = try
    @jit.JITModule::load_artifact_with_imports(
      loaded,
      func_signatures,
      external_imports,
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
      // Configure the guarded native-fiber stack allocated for each JIT
      // invocation. Real-world programs may have large native frames after
      // register allocation, so the CLI uses a larger budget than the API
      // default.
      if !jm.configure_native_fiber_stack_size(16L * 1024L * 1024L) {
        @logger.error("failed to configure native-fiber stack size")
        raise CommandFailure(1)
      }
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
      // Store-format references need their callable identities and type metadata
      // before globals, tables or passive elements are exposed to native code.
      @core_jit.register_instance_funcrefs_for_jit(jm, instance, store) catch {
        error => {
          @logger.error("Failed to register JIT callables: \{error}")
          raise CommandFailure(1)
        }
      }
      // Initialize all memories (multi-memory support)
      let _ = @core_jit.init_jit_memories_from_store(instance, store, jm) catch {
        error => {
          @logger.error("Failed to initialize JIT memories: \{error}")
          raise CommandFailure(1)
        }
      }
      // Initialize globals (pass jm for tagged funcref pointers)
      let globals_ptr = @core_jit.init_jit_globals_from_store(
        instance, store, jm,
      ) catch {
        error => {
          @logger.error("JIT reference transfer failed: \{error}")
          raise CommandFailure(1)
        }
      }
      // Initialize tables for call_indirect and table operations
      let use_subtype_indirect_check = module_indirect_subtype_check_reason(
          mod_,
        )
        is Some(_)
      @core_jit.bind_instance_tables(instance, store, jm) catch {
        error => {
          @logger.error("Failed to initialize JIT table bindings: \{error}")
          raise CommandFailure(1)
        }
      }
      // Initialize per-context data/elem segments for bulk ops (memory.init/table.init/etc).
      @core_jit.init_bulk_segments(mod_, jm, instance, store) catch {
        error => {
          @logger.error("JIT reference transfer failed: \{error}")
          raise CommandFailure(1)
        }
      }
      let jit_ctx = @core_jit.JITModuleContext(
        jm,
        globals_ptr,
        instance.global_addrs,
        instance.table_addrs,
        instance.func_addrs,
        instance.func_type_indices,
        instance.canonical_type_indices,
        mod_.types,
        mod_.type_rec_groups,
        use_subtype_indirect_check,
      )
      // Enable arbitrary host function imports via JIT -> hostcall bridge.
      jit_ctx.install_hostcall_dispatcher(store, instance) catch {
        error => {
          @logger.error("JIT instance binding failed: \{error}")
          raise CommandFailure(1)
        }
      }
      // Find and call the function
      let jit_func = jm.get_func_by_name(func_name)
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
          @logger.debug("JIT: Calling function '\{func_name}'")
          store.begin_gc_tracing()
          defer store.end_gc_tracing()
          // Set up GC heap for JIT execution if c_heap is available
          match store.native_heap() {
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
              // Set GC heap in VMContext for inline allocation
              jm.set_gc_heap(heap.get_ptr())
            }
            None => ()
          }
          record_run_phase(run_metrics, "jit_load_and_prepare")
          let results = try {
            defer record_run_phase(run_metrics, "invoke_including_hostcalls")
            jm.call_with_context(f, i64_args)
          } catch {
            JITExit(code) => {
              jm.teardown_gc()

              raise CommandFailure(code)
            }
            JITUncaughtException(exception) => {
              exception.close()
              jm.teardown_gc()
              @logger.error("JIT Trap: uncaught exception")
              raise CommandFailure(1)
            }
            JITTrap(_, msg) => {
              jm.teardown_gc()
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
              jm.teardown_gc()
              @logger.error("Host resource limit exceeded: \{Repr(kind)}")
              raise CommandFailure(1)
            }
            JITNativeFiberFailure(message) => {
              jm.teardown_gc()

              @logger.error("JIT native-fiber failure: \{message}")
              raise CommandFailure(1)
            }
            JITCancelled => {
              jm.teardown_gc()

              @logger.error("JIT invocation cancelled")
              raise CommandFailure(1)
            }
          }
          // Tear down GC context after JIT call
          jm.teardown_gc()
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
          // NOTE: Memory and globals are freed automatically by JITContext finalizer (GC-managed)
          values
        }
        None => {
          @logger.error("Function '\{func_name}' not found in JIT module")
          raise CommandFailure(1)
        }
      }
    }
  }
}

///|
/// Build func_signatures array for JIT module loading
/// Returns Array[(param_types, result_types)] for each function
fn build_jit_func_signatures(
  mod_ : @types.Module,
) -> Array[(Array[@types.ValueType], Array[@types.ValueType])] {
  let num_imports = @types.count_func_imports(mod_.imports)
  let total_funcs = num_imports + mod_.funcs.length()
  let signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])] = []
  // Pre-fill with empty signatures for all functions
  for _ in 0..<total_funcs {
    signatures.push(([], []))
  }
  // Fill in signatures for import functions
  for i, imp in mod_.imports {
    if imp.desc is Func(type_idx) && type_idx < mod_.types.length() {
      let func_type = mod_.validated_func_type_at(type_idx)
      signatures[i] = (
        func_type.params[:].to_owned(),
        func_type.results[:].to_owned(),
      )
    }
  }
  // Fill in signatures for local functions
  for i, type_idx in mod_.funcs {
    let func_idx = num_imports + i
    if type_idx < mod_.types.length() {
      let func_type = mod_.validated_func_type_at(type_idx)
      signatures[func_idx] = (
        func_type.params[:].to_owned(),
        func_type.results[:].to_owned(),
      )
    }
  }
  signatures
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
fn check_jit_import_support(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  _debug : Bool,
) -> Bool {
  let unsupported : Array[String] = []
  let mut func_imp_idx = 0
  for imp in mod_.imports {
    if imp.desc is Func(_) {
      let has_builtin = @wasmoon_jit.get_import_trampoline(
          imp.mod_name,
          imp.name,
        )
        is Some(_)
      if !has_builtin {
        let func_addr = if func_imp_idx < instance.func_addrs.length() {
          instance.func_addrs[func_imp_idx]
        } else {
          -1
        }
        if func_addr < 0 {
          unsupported.push("\{imp.mod_name}.\{imp.name}")
        } else {
          let inst = store.get_func_inst(func_addr) catch {
            _ => {
              unsupported.push("\{imp.mod_name}.\{imp.name}")
              continue
            }
          }
          let supported = match inst {
            HostFunc(_) | ThrowingHostFunc(_) => true
            WasmFunc(_) => store.lookup_jit_funcref_ptr(func_addr) is Some(_)
            AsyncHostFunc(_) => false
          }
          if !supported {
            unsupported.push("\{imp.mod_name}.\{imp.name}")
          }
        }
      }
      func_imp_idx = func_imp_idx + 1
    }
  }
  if unsupported.length() > 0 {
    let joined = unsupported.join(", ")
    @logger.debug("JIT: unsupported imports: \{joined}")
    false
  } else {
    true
  }
}
