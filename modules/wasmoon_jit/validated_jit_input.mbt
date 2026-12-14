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
  compile_validated_binary_to_jit(
    self.validated.snapshot(),
    self.bytes,
    self.instruction_sources,
    @perf.tick_now(),
    opt_level~,
    on_progress~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  )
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
  let code = self.validated.snapshot()
  let manifest = build_jit_artifact_manifest(
    code,
    source_module=Some(self.bytes),
    opt_level,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  ) catch {
    err => raise JITCompileError::ManifestFailed(err.to_string())
  }
  let compatibility = jit_artifact_compatibility(manifest)
  let path = if ensure_jit_cache_dir(cache_dir) {
    Some(jit_cache_file(cache_dir, manifest))
  } else {
    None
  }
  if path is Some(_) &&
    load_jit_cache_for_manifest(cache_dir, manifest, compatibility)
    is Some(loaded) {
    return loaded
  }
  let artifact = compile_validated_binary_to_jit(
    code,
    self.bytes,
    self.instruction_sources,
    @perf.tick_now(),
    opt_level~,
    on_progress~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  )
  if @perf.enabled() {
    let metrics_path = @env.get_env_var("WASMOON_PERF_METRICS_FILE").unwrap_or(
      "wasmoon-perf-metrics.json",
    )
    @fs.write_text(metrics_path, @perf.export_json()) catch {
      _ => ()
    }
  }
  let loaded = verify_artifact(artifact, compatibility)
  if path is Some(file) {
    save_jit_cache(file, artifact) |> ignore
  }
  loaded
}
