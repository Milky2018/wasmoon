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
  let temp_path = "\{directory}/.wasmoon-\{cache_digest_hex(nonce)}.tmp"
  let file = @fs.create(temp_path, allow_existing=false, permission=0o600) catch {
    err => return Err(err.to_string())
  }
  defer (@fs.remove(temp_path) catch { _ => () })
  {
    defer file.close()
    file.write(bytes) catch {
      err => return Err((err : Error).to_string())
    }
  }
  @fs.rename(temp_path, cache_file, replace=true) catch {
    err => return Err(err.to_string())
  }
  Ok(())
}
