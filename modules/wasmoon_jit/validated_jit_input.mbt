///|
/// Validation evidence and binary instruction positions from the same input.
/// The constructor uses the same Wasm feature policy as `compile_module`.
struct ValidatedJITInput {
  validated : @validator.ValidatedModule
  bytes : Bytes
  instruction_sources : Array[Array[@types.InstructionSource]]
}

///|
pub fn ValidatedJITInput::parse(
  bytes : Bytes,
  features~ : @validator.WasmFeatures = WasmFeatures(),
) -> ValidatedJITInput raise {
  let (code, instruction_sources) = @parser.parse_module_with_sources(bytes)
  let validated = @validator.ValidatedModule::new(code, features~)
  { validated, bytes, instruction_sources, }
}

///|
/// Share validation evidence with the executor. Its snapshots are independent
/// of the input used by the compiler.
pub fn ValidatedJITInput::validated_module(
  self : ValidatedJITInput,
) -> @validator.ValidatedModule {
  self.validated
}

///|
/// Compile this validated binary with its original source positions.
/// Set `closed_table` only when the host, including all imported functions,
/// cannot mutate non-exported local tables in any instance using this code.
pub fn ValidatedJITInput::compile(
  self : ValidatedJITInput,
  opt_level~ : Int32 = 2,
  on_progress~ : (CompileProgress) -> Unit? = fn(_event) { None },
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
) -> @artifact.Artifact raise JITCompileError {
  // An embedding can guarantee closed tables even when the standalone
  // CLI cannot prove that property for a module with imports.
  let progress_start = @perf.tick_now()
  let plan = @compiler.CompilationPlan::prepare(
    self.validated,
    source_module=Some(self.bytes),
    opt_level,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  ) catch {
    err => raise ManifestFailed(err.to_string())
  }
  plan.compile(
    debug=false,
    dump_on_trap=false,
    instruction_sources=self.instruction_sources,
    progress_start~,
    preparation_us=if @perf.enabled() {
      @perf.elapsed_us(progress_start)
    } else {
      0L
    },
    on_progress~,
    on_debug=None,
  ).0
}

///|
/// Build the lookup manifest used by `load_or_compile` so callers that
/// prepopulate a cache directory derive the exact lookup key.
pub fn ValidatedJITInput::cache_manifest(
  self : ValidatedJITInput,
  opt_level~ : Int32 = 2,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
) -> @artifact.CompatibilityManifest raise JITCompileError {
  build_jit_artifact_manifest(
    self.validated.snapshot(),
    source_module=Some(self.bytes),
    opt_level,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  ) catch {
    err => raise ManifestFailed(err.to_string())
  }
}

///|
/// Compute the `.cwasm` cache file path looked up and populated by
/// `load_or_compile`.
pub fn ValidatedJITInput::cache_file(
  self : ValidatedJITInput,
  cache_dir~ : String,
  opt_level~ : Int32 = 2,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
) -> String raise JITCompileError {
  jit_cache_file(
    cache_dir,
    self.cache_manifest(
      opt_level~,
      enable_cancellation~,
      nan_canonicalization~,
      formbt~,
    ),
  )
}

///|
/// Load verified code from a trusted cache directory or compile and populate it.
/// The directory's parent must exist. Cache I/O is best effort. Only a miss
/// invokes the compile progress callback. Bind imports after this call.
pub async fn ValidatedJITInput::load_or_compile(
  self : ValidatedJITInput,
  cache_dir~ : String,
  opt_level~ : Int32 = 2,
  on_progress~ : (CompileProgress) -> Unit? = fn(_event) { None },
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
) -> LoadedArtifact {
  let result = load_or_compile_validated_jit(
    self.validated,
    source_module=Some(self.bytes),
    instruction_sources=self.instruction_sources,
    cache_dir=if ensure_jit_cache_dir(cache_dir) {
      Some(cache_dir)
    } else {
      None
    },
    opt_level~,
    on_progress~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  )
  if !result.cache_hit && @perf.enabled() {
    let metrics_path = @env.get_env_var("WASMOON_PERF_METRICS_FILE").unwrap_or(
      "wasmoon-perf-metrics.json",
    )
    @fs.write_text(metrics_path, @perf.export_json()) catch {
      _ => ()
    }
  }
  result.loaded
}

///|
/// Load verified code and validation evidence directly from a Wasm binary and
/// trusted cache directory, skipping Section-10 body decoding on a verified hit.
pub async fn ValidatedJITInput::load_or_compile_bytes(
  bytes : Bytes,
  cache_dir~ : String,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  parse_limits? : @parser.ParseLimits,
  admit_parse_work~ : ((Int64) -> Bool)? = None,
  opt_level~ : Int32 = 2,
  on_progress~ : (CompileProgress) -> Unit? = fn(_event) { None },
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
) -> CachedValidatedJIT {
  let result = load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    features~,
    parse_limits?,
    admit_parse_work~,
    opt_level~,
    on_progress~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  )
  if !result.cache_hit && @perf.enabled() {
    let metrics_path = @env.get_env_var("WASMOON_PERF_METRICS_FILE").unwrap_or(
      "wasmoon-perf-metrics.json",
    )
    @fs.write_text(metrics_path, @perf.export_json()) catch {
      _ => ()
    }
  }
  result
}
