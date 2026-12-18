///|
let native_codegen_revision : String = @compiler.codegen_revision(
  codegen_layout(),
)

///|
pub fn artifact_compatibility(
  manifest : @artifact.CompatibilityManifest,
  available_cpu_features~ : Array[@artifact.CpuFeature],
  runtime_symbols~ : Array[@native.ExternalSymbol],
  data_symbols~ : Array[@native.DataSymbol],
) -> ArtifactCompatibility {
  {
    target: manifest.target,
    available_cpu_features: available_cpu_features.copy(),
    jit_abi_version: WASMOON_JIT_ABI_VERSION,
    codegen_revision: native_codegen_revision,
    module_identity: manifest.module_identity,
    policy: manifest.policy,
    context_shape: manifest.context_shape,
    runtime_symbols: runtime_symbols.copy(),
    data_symbols: data_symbols.copy(),
  }
}

///|
/// Verification uses the same helper names for every image. The compatibility
/// constructor copies this list before exposing it to callers.
let runtime_symbol_names : Array[@native.ExternalSymbol] = wasmoon_runtime_external_symbols()

///|
pub fn jit_artifact_compatibility(
  manifest : @artifact.CompatibilityManifest,
) -> ArtifactCompatibility {
  artifact_compatibility(
    manifest,
    available_cpu_features=if manifest.required_cpu_features.is_empty() {
      []
    } else {
      host_cpu_features()
    },
    runtime_symbols=runtime_symbol_names,
    data_symbols=[],
  )
}

///|
/// Verify a freshly compiled v15 artifact before executable installation.
pub fn verify_compiled_jit_artifact(
  artifact : @artifact.Artifact,
) -> LoadedArtifact raise ArtifactLoadError {
  verify_artifact(artifact, jit_artifact_compatibility(artifact.manifest))
}
