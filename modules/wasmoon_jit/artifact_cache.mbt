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
fn cache_digest_hex(bytes : Bytes) -> String {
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
  let identity = "\{jit_cache_version_str}-\{target_tag}-\{os_tag}-\{opt_tag}-\{code_model_tag}-\{call_binding_tag}-\{cancellation_tag}-\{nan_tag}-\{debug_tag}-r\{revision_tag}-f\{feature_tag}-s\{cache_digest_hex(source_digest)}-x\{cache_digest_hex(semantic_digest)}.cwasm"
  // Hash the complete existing identity, rather than truncating any digest or
  // revision. Filenames stay bounded even as codegen revision strings grow.
  let key = cache_digest_hex(
    Bytes::from_iter(@crypto.sha256(@utf8.encode(identity)).iter()),
  )
  let file_name = "\{jit_cache_version_str}-\{key}.cwasm"
  if cache_dir.has_suffix("/") {
    "\{cache_dir}\{file_name}"
  } else {
    "\{cache_dir}/\{file_name}"
  }
}

///|
pub fn ensure_jit_cache_dir(
  directory : String,
  parent~ : String? = None,
) -> Bool {
  match parent {
    Some(parent_dir) if !@fs.path_exists(parent_dir) =>
      @fs.create_dir(parent_dir) catch {
        _ => return false
      }
    Some(parent_dir) =>
      if !(@fs.is_dir(parent_dir) catch { _ => false }) {
        return false
      }
    None => ()
  }
  if @fs.path_exists(directory) {
    @fs.is_dir(directory) catch {
      _ => false
    }
  } else {
    @fs.create_dir(directory) catch {
      _ => return @fs.is_dir(directory) catch { _ => false }
    }
    true
  }
}

///|
pub fn load_jit_cache(
  cache_file : String,
  compatibility : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact? {
  if !@fs.path_exists(cache_file) {
    return None
  }
  let bytes = @fs.read_file_to_bytes(cache_file) catch { _ => return None }
  let loaded = load_artifact(bytes, compatibility, limits~) catch {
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
pub fn save_jit_cache(
  cache_file : String,
  artifact : @artifact.Artifact,
) -> Result[Unit, String] {
  let bytes = @artifact.encode(artifact) catch {
    err => return Err("\{Repr(err)}")
  }
  // Publish a complete artifact in one rename so another process can read it
  // while this process is compiling or writing the same key.
  let path = @path.Path(cache_file)
  let directory = path.dirname().to_string()
  if !(@fs.is_dir(directory) catch { _ => false }) {
    return Err("could not open cache directory")
  }
  guard @env.rand(16) is Some(nonce) else {
    return Err("could not generate temporary cache filename")
  }
  let temp_name = ".wasmoon-\{cache_digest_hex(nonce)}.tmp"
  let temp_path = "\{directory}/\{temp_name}"
  let file = @fs.create(temp_path, allow_existing=false, permission=0o600) catch {
    err => return Err(err.to_string())
  }
  defer (@fs.remove_file(temp_path) catch { _ => () })
  {
    defer file.close()
    file.write(bytes) catch {
      err => return Err(err.to_string())
    }
  }
  guard @platform.atomic_replace_file(temp_path, cache_file) else {
    return Err("could not publish cache entry")
  }
  Ok(())
}
