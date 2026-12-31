///|
let jit_cache_version_str = "v\{@artifact.FORMAT_VERSION}"

///|
pub fn jit_cache_version() -> String {
  jit_cache_version_str
}

///|
pub fn cache_revision_file_tag(revision : String) -> String {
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
fn jit_cache_filename(manifest : @artifact.CompatibilityManifest) -> String {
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
  let identity = "\{jit_cache_version_str}-\{target_tag}-\{os_tag}-\{code_model_tag}-\{call_binding_tag}-\{cancellation_tag}-\{nan_tag}-\{debug_tag}-r\{revision_tag}-f\{feature_tag}-s\{@hex.encode(source_digest)}-x\{@hex.encode(semantic_digest)}.cwasm"
  // Hash the complete existing identity, rather than truncating any digest or
  // revision. Filenames stay bounded even as codegen revision strings grow.
  let key = @hex.encode(@sha256.sha256(@utf8.encode(identity)))
  "\{jit_cache_version_str}-\{key}.cwasm"
}

///|
fn join_cache_path(cache_dir : String, file_name : String) -> String {
  if cache_dir.has_suffix("/") {
    "\{cache_dir}\{file_name}"
  } else {
    "\{cache_dir}/\{file_name}"
  }
}

///|
/// Compute the bounded `.cwasm` cache file path for `manifest` inside `cache_dir`.
pub fn jit_cache_file(
  cache_dir : String,
  manifest : @artifact.CompatibilityManifest,
) -> String {
  join_cache_path(cache_dir, jit_cache_filename(manifest))
}

///|
pub async fn ensure_jit_cache_dir(
  directory : String,
  parent~ : String? = None,
) -> Bool noraise {
  if parent is Some(parent_dir) {
    @fs.mkdir(parent_dir, allow_existing=true) catch {
      _ => return false
    }
  }
  @fs.mkdir(directory, allow_existing=true) catch {
    _ => return false
  }
  true
}

///|
pub async fn load_jit_cache(
  cache_file : String,
  compatibility : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact? noraise {
  load_artifact_file(cache_file, compatibility, limits~) catch {
    _ => {
      @fs.remove(cache_file) catch {
        _ => ()
      }
      return None
    }
  }
}

///|
priv enum CacheDirListing {
  Unlisted
  Entries(Set[String])
  Missing
  Unreadable
}

///|
async fn list_cache_dir_entries(cache_dir : String) -> CacheDirListing noraise {
  let names = @fs.readdir(cache_dir) catch {
    _ => {
      let exists = @fs.exists(cache_dir) catch { _ => false }
      return if exists { Unreadable } else { Missing }
    }
  }
  Entries(Set::from_array(names))
}

///|
/// Look up a cached artifact matching `manifest`, trying the predicted manifest
/// key first and then canonical proper subsets of `required_cpu_features` so
/// caches prewarmed from `jit_cache_file(cache_dir, artifact.manifest)` after
/// optimizer folding hit consistently.
pub async fn load_jit_cache_for_manifest(
  cache_dir : String,
  manifest : @artifact.CompatibilityManifest,
  compatibility : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact? noraise {
  lookup_jit_cache(
    cache_dir,
    jit_cache_file(cache_dir, manifest),
    manifest,
    compatibility,
    limits,
  ).0
}

///|
async fn lookup_jit_cache(
  cache_dir : String,
  primary : String,
  manifest : @artifact.CompatibilityManifest,
  compatibility : ArtifactCompatibility,
  limits : @artifact.DecodeLimits,
) -> (LoadedArtifact?, CacheDirListing) noraise {
  if load_jit_cache(primary, compatibility, limits~) is Some(loaded) {
    return (Some(loaded), Unlisted)
  }
  let predicted = manifest.required_cpu_features
  let count = predicted.length()
  if count == 0 || count > 6 {
    return (None, Unlisted)
  }
  let listing = list_cache_dir_entries(cache_dir)
  match listing {
    Missing => return (None, Missing)
    Entries(names) if names.is_empty() => return (None, listing)
    _ => ()
  }
  let full_mask = (1 << count) - 1
  for mask in 0..<full_mask {
    let subset : Array[@artifact.CpuFeature] = []
    for bit in 0..<count {
      if ((mask >> bit) & 1) != 0 {
        subset.push(predicted[bit])
      }
    }
    let file_name = jit_cache_filename({
      ..manifest,
      required_cpu_features: subset,
    })
    if listing is Entries(names) && !names.contains(file_name) {
      continue
    }
    let candidate = join_cache_path(cache_dir, file_name)
    if load_jit_cache(candidate, compatibility, limits~) is Some(loaded) {
      return (Some(loaded), listing)
    }
  }
  (None, listing)
}

///|
pub async fn save_jit_cache(
  cache_file : String,
  artifact : @artifact.Artifact,
  module_summary~ : @artifact.ModuleCacheSummary = @artifact.ModuleCacheSummary::default(),
) -> Result[Unit, String] noraise {
  let bytes = @artifact.encode(artifact, module_summary~) catch {
    err => return Err("\{Repr(err)}")
  }
  // Publish a complete artifact in one rename so another process can read it
  // while this process is compiling or writing the same key.
  guard @env.rand(16) is Some(nonce) else {
    return Err("could not generate temporary cache filename")
  }
  let directory = @path.Path(cache_file).dirname()
  let temp_path = "\{directory}/.wasmoon-\{@hex.encode(nonce)}.tmp"
  let file = @fs.create(temp_path, allow_existing=false, permission=0o600) catch {
    err => return Err(err.to_string())
  }
  let mut renamed = false
  defer (if !renamed { @fs.remove(temp_path) catch { _ => () } })
  {
    defer file.close()
    file.write(bytes) catch {
      err => return Err((err : Error).to_string())
    }
  }
  @fs.rename(temp_path, cache_file, replace=true) catch {
    err => return Err(err.to_string())
  }
  renamed = true
  Ok(())
}

///|
pub(all) enum JITCacheStage {
  Lookup
  Compile
  Verify
}

///|
pub struct JITCacheResult {
  loaded : LoadedArtifact
  debug_db : JITDebugDB?
  cache_hit : Bool
  write_result : Result[Unit, String]?
}

///|
/// Paired validation evidence and verified JIT artifact produced by
/// `load_or_compile_binary_jit` and `load_or_compile_skeleton_jit`.
pub struct CachedValidatedJIT {
  validated : @validator.ValidatedModule
  loaded : LoadedArtifact
  cache_hit : Bool
  write_result : Result[Unit, String]?
}

///|
pub struct CachedValidatedTiered {
  path : String
  validated : @validator.ValidatedModule
  // Public inspection must not expose the arrays used for cache installation.
  image : @artifact.Artifact
  priv loaded : @artifact_loader.LoadedArtifact
  summary : @artifact.ModuleCacheSummary
}

///|
/// Probe a trusted `.cwasm.tiered` cache artifact from a pre-parsed
/// `@parser.ModuleSkeleton` without decoding Section-10 function bodies or the
/// `"name"` custom section. Returns `Some` only on a verified `.cwasm.tiered`
/// hit with a persisted `ModuleCacheSummary` that satisfies `features`.
pub fn try_load_skeleton_tiered_cache(
  skeleton : @parser.ModuleSkeleton,
  cache_dir : String,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  actual_memory_max~ : Int32? = None,
  force_subtype_indirect_check~ : Bool? = Some(true),
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  on_debug~ : ((String) -> Unit)? = None,
) -> CachedValidatedTiered? raise {
  let bytes = skeleton.bytes()
  let decl_mod = skeleton.declarations()
  let manifest = @compiler.build_nova_promotion_lookup_manifest_from_declarations(
    decl_mod,
    bytes,
    actual_memory_max~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  ) catch {
    err => raise JITCompileError::ManifestFailed(err.to_string())
  }
  let path = jit_cache_file(cache_dir, manifest) + ".tiered"
  let compatibility = {
    ..jit_artifact_compatibility(manifest),
    available_cpu_features: host_cpu_features(),
  }
  let loaded = try {
    match
      @artifact_loader.load_artifact_file(path, compatibility, materialize=true) {
      Some(artifact) => artifact
      None => return None
    }
  } catch {
    _ => return None
  }
  let summary = loaded.layout.module_summary
  guard summary.compilation_units > 0L else { return None }
  guard (summary.required_wasm_features & (features.to_bits() ^ -1)) == 0 else {
    return None
  }
  let validated = @validator.ValidatedModule::from_trusted_cache_skeleton(
    skeleton,
    features~,
    required_feature_bits=summary.required_wasm_features,
    compilation_summary=Some(
      (summary.compilation_units, summary.max_compilation_depth),
    ),
    uses_continuation_gc_storage=Some(summary.uses_continuation_gc_storage),
  )
  if on_debug is Some(log) {
    log("Tiered: skeleton cache summary hit \{path}")
  }
  Some({ path, validated, image: loaded.snapshot().metadata, loaded, summary, })
}

///|
/// Probe a trusted `.cwasm` cache directory from a pre-parsed
/// `@parser.ModuleSkeleton` without decoding Section-10 function bodies or the
/// `"name"` custom section. Returns `Some` only on a verified `.cwasm` hit
/// whose persisted `ModuleCacheSummary` satisfies `features`; a miss returns
/// `None` without decoding Section 10.
pub async fn try_load_skeleton_jit_cache(
  skeleton : @parser.ModuleSkeleton,
  cache_dir : String,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  on_stage~ : (JITCacheStage) -> Unit = fn(_) { () },
  on_debug~ : ((String) -> Unit)? = None,
) -> CachedValidatedJIT? {
  let bytes = skeleton.bytes()
  let decl_mod = skeleton.declarations()
  let manifest = build_jit_lookup_manifest_from_declarations(
    decl_mod,
    bytes,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  ) catch {
    err => raise JITCompileError::ManifestFailed(err.to_string())
  }
  let compatibility = jit_artifact_compatibility(manifest)
  let primary = jit_cache_file(cache_dir, manifest)
  let (cached, _) = lookup_jit_cache(
    cache_dir,
    primary,
    manifest,
    compatibility,
    @artifact.DecodeLimits::default(),
  )
  guard cached is Some(loaded) else { return None }
  let summary = loaded.verified().layout.module_summary
  guard (summary.required_wasm_features & (features.to_bits() ^ -1)) == 0 else {
    return None
  }
  let compilation_summary = if summary.compilation_units > 0L {
    Some((summary.compilation_units, summary.max_compilation_depth))
  } else {
    None
  }
  let validated = @validator.ValidatedModule::from_trusted_cache_skeleton(
    skeleton,
    features~,
    required_feature_bits=summary.required_wasm_features,
    compilation_summary~,
    uses_continuation_gc_storage=Some(summary.uses_continuation_gc_storage),
  )
  if on_debug is Some(log) {
    log("JIT: cache hit \{primary}")
  }
  on_stage(Lookup)
  on_stage(Verify)
  Some({ validated, loaded, cache_hit: true, write_result: None, })
}

///|
/// Probe a trusted `.cwasm` cache directory from a pre-parsed
/// `@parser.ModuleSkeleton`, skipping Section-10 instruction decoding and body
/// validation on a verified cache hit whose persisted `ModuleCacheSummary`
/// satisfies `features`.
pub async fn load_or_compile_skeleton_jit(
  skeleton : @parser.ModuleSkeleton,
  cache_dir~ : String?,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  on_progress? : (CompileProgress) -> Unit?,
  on_stage~ : (JITCacheStage) -> Unit = fn(_) { () },
  on_debug~ : ((String) -> Unit)? = None,
) -> CachedValidatedJIT {
  if cache_dir is Some(dir) &&
    try_load_skeleton_jit_cache(
      skeleton,
      dir,
      features~,
      actual_memory_max~,
      local_compile_mask~,
      compile_roots~,
      force_subtype_indirect_check~,
      enable_cancellation~,
      nan_canonicalization~,
      formbt~,
      closed_table~,
      on_stage~,
      on_debug~,
    )
    is Some(hit) {
    return hit
  }
  let bytes = skeleton.bytes()
  @validator.validate_module_declarations_only(
    skeleton.declarations(),
    features~,
  )
  let ensured_cache_dir = match cache_dir {
    Some(dir) => if ensure_jit_cache_dir(dir) { Some(dir) } else { None }
    None => None
  }
  let (full_mod, instruction_sources) = skeleton.decode_all_bodies_with_sources()
  let validated = @validator.ValidatedModule::new(full_mod, features~)
  let result = load_or_compile_validated_jit(
    validated,
    source_module=Some(bytes),
    instruction_sources~,
    cache_dir=ensured_cache_dir,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
    skip_lookup=true,
    on_progress?,
    on_stage~,
    on_debug~,
  )
  {
    validated,
    loaded: result.loaded,
    cache_hit: result.cache_hit,
    write_result: result.write_result,
  }
}

///|
/// Probe a trusted `.cwasm` cache directory directly from raw `.wasm` bytes and
/// declaration sections, skipping Section-10 instruction decoding and body
/// validation on a verified cache hit while retaining bounded lazy single-body
/// decoding and validation on the returned `ValidatedModule`.
pub async fn load_or_compile_binary_jit(
  bytes : Bytes,
  cache_dir~ : String?,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  parse_limits? : @parser.ParseLimits,
  admit_parse_work~ : ((Int64) -> Bool)? = None,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  on_progress? : (CompileProgress) -> Unit?,
  on_stage~ : (JITCacheStage) -> Unit = fn(_) { () },
  on_debug~ : ((String) -> Unit)? = None,
) -> CachedValidatedJIT {
  let skeleton = @parser.parse_module_skeleton(
    bytes,
    limits?=parse_limits,
    admit_work=admit_parse_work,
  )
  load_or_compile_skeleton_jit(
    skeleton,
    cache_dir~,
    features~,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
    on_progress?,
    on_stage~,
    on_debug~,
  )
}

///|
/// Use the same validated snapshot and predicted manifest for lookup and
/// compilation. Supply matching binary bytes and instruction positions, and
/// an existing trusted directory for cached binary inputs. Mark any instance
/// rewrites so they participate in the module identity. Set `closed_table`
/// only if the host and imported functions cannot mutate non-exported local
/// tables in any instance using the cached code.
pub async fn load_or_compile_validated_jit(
  validated : @validator.ValidatedModule,
  source_module~ : Bytes?,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
  cache_dir~ : String?,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  instance_rewritten~ : Bool = false,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  dump_on_trap~ : Bool = false,
  skip_lookup~ : Bool = false,
  diagnostics~ : JitDiagnosticsObserver? = None,
  on_progress? : (CompileProgress) -> Unit?,
  on_stage~ : (JITCacheStage) -> Unit = fn(_) { () },
  on_debug~ : ((String) -> Unit)? = None,
) -> JITCacheResult {
  // Re-encoded ASTs lack original positions. Diagnostics need the live compiler.
  let cache_dir = if source_module is None ||
    dump_on_trap ||
    diagnostics is Some(_) {
    None
  } else {
    cache_dir
  }
  let plan_tick = if @perf.enabled() { Some(@perf.tick_now()) } else { None }
  let plan = @compiler.CompilationPlan::prepare(
    validated,
    source_module~,
    instance_rewritten~,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  ) catch {
    err => raise JITCompileError::ManifestFailed(err.to_string())
  }
  // Attribute manifest construction to compilation, excluding cache I/O.
  let preparation_us = plan_tick.map(@perf.elapsed_us).unwrap_or(0L)
  let manifest = plan.manifest
  let compatibility = jit_artifact_compatibility(manifest)
  let path = cache_dir.map(dir => jit_cache_file(dir, manifest))
  let mut cache_listing = CacheDirListing::Unlisted
  if !skip_lookup && cache_dir is Some(dir) && path is Some(file) {
    let (cached, listing) = lookup_jit_cache(
      dir,
      file,
      manifest,
      compatibility,
      @artifact.DecodeLimits::default(),
    )
    cache_listing = listing
    if cached is Some(loaded) {
      if on_debug is Some(log) {
        log("JIT: cache hit \{file}")
      }
      on_stage(Lookup)
      on_stage(Verify)
      return { loaded, debug_db: None, cache_hit: true, write_result: None, }
    }
  }
  let scalar_cache = if cache_dir is Some(dir) &&
    !@perf.enabled() &&
    !manifest.policy.cancellation_safepoints {
    lookup_scalar_functions(
      dir,
      plan,
      compatibility,
      instruction_sources,
      cache_listing~,
    )
  } else {
    None
  }
  on_stage(Lookup)
  let (artifact, debug_db) = plan.compile(
    preparation_us~,
    scalar_cache=scalar_cache.map(cache => {
      lookup: index => cache.lookup(index),
      record: entry => cache.record(entry),
    }),
    instruction_sources~,
    debug=on_debug is Some(_),
    dump_on_trap~,
    diagnostics~,
    on_progress?,
    on_debug~,
  )
  on_stage(Compile)
  let loaded = verify_artifact(artifact, compatibility)
  on_stage(Verify)
  let write_result = if path is Some(file) {
    // Publish the module before best-effort function writes consume descriptors.
    let (compilation_units, max_compilation_depth) = validated.compilation_summary() catch {
      _ => (0L, 0)
    }
    let module_summary = @artifact.ModuleCacheSummary(
      required_wasm_features=validated.required_feature_bits(),
      compilation_units~,
      max_compilation_depth~,
      uses_continuation_gc_storage=validated.uses_continuation_gc_storage(),
    )
    let saved = save_jit_cache(file, artifact, module_summary~)
    if scalar_cache is Some(cache) {
      if cache.reused > 0 && on_debug is Some(log) {
        log("JIT: reused \{cache.reused} cached functions")
      }
      cache.save()
    }
    if saved is Ok(_) && on_debug is Some(log) {
      log("JIT: cache write \{file}")
    }
    Some(saved)
  } else {
    None
  }
  { loaded, debug_db, cache_hit: false, write_result, }
}
