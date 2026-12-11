///|
/// Host and module contract used to accept or reject a decoded artifact.
#derive(Eq, Debug)
pub(all) struct ArtifactCompatibility {
  target : @artifact.TargetSpec
  available_cpu_features : Array[@artifact.CpuFeature]
  jit_abi_version : Int32
  codegen_revision : String
  module_identity : @artifact.ModuleIdentity
  context_shape : @context_layout.ContextShape
  policy : @artifact.CompilationPolicy
  runtime_symbols : Array[@native.ExternalSymbol]
  data_symbols : Array[@native.DataSymbol]
}

///|
#derive(Eq, Debug)
pub suberror ArtifactIncompatible {
  TargetMismatch(
    expected~ : @artifact.TargetSpec,
    actual~ : @artifact.TargetSpec,
  )
  InvalidFunctionIndex(index~ : Int32)
  ContextLayoutMismatch
  MissingCpuFeature(name~ : String)
  DuplicateCpuFeature(name~ : String)
  JitAbiVersionMismatch(expected~ : Int32, actual~ : Int32)
  CodegenRevisionMismatch(expected~ : String, actual~ : String)
  ModuleIdentityMismatch(
    expected~ : @artifact.ModuleIdentity,
    actual~ : @artifact.ModuleIdentity,
  )
  CompilationPolicyMismatch(
    expected~ : @artifact.CompilationPolicy,
    actual~ : @artifact.CompilationPolicy,
  )
  DuplicateFunctionIndex(index~ : Int32)
  DuplicateSymbol(name~ : String)
  UnknownSymbol(kind~ : String, name~ : String)
}

///|
#derive(Eq, Debug)
pub suberror ArtifactLoadError {
  NativePreparationFailed(message~ : String)
  DecodeFailed(cause~ : @artifact.ArtifactDecodeError)
  Incompatible(cause~ : ArtifactIncompatible)
  CodeObjectInvalid(cause~ : @code_object.CodeObjectVerifyError)
}

///|
/// Report a checked failure while preparing native metadata for verified input.
pub fn ArtifactLoadError::native_preparation_failed(
  message : String,
) -> ArtifactLoadError {
  NativePreparationFailed(message~)
}

///|
/// A decoded artifact whose manifest and every code object have been checked.
pub struct LoadedArtifact {
  artifact : @artifact.Artifact
  context_layout : @context_layout.ContextLayout?
  code_objects : Array[@code_object.UnlinkedCodeObject]
}

///|
pub fn LoadedArtifact::code_objects(
  self : LoadedArtifact,
) -> Array[@code_object.UnlinkedCodeObject] {
  self.code_objects.copy()
}

///|
/// Make an independently editable inspection copy. The verified code objects
/// already own their byte and metadata arrays.
pub fn LoadedArtifact::snapshot(self : LoadedArtifact) -> LoadedArtifact {
  let source = self.artifact
  let imports = source.imports.map(i => {
    ..i,
    signature: Signature(i.signature.params, i.signature.results),
  })
  let functions = source.functions.mapi((index, f) => {
    let object = self.code_objects[index]
    let signature = f.identity.signature
    {
      ..f,
      identity: {
        ..f.identity,
        signature: Signature(signature.params, signature.results),
      },
      code: object.code(),
      relocations: object.relocations(),
      sources: object.sources(),
      traps: object.traps(),
      safepoints: object.safepoints(),
      unwind: object.unwind(),
    }
  })
  let manifest = {
    ..source.manifest,
    required_cpu_features: source.manifest.required_cpu_features.copy(),
  }
  {
    ..self,
    artifact: { manifest, imports, functions, },
    code_objects: self.code_objects.copy(),
  }
}

///|
fn contains_cpu_feature(
  features : Array[@artifact.CpuFeature],
  name : String,
) -> Bool {
  features.any(fn(feature) { feature.name == name })
}

///|
fn verify_artifact_compatibility(
  decoded : @artifact.Artifact,
  expected : ArtifactCompatibility,
) -> Unit raise ArtifactIncompatible {
  let manifest = decoded.manifest
  if manifest.context_shape != expected.context_shape ||
    (
      manifest.context_shape != Legacy &&
      manifest.context_shape.descriptor() is None
    ) {
    raise ContextLayoutMismatch
  }
  if manifest.target != expected.target {
    raise TargetMismatch(expected=expected.target, actual=manifest.target)
  }
  let required_feature_names : Array[String] = []
  for feature in manifest.required_cpu_features {
    if required_feature_names.contains(feature.name) {
      raise DuplicateCpuFeature(name=feature.name)
    }
    required_feature_names.push(feature.name)
    if !contains_cpu_feature(expected.available_cpu_features, feature.name) {
      raise MissingCpuFeature(name=feature.name)
    }
  }
  if manifest.jit_abi_version != expected.jit_abi_version {
    raise JitAbiVersionMismatch(
      expected=expected.jit_abi_version,
      actual=manifest.jit_abi_version,
    )
  }
  if manifest.codegen_revision != expected.codegen_revision {
    raise CodegenRevisionMismatch(
      expected=expected.codegen_revision,
      actual=manifest.codegen_revision,
    )
  }
  if manifest.module_identity != expected.module_identity {
    raise ModuleIdentityMismatch(
      expected=expected.module_identity,
      actual=manifest.module_identity,
    )
  }
  if manifest.policy != expected.policy {
    raise CompilationPolicyMismatch(
      expected=expected.policy,
      actual=manifest.policy,
    )
  }
}

///|
fn verify_artifact_identities(
  decoded : @artifact.Artifact,
  expected : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> Unit raise ArtifactIncompatible {
  let slots = (limits.max_imports.to_int64() + limits.max_functions.to_int64()).min(
    2147483647L,
  )
  let function_indices : @hashset.HashSet[Int32] = HashSet([])
  let import_symbols : @hashset.HashSet[String] = HashSet([])
  for import_ in decoded.imports {
    if import_.function_index < 0 || import_.function_index.to_int64() >= slots {
      raise InvalidFunctionIndex(index=import_.function_index)
    }
    if !function_indices.insert_and_check(import_.function_index) {
      raise DuplicateFunctionIndex(index=import_.function_index)
    }
    if import_.symbol.name.is_empty() ||
      !import_symbols.insert_and_check(import_.symbol.name) {
      raise DuplicateSymbol(name=import_.symbol.name)
    }
  }
  // Index forward targets up front, but check identities and relocations in
  // the original order so malformed artifacts retain their first diagnostic.
  let code_symbols = @hashset.HashSet::from_iter(
    decoded.functions.iter().map(function => function.identity.symbol.name),
  )
  let runtime_symbols = @hashset.HashSet::from_iter(
    expected.runtime_symbols.iter().map(symbol => symbol.name),
  )
  let data_symbols = @hashset.HashSet::from_iter(
    expected.data_symbols.iter().map(symbol => symbol.name),
  )
  let symbols = import_symbols.copy()
  for function in decoded.functions {
    if function.identity.function_index < 0 ||
      function.identity.function_index.to_int64() >= slots {
      raise InvalidFunctionIndex(index=function.identity.function_index)
    }
    if !function_indices.insert_and_check(function.identity.function_index) {
      raise DuplicateFunctionIndex(index=function.identity.function_index)
    }
    if function.identity.symbol.name.is_empty() ||
      !symbols.insert_and_check(function.identity.symbol.name) {
      raise DuplicateSymbol(name=function.identity.symbol.name)
    }
    for relocation in function.relocations {
      match relocation.target {
        Code(symbol) =>
          if !code_symbols.contains(symbol.name) &&
            !import_symbols.contains(symbol.name) {
            raise UnknownSymbol(kind="code", name=symbol.name)
          }
        External(symbol) =>
          if !import_symbols.contains(symbol.name) &&
            !runtime_symbols.contains(symbol.name) {
            raise UnknownSymbol(kind="external", name=symbol.name)
          }
        Data(symbol) =>
          if !data_symbols.contains(symbol.name) {
            raise UnknownSymbol(kind="data", name=symbol.name)
          }
      }
    }
  }
}

///|
fn build_verified_code_objects(
  decoded : @artifact.Artifact,
) -> Array[@code_object.UnlinkedCodeObject] raise @code_object.CodeObjectVerifyError {
  let code_objects : Array[@code_object.UnlinkedCodeObject] = []
  for function in decoded.functions {
    code_objects.push(
      @code_object.build(
        decoded.manifest.target.architecture,
        function.code,
        relocations=function.relocations,
        sources=function.sources,
        traps=function.traps,
        safepoints=function.safepoints,
        unwind=function.unwind,
      ),
    )
  }
  code_objects
}

///|
/// Check compatibility and reconstruct verified unlinked code objects from an
/// in-memory artifact produced by the live compiler.
///
/// No symbol is resolved and no executable memory is allocated or published.
pub fn verify_artifact(
  decoded : @artifact.Artifact,
  compatibility : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact raise ArtifactLoadError {
  verify_artifact_compatibility(decoded, compatibility) catch {
    error => raise Incompatible(cause=error)
  }
  verify_artifact_identities(decoded, compatibility, limits~) catch {
    error => raise Incompatible(cause=error)
  }
  let code_objects = build_verified_code_objects(decoded) catch {
    error => raise CodeObjectInvalid(cause=error)
  }
  {
    artifact: decoded,
    code_objects,
    context_layout: @context_layout.ContextLayout::new(
      decoded.manifest.context_shape,
    ),
  }
}

///|
/// Decode, check compatibility, and reconstruct verified unlinked code objects.
///
/// Decoded and live artifacts converge on `verify_artifact`, before the shared
/// installer resolves any symbol or allocates executable memory.
pub fn load_artifact(
  bytes : Bytes,
  compatibility : ArtifactCompatibility,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact raise ArtifactLoadError {
  let decoded = @artifact.decode(bytes, limits~) catch {
    error => raise DecodeFailed(cause=error)
  }
  verify_artifact(decoded, compatibility, limits~)
}
