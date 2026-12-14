///|
pub(all) enum Input {
  Wasm(Bytes)
  Wat(String)
}

///|
/// Select diagnostic output without changing which functions are compiled.
pub(all) enum FunctionFilter {
  Index(Int32)
  Name(String)
}

///|
pub(all) suberror ExploreError {
  InvalidInput(String)
  ValidationFailed(@validator.ValidationError)
  InvalidSelection(String)
}

///|
/// A compilation failure can still produce a useful partial report.
pub struct Output {
  contents : String
  errors : Array[String]
}

///|
/// Compile and render a Core module without installing or executing native code.
/// Pass an explicit target when running under WebAssembly.
pub fn explore(
  input : Input,
  target? : @compiler.NativeTarget,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  path~ : String = "module",
  html~ : Bool = false,
  stages~ : Array[String] = [],
  entry? : String,
  function? : FunctionFilter,
  opt_level~ : Int32 = 2,
  formbt~ : Bool = false,
  closed_store~ : Bool = true,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  actual_memory_max? : Int32,
  on_debug? : (String) -> Unit,
) -> Output raise ExploreError {
  for stage in stages {
    if stage != "all" && !pipeline.any(item => item.0 == stage_key(stage)) {
      raise InvalidSelection("unknown stage '\{stage}'")
    }
  }
  let (mod_, source_module, instruction_sources) = match input {
    Wasm(bytes) => {
      let (mod_, sources) = @parser.parse_module_with_sources(bytes) catch {
        err =>
          raise InvalidInput("loading module: parse wasm module error: \{err}")
      }
      (mod_, Some(bytes), sources)
    }
    Wat(text) => {
      let mod_ = @wat.parse(text) catch {
        err =>
          raise InvalidInput("loading module: parse wat file error: \{err}")
      }
      (mod_, None, [])
    }
  }
  let validated = @validator.ValidatedModule::new_with_context(mod_, features~) catch {
    err => raise ValidationFailed(err)
  }
  let imports = @types.count_func_imports(mod_.imports)
  let end = imports + mod_.codes.length()
  let func_index = if function is Some(Name(name)) {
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
      @compiler.jit_function_name(mod_, i) == name {
      matches.insert(i)
    }
    guard matches.to_array() is [index] else {
      raise InvalidSelection(
        if matches.is_empty() {
          "--func '\{name}' not found"
        } else {
          "ambiguous --func '\{name}', use an absolute index"
        },
      )
    }
    Some(index)
  } else if function is Some(Index(index)) {
    Some(index)
  } else {
    None
  }
  if func_index is Some(idx) && (idx < imports || idx >= end) {
    raise InvalidInput(
      "function index \{idx} out of range (\{imports}..\{end - 1})",
    )
  }
  let local_compile_mask = if entry is Some(name) {
    guard @compiler.find_exported_func_idx(mod_, name) is Some(root) else {
      raise InvalidInput("exported function '\{name}' not found")
    }
    @compiler.build_compile_mask(mod_, [root])
  } else {
    None
  }
  if func_index is Some(idx) &&
    local_compile_mask is Some(mask) &&
    !mask[idx - imports] {
    raise InvalidInput("function \{idx} is outside the selected compilation")
  }
  let closed_table = @compiler.use_closed_table(mod_, closed_store~, opt_level~)
  let report = Report(
    mod_,
    path,
    stages,
    html~,
    entry~,
    opt_level~,
    formbt~,
    closed_table~,
    memory_max=actual_memory_max,
    cancellation=enable_cancellation,
    canonicalize_nans=nan_canonicalization,
    sources=instruction_sources,
  )
  let artifact = try {
    let (artifact, _) = @compiler.compile_validated_module_to_jit(
      validated,
      debug=on_debug is Some(_),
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
      on_debug~,
      diagnostics=Some(report.observer(func_index)),
    )
    Some(artifact)
  } catch {
    error => {
      report.failed(error)
      None
    }
  }
  { contents: report.render(artifact), errors: report.errors, }
}
