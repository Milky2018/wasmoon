///|
/// Explore WASM compilation process
pub async fn run_explore(
  wasm_path : String,
  func_index : Int32?,
  opt_level : Int32,
  stages : Array[String],
  html_output~ : Bool,
  debug~ : Bool,
  formbt~ : Bool = false,
  target_name~ : String = "host",
  invoke~ : String? = None,
  func_name~ : String? = None,
  output~ : String? = None,
  closed_store~ : Bool = true,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  actual_memory_max~ : Int32? = None,
) -> Int32 {
  if debug {
    @logger.enable_debug()
  }
  let (mod_, source_module, instruction_sources) = load_module_with_binary_from_path(
    wasm_path,
    collect_sources=true,
  ) catch {
    e => {
      @logger.error("loading module: \{e}")
      return 1
    }
  }
  let validated = validate_module_for_execution(mod_, features~) catch {
    e => {
      @logger.error("module '\{wasm_path}': \{e}")
      return 1
    }
  }
  let imports = @types.count_func_imports(mod_.imports)
  let end = imports + mod_.codes.length()
  let func_index = if func_name is Some(name) {
    let matches = Set([])
    for exp in mod_.exports {
      if exp.desc is Func(i) && exp.name == name {
        matches.insert(i)
      }
    }
    for i, debug_name in mod_.func_names {
      if debug_name == name {
        matches.insert(i)
      }
    }
    if name.strip_prefix("func_") is Some(suffix) &&
      (Some(@string.parse_int(suffix, radix=10)) catch { _ => None }) is Some(i) &&
      i >= imports &&
      i < end &&
      @wasmoon_jit.jit_function_name(mod_, i) == name {
      matches.insert(i)
    }
    guard matches.to_array() is [index] else {
      @logger.error(
        if matches.is_empty() {
          "--func '\{name}' not found"
        } else {
          "ambiguous --func '\{name}', use an absolute index"
        },
      )
      return 2
    }
    Some(index)
  } else {
    func_index
  }
  if func_index is Some(idx) && (idx < imports || idx >= end) {
    @logger.error("function index \{idx} out of range (\{imports}..\{end - 1})")
    return 1
  }
  let local_compile_mask = if invoke is Some(name) {
    guard find_exported_func_idx(mod_, name) is Some(root) else {
      @logger.error("exported function '\{name}' not found")
      return 1
    }
    build_compile_mask(mod_, [root])
  } else {
    None
  }
  if func_index is Some(idx) &&
    local_compile_mask is Some(mask) &&
    !mask[idx - imports] {
    @logger.error("function \{idx} is outside the selected compilation")
    return 1
  }
  let target : @wasmoon_jit.NativeTarget? = match target_name {
    "x64" => Some(X64)
    "aarch64" => Some(AArch64)
    _ => None
  }
  let closed_table = use_closed_table(mod_, closed_store~, opt_level~)
  let report = @explorer.Report(
    mod_,
    wasm_path,
    stages,
    html=html_output,
    entry=invoke,
    opt_level~,
    formbt~,
    closed_table~,
    memory_max=actual_memory_max,
    cancellation=enable_cancellation,
    canonicalize_nans=nan_canonicalization,
    sources=instruction_sources,
  )
  let artifact = try {
    let (artifact, _) = compile_validated_module_to_jit(
      validated,
      debug~,
      dump_on_trap=false,
      opt_level~,
      formbt~,
      closed_table~,
      local_compile_mask~,
      target~,
      source_module~,
      instruction_sources~,
      actual_memory_max~,
      enable_cancellation~,
      nan_canonicalization~,
      on_debug=if debug { Some(@logger.debug) } else { None },
      diagnostics=Some(report.observer(func_index)),
    )
    Some(artifact)
  } catch {
    error => {
      report.failed(error)
      None
    }
  }
  report.write(artifact, output) catch {
    err => {
      @logger.error("writing report: \{err}")
      return 1
    }
  }
  if report.errors.is_empty() {
    0
  } else {
    1
  }
}
