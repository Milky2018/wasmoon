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
/// A verified image. In a file-backed image, all functions
/// reside only in the file until explicitly requested through artifact().
pub struct LoadedArtifact {
  metadata : @artifact.Artifact
  file : @jit_ffi.CodeFile?
  layout : @artifact.ImageLayout
  context_layout : @context_layout.ContextLayout?
  code_objects : Array[@code_object.UnlinkedCodeObject]
  priv cold_digest_state : Ref[Result[Unit, @artifact.ArtifactDecodeError]?]
}

///|
/// Verify the SHA-256 integrity digest of a mapped `.cwasm` file's cold
/// diagnostic section once on demand before trusting any cold slice.
pub fn LoadedArtifact::verify_cold_diagnostics(
  self : LoadedArtifact,
) -> Unit raise @artifact.ArtifactDecodeError {
  guard self.file is Some(file) else { return }
  match self.cold_digest_state.val {
    Some(Ok(_)) => return
    Some(Err(err)) => raise err
    None => ()
  }
  let result : Result[Unit, @artifact.ArtifactDecodeError] = Ok(
    @artifact.verify_cold_sources_digest(self.layout, (offset, count) => {
      file.read(offset, count)
    }),
  ) catch {
    err => Err(err)
  }
  self.cold_digest_state.val = Some(result)
  if result is Err(err) {
    raise err
  }
}

///|
/// Materialize file-backed code and cold source diagnostics for callers that
/// inspect or re-encode the complete artifact.
pub fn LoadedArtifact::artifact(self : LoadedArtifact) -> @artifact.Artifact {
  guard self.file is Some(file) else { return self.metadata }
  let start = file.size().to_int() - self.layout.size
  let functions = self.metadata.functions.mapi((i, f) => {
    let bytes = file.read_code(
      start + self.layout.offsets[i],
      self.layout.body_lengths[i],
    )
    let (sources, traps, safepoints, unwind) = self.load_cold_function_diagnostics(
      i,
    )
    {
      ..f,
      code: Array::from_fixed_array(bytes),
      sources,
      traps,
      safepoints,
      unwind,
    }
  })
  { ..self.metadata, functions, }
}

///|
/// Lazily decode and bounds-verify the complete cold diagnostic slice
/// (`sources`, `traps`, `safepoints`, `unwind`) for one function slot.
pub fn LoadedArtifact::load_cold_function_diagnostics(
  self : LoadedArtifact,
  slot : Int32,
) -> (
  Array[@code_object.SourceSite],
  Array[@code_object.TrapSite],
  Array[@code_object.SafepointSite],
  Array[@code_object.UnwindDirective],
) {
  guard slot >= 0 && slot < self.metadata.functions.length() else {
    return ([], [], [], [])
  }
  let f = self.metadata.functions[slot]
  guard self.file is Some(file) else {
    return (
      f.sources.copy(),
      f.traps.copy(),
      f.safepoints.copy(),
      f.unwind.copy(),
    )
  }
  if slot >= self.layout.cold_slices.length() ||
    self.layout.cold_slices[slot].length <= 0 {
    return ([], [], f.safepoints.copy(), [])
  }
  self.verify_cold_diagnostics() catch {
    _ => return ([], [], f.safepoints.copy(), [])
  }
  let slice = self.layout.cold_slices[slot]
  let cold_raw = file.read(
    self.layout.hot_metadata_size + slice.offset,
    slice.length,
  )
  @artifact.decode_cold_function_diagnostics(
    cold_raw,
    slice.source_count,
    slice.trap_count,
    slice.unwind_count,
    self.layout.source_files,
    f.safepoints,
  ) catch {
    _ => ([], [], f.safepoints.copy(), [])
  }
}

///|
/// Lazily decode and bounds-verify the `SourceSite` table for a single function
/// slot from the mapped `.cwasm` file's cold diagnostic section.
pub fn LoadedArtifact::load_cold_function_sources(
  self : LoadedArtifact,
  slot : Int32,
) -> Array[@code_object.SourceSite] {
  guard slot >= 0 && slot < self.metadata.functions.length() else { return [] }
  guard self.file is Some(file) else {
    return self.metadata.functions[slot].sources.copy()
  }
  if slot >= self.layout.cold_slices.length() ||
    self.layout.cold_slices[slot].length <= 0 ||
    self.layout.cold_slices[slot].source_count <= 0 {
    return []
  }
  self.verify_cold_diagnostics() catch {
    _ => return []
  }
  let slice = self.layout.cold_slices[slot]
  let raw = file.read(
    self.layout.hot_metadata_size + slice.offset,
    slice.length,
  )
  let sources = @artifact.decode_cold_source_sites_only(
    raw,
    slice.source_count,
    self.layout.source_files,
  ) catch {
    _ => return []
  }
  let valid = try {
    @code_object.verify_sources(
      self.metadata.manifest.target.architecture,
      self.layout.body_lengths[slot],
      sources,
    )
    true
  } catch {
    _ => false
  }
  if valid {
    sources
  } else {
    []
  }
}

///|
pub fn LoadedArtifact::code_objects(
  self : LoadedArtifact,
) -> Array[@code_object.UnlinkedCodeObject] {
  if self.file is Some(_) {
    build_verified_code_objects(self.artifact()) catch {
      _ => []
    }
  } else {
    self.code_objects.copy()
  }
}

///|
/// Make an independently editable inspection copy. The verified code objects
/// already own their byte and metadata arrays.
pub fn LoadedArtifact::snapshot(self : LoadedArtifact) -> LoadedArtifact {
  let source = self.metadata
  let imports = source.imports.map(i => {
    ..i,
    signature: Signature(i.signature.params, i.signature.results),
  })
  let functions = source.functions.map(f => {
    let signature = f.identity.signature
    {
      ..f,
      identity: {
        ..f.identity,
        signature: Signature(signature.params, signature.results),
      },
      code: f.code.copy(),
      relocations: f.relocations.copy(),
      sources: f.sources.copy(),
      traps: f.traps.copy(),
      safepoints: f.safepoints.map(site => {
        SafepointSite(
          site.offset,
          site.kind,
          site.roots,
          source?=site.source,
          stack_map?=site.stack_map,
        )
      }),
      unwind: f.unwind.copy(),
    }
  })
  let manifest = {
    ..source.manifest,
    required_cpu_features: source.manifest.required_cpu_features.copy(),
  }
  {
    ..self,
    metadata: { manifest, imports, functions, },
    layout: self.layout.copy(),
    code_objects: self.code_objects.copy(),
    cold_digest_state: Ref(self.cold_digest_state.val),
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
  let max_slots = limits.max_function_slots
  let mut max_dense_idx = -1
  for import_ in decoded.imports {
    let idx = import_.function_index
    if idx >= 0 && idx < max_slots && idx > max_dense_idx {
      max_dense_idx = idx
    }
    if @artifact.parse_default_wasm_func_symbol(import_.symbol.name)
      is Some(sym_idx) &&
      sym_idx < max_slots &&
      sym_idx > max_dense_idx {
      max_dense_idx = sym_idx
    }
  }
  for function in decoded.functions {
    let idx = function.identity.function_index
    if idx >= 0 && idx < max_slots && idx > max_dense_idx {
      max_dense_idx = idx
    }
    if @artifact.parse_default_wasm_func_symbol(function.identity.symbol.name)
      is Some(sym_idx) &&
      sym_idx < max_slots &&
      sym_idx > max_dense_idx {
      max_dense_idx = sym_idx
    }
  }
  let slot_occupied = 1
  let slot_default_import = 2
  let slot_default_code = 4
  let slot_seen_symbol = 8
  let slot_any_seen_import_sym = slot_default_import | slot_seen_symbol
  let slot_any_code_target = slot_default_import | slot_default_code
  let slot_states : FixedArray[Byte] = if max_dense_idx >= 0 {
    FixedArray::make(max_dense_idx + 1, b'\x00')
  } else {
    []
  }
  let custom_import_symbols : @hashset.HashSet[String] = HashSet([])
  for import_ in decoded.imports {
    let idx = import_.function_index
    if idx < 0 || idx >= max_slots {
      raise InvalidFunctionIndex(index=idx)
    }
    let state = slot_states[idx].to_int()
    if (state & slot_occupied) != 0 {
      raise DuplicateFunctionIndex(index=idx)
    }
    slot_states[idx] = (state | slot_occupied).to_byte()
    let sym_name = import_.symbol.name
    if sym_name.is_empty() {
      raise DuplicateSymbol(name=sym_name)
    }
    match @artifact.parse_default_wasm_func_symbol(sym_name) {
      Some(sym_idx) if sym_idx <= max_dense_idx => {
        let sym_state = slot_states[sym_idx].to_int()
        if (sym_state & slot_any_seen_import_sym) != 0 {
          raise DuplicateSymbol(name=sym_name)
        }
        slot_states[sym_idx] = (sym_state | slot_any_seen_import_sym).to_byte()
      }
      _ =>
        if !custom_import_symbols.insert_and_check(sym_name) {
          raise DuplicateSymbol(name=sym_name)
        }
    }
  }
  // Index forward code targets upfront while preserving exact sequential diagnostics.
  let custom_code_symbols : @hashset.HashSet[String] = HashSet([])
  for function in decoded.functions {
    let sym_name = function.identity.symbol.name
    match @artifact.parse_default_wasm_func_symbol(sym_name) {
      Some(sym_idx) if sym_idx <= max_dense_idx => {
        let sym_state = slot_states[sym_idx].to_int()
        slot_states[sym_idx] = (sym_state | slot_default_code).to_byte()
      }
      _ => custom_code_symbols.insert(sym_name)
    }
  }
  // Single-function images often have no helper calls. Avoid constructing
  // the full runtime symbol index until an external relocation needs it.
  let mut runtime_symbols : @hashset.HashSet[String]? = None
  let data_symbols = @hashset.HashSet::from_iter(
    expected.data_symbols.iter().map(symbol => symbol.name),
  )
  let seen_custom_symbols = custom_import_symbols.copy()
  for function in decoded.functions {
    let idx = function.identity.function_index
    if idx < 0 || idx >= max_slots {
      raise InvalidFunctionIndex(index=idx)
    }
    let state = slot_states[idx].to_int()
    if (state & slot_occupied) != 0 {
      raise DuplicateFunctionIndex(index=idx)
    }
    slot_states[idx] = (state | slot_occupied).to_byte()
    let sym_name = function.identity.symbol.name
    if sym_name.is_empty() {
      raise DuplicateSymbol(name=sym_name)
    }
    match @artifact.parse_default_wasm_func_symbol(sym_name) {
      Some(sym_idx) if sym_idx <= max_dense_idx => {
        let sym_state = slot_states[sym_idx].to_int()
        if (sym_state & slot_seen_symbol) != 0 {
          raise DuplicateSymbol(name=sym_name)
        }
        slot_states[sym_idx] = (sym_state | slot_seen_symbol).to_byte()
      }
      _ =>
        if !seen_custom_symbols.insert_and_check(sym_name) {
          raise DuplicateSymbol(name=sym_name)
        }
    }
    for relocation in function.relocations {
      match relocation.target {
        Code(symbol) => {
          let ok = match @artifact.parse_default_wasm_func_symbol(symbol.name) {
            Some(sym_idx) if sym_idx <= max_dense_idx =>
              (slot_states[sym_idx].to_int() & slot_any_code_target) != 0
            _ =>
              custom_code_symbols.contains(symbol.name) ||
              custom_import_symbols.contains(symbol.name)
          }
          if !ok {
            raise UnknownSymbol(kind="code", name=symbol.name)
          }
        }
        External(symbol) => {
          let is_import = match
            @artifact.parse_default_wasm_func_symbol(symbol.name) {
            Some(sym_idx) if sym_idx <= max_dense_idx =>
              (slot_states[sym_idx].to_int() & slot_default_import) != 0
            _ => custom_import_symbols.contains(symbol.name)
          }
          if is_import {
            continue
          }
          let symbols = match runtime_symbols {
            Some(set) => set
            None => {
              let set = @hashset.HashSet::from_iter(
                expected.runtime_symbols.iter().map(s => s.name),
              )
              runtime_symbols = Some(set)
              set
            }
          }
          if !symbols.contains(symbol.name) {
            raise UnknownSymbol(kind="external", name=symbol.name)
          }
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
fn build_object(
  architecture : @code_object.Architecture,
  function : @artifact.FunctionCode,
) -> @code_object.UnlinkedCodeObject raise @code_object.CodeObjectVerifyError {
  @code_object.build(
    architecture,
    function.code,
    relocations=function.relocations,
    sources=function.sources,
    traps=function.traps,
    safepoints=function.safepoints,
    unwind=function.unwind,
  )
}

///|
fn build_verified_code_objects(
  decoded : @artifact.Artifact,
) -> Array[@code_object.UnlinkedCodeObject] raise @code_object.CodeObjectVerifyError {
  decoded.functions.map(f => {
    build_object(decoded.manifest.target.architecture, f)
  })
}

///|
fn verify_file(
  decoded : @artifact.Artifact,
  layout : @artifact.ImageLayout,
  file : @jit_ffi.CodeFile,
) -> Unit raise @code_object.CodeObjectVerifyError {
  let image = file.size().to_int() - layout.size
  for i, function in decoded.functions {
    let start = image + layout.offsets[i]
    @code_object.verify_range(
      decoded.manifest.target.architecture,
      layout.body_lengths[i],
      offset => file.word(start + offset),
      relocations=function.relocations,
      sources=function.sources,
      traps=function.traps,
      safepoints=function.safepoints,
      unwind=function.unwind,
    )
  }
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
  guard @artifact.image_layout(decoded.functions) is Some(layout) else {
    raise NativePreparationFailed(
      message="module code image exceeds the native size limit",
    )
  }
  verify_image(decoded, compatibility, layout, None, limits)
}

///|
/// Reassemble selected tiered bodies with their current imports. Only the
/// immutable objects supply executable bytes and their associated metadata.
/// Recheck the new image's symbols, compatibility, sizes and entry offsets.
pub fn assemble_tiered_image(
  image : @artifact.Artifact,
  compatibility : ArtifactCompatibility,
  bodies : Map[Int32, @code_object.UnlinkedCodeObject],
) -> LoadedArtifact raise ArtifactLoadError {
  let arch = image.manifest.target.architecture
  let objects = Array(capacity=image.functions.length())
  let functions = image.functions.map(f => {
    let object = match bodies.get(f.identity.function_index) {
      Some(obj) => obj
      None =>
        build_object(arch, f) catch {
          err => raise CodeObjectInvalid(cause=err)
        }
    }
    guard object.architecture() == arch &&
      f.entry_offset >= 0 &&
      f.entry_offset < object.code_size() &&
      (arch != AArch64 || f.entry_offset % 4 == 0) else {
      raise NativePreparationFailed(message="incompatible tiered body")
    }
    objects.push(object)
    {
      ..f,
      code: object.code(),
      relocations: object.relocations(),
      sources: object.sources(),
      traps: object.traps(),
      safepoints: object.safepoints(),
      unwind: object.unwind(),
    }
  })
  let decoded = { ..image, functions, }
  guard @artifact.image_layout(functions) is Some(layout) else {
    raise NativePreparationFailed(
      message="module code image exceeds the native size limit",
    )
  }
  verify_image(
    decoded,
    compatibility,
    layout,
    None,
    @artifact.DecodeLimits::default(),
    objects~,
  )
}

///|
fn verify_image(
  decoded : @artifact.Artifact,
  expected : ArtifactCompatibility,
  layout : @artifact.ImageLayout,
  file : @jit_ffi.CodeFile?,
  limits : @artifact.DecodeLimits,
  objects? : Array[@code_object.UnlinkedCodeObject],
) -> LoadedArtifact raise ArtifactLoadError {
  verify_artifact_compatibility(decoded, expected) catch {
    error => raise Incompatible(cause=error)
  }
  verify_artifact_identities(decoded, expected, limits~) catch {
    error => raise Incompatible(cause=error)
  }
  let code_objects = try {
    if file is Some(file) {
      verify_file(decoded, layout, file)
      []
    } else if objects is Some(verified) {
      verified
    } else {
      build_verified_code_objects(decoded)
    }
  } catch {
    error => raise CodeObjectInvalid(cause=error)
  }
  {
    metadata: decoded,
    file,
    layout,
    code_objects,
    context_layout: @context_layout.ContextLayout::new(
      decoded.manifest.context_shape,
    ),
    cold_digest_state: Ref(None),
  }
}

///|
/// Pin one immutable cache file for validation and private executable views.
/// Missing files are cache misses. Invalid files follow the normal decode path.
pub fn load_artifact_file(
  path : String,
  compatibility : ArtifactCompatibility,
  materialize~ : Bool = false,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> LoadedArtifact? raise ArtifactLoadError {
  if path.contains("\u0000") {
    return None
  }
  let file = @jit_ffi.CodeFile::open(path, limits.max_artifact_bytes)
  if !file.available() {
    return None
  }
  if materialize {
    let (decoded, layout) = @artifact.decode_tiered_image(
      file.read(0, file.size().to_int()),
      limits~,
    ) catch {
      error => raise DecodeFailed(cause=error)
    }
    return Some(verify_image(decoded, compatibility, layout, None, limits))
  }
  let (decoded, layout) = @artifact.decode_mapped(
    file.size(),
    (offset, count) => file.read(offset, count),
    limits~,
  ) catch {
    error => raise DecodeFailed(cause=error)
  }
  Some(verify_image(decoded, compatibility, layout, Some(file), limits))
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
