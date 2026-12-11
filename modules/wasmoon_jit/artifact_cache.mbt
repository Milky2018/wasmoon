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
/// Compute the bounded `.cwasm` cache file path for `manifest` inside `cache_dir`.
pub fn jit_cache_file(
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
  let identity = "\{jit_cache_version_str}-\{target_tag}-\{os_tag}-\{opt_tag}-\{code_model_tag}-\{call_binding_tag}-\{cancellation_tag}-\{nan_tag}-\{debug_tag}-r\{revision_tag}-f\{feature_tag}-s\{@hex.encode(source_digest)}-x\{@hex.encode(semantic_digest)}.cwasm"
  // Hash the complete existing identity, rather than truncating any digest or
  // revision. Filenames stay bounded even as codegen revision strings grow.
  let key = @hex.encode(
    Bytes::from_array(@crypto.sha256(@utf8.encode(identity))),
  )
  let file_name = "\{jit_cache_version_str}-\{key}.cwasm"
  if cache_dir.has_suffix("/") {
    "\{cache_dir}\{file_name}"
  } else {
    "\{cache_dir}/\{file_name}"
  }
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
  let bytes = @fs.read_binary(cache_file) catch { _ => return None }
  let loaded = load_artifact(bytes, compatibility, limits~) catch {
    _ => {
      @fs.remove(cache_file) catch {
        _ => ()
      }
      return None
    }
  }
  Some(loaded)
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
  let primary = jit_cache_file(cache_dir, manifest)
  if load_jit_cache(primary, compatibility, limits~) is Some(loaded) {
    return Some(loaded)
  }
  let predicted = manifest.required_cpu_features
  let count = predicted.length()
  if count == 0 || count > 6 {
    return None
  }
  let full_mask = (1 << count) - 1
  for mask in 0..<full_mask {
    let subset : Array[@artifact.CpuFeature] = []
    for bit in 0..<count {
      if ((mask >> bit) & 1) != 0 {
        subset.push(predicted[bit])
      }
    }
    let candidate = jit_cache_file(cache_dir, {
      ..manifest,
      required_cpu_features: subset,
    })
    if load_jit_cache(candidate, compatibility, limits~) is Some(loaded) {
      return Some(loaded)
    }
  }
  None
}

///|
pub async fn save_jit_cache(
  cache_file : String,
  artifact : @artifact.Artifact,
) -> Result[Unit, String] noraise {
  let bytes = @artifact.encode(artifact) catch {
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
