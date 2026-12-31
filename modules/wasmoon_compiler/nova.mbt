///|
priv struct NovaPromotionFrontend {
  translation_ctx : @wasm_frontend.TranslationContext
  validation_ctx : @wasm_milkir.WasmValidationContext
  inline_leaves : InlineLeaves
  immutable_tables : Map[Int32, Map[Int32, Int32]]
}

///|
/// Share the module snapshot across compilations. Build the optimizing
/// frontend only when the first function is promoted.
struct NovaCompiler {
  owner : Ref[Unit]
  validated : @validator.ValidatedModule
  is_lazy : Bool
  decoded_mask : FixedArray[Bool]
  sources_decoded_mask : FixedArray[Bool]
  collect_lazy_sources : Bool
  context : @nova.Context
  imports : Array[@artifact.ImportIdentity]
  manifest : @artifact.CompatibilityManifest
  actual_memory_max : Int32?
  subtype_reason : String?
  closed_table : Bool
  source_digest : @lazy.Lazy[@artifact.Digest]?
  formbt : Bool
  sources : Array[Array[@types.InstructionSource]]
  osr : Map[(Int32, Int32), @types.FuncType]
  mut frontend : NovaPromotionFrontend?
}

///|
pub fn NovaCompiler::prepare(
  validated : @validator.ValidatedModule,
  target : NativeTarget,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  actual_memory_max~ : Int32? = None,
  force_subtype_indirect_check~ : Bool? = Some(true),
  closed_table~ : Bool = false,
) -> NovaCompiler raise JITCompileError {
  let is_lazy = validated.has_lazy_bodies()
  let local_count = validated.local_function_count()
  let collect_lazy_sources = validated.has_source_skeleton() &&
    instruction_sources.is_empty()
  let lazy_sources : Array[Array[@types.InstructionSource]] = if collect_lazy_sources {
    Array::make(local_count, [])
  } else {
    instruction_sources
  }
  let (mod_, sources, decoded_mask, sources_decoded_mask) = if is_lazy {
    let empty_code : @types.FunctionCode = { locals: [], body: [], }
    let header = validated.header_snapshot()
    let lazy_mod : @types.Module = {
      ..header,
      codes: Array::make(local_count, empty_code),
    }
    (
      lazy_mod,
      lazy_sources,
      FixedArray::make(local_count, false),
      FixedArray::make(local_count, !collect_lazy_sources),
    )
  } else {
    (
      validated.snapshot(),
      lazy_sources,
      FixedArray::make(local_count, true),
      FixedArray::make(local_count, !collect_lazy_sources),
    )
  }
  let imports = []
  let sig_by_type : FixedArray[@native.Signature?] = FixedArray::make(
    mod_.types.length(),
    None,
  )
  fn signature_for_type(type_idx : Int32) -> @native.Signature {
    if type_idx >= 0 &&
      type_idx < sig_by_type.length() &&
      sig_by_type[type_idx] is Some(cached) {
      return cached
    }
    let sig = wasm_function_signature(mod_.validated_func_type_at(type_idx))
    if type_idx >= 0 && type_idx < sig_by_type.length() {
      sig_by_type[type_idx] = Some(sig)
    }
    sig
  }
  for imp in mod_.imports {
    match imp.desc {
      Func(t) => {
        let ft = mod_.validated_func_type_at(t)
        let id = wasm_import_identity(
          imports.length(),
          imp.mod_name,
          imp.name,
          ft,
        )
        imports.push(id)
      }
      _ => ()
    }
  }
  let signatures = Array(capacity=imports.length() + mod_.funcs.length())
  for imp in imports {
    signatures.push(imp.signature)
  }
  for t in mod_.funcs {
    signatures.push(signature_for_type(t))
  }
  let shape = context_shape(mod_)
  let layout = shaped_vmcontext_layout(shape)
  let (abi, os) = (wasm_internal_abi(target), cross_compilation_abi()) catch {
    e => raise TargetFailed(e.to_string())
  }
  let poll = if enable_cancellation {
    Some(@native.ExternalSymbol(wasm_runtime_symbols().symbol_name(CancelPoll)))
  } else {
    None
  }
  let context = @nova.Context::new(
    mod_,
    signatures,
    abi,
    arm=target is AArch64,
    imports=imports.length(),
    poll~,
    memory0_offset=layout.memory0_offset,
    memory0_base_offset=layout.memory0_base_offset,
    memories_offset=layout.memories_offset,
    table_sizes_offset=layout.table_sizes_offset,
    globals_offset=layout.globals_offset,
    inline_globals_offset=layout.inline_globals_offset,
    global_value_stride=layout.global_value_stride,
    symbols=wasm_runtime_symbols(),
    signature=wasm_function_signature,
    canonical=nan_canonicalization,
  )
  // In-memory installation needs the ABI and policy, but no binary identity.
  let (subtype_reason, effective_closed_table, module_identity, policy) = nova_manifest_inputs(
    mod_,
    b"",
    actual_memory_max~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  )
  let manifest = build_artifact_manifest(
    target,
    os,
    module_identity~,
    context_shape=shape,
    policy~,
  )
  {
    owner: Ref(()),
    validated,
    is_lazy,
    decoded_mask,
    sources_decoded_mask,
    collect_lazy_sources,
    context,
    imports,
    manifest,
    actual_memory_max,
    subtype_reason,
    closed_table: effective_closed_table,
    source_digest: source_module.map(bytes => {
      Lazy(() => { bytes: @sha256.sha256(bytes), })
    }),
    formbt,
    sources,
    frontend: None,
    osr: {},
  }
}

///|
pub fn NovaCompiler::uses_subtype_indirect_check(self : NovaCompiler) -> Bool {
  self.subtype_reason is Some(_)
}

///|
fn NovaCompiler::ensure_body_decoded(
  self : NovaCompiler,
  body_index : Int32,
) -> Array[@types.InstructionSource] raise JITCompileError {
  if body_index >= 0 &&
    body_index < self.decoded_mask.length() &&
    (!self.decoded_mask[body_index] || !self.sources_decoded_mask[body_index]) {
    let (code, src, _, _) = self.validated.function_with_sources_checked(
      body_index,
      capture_sources=self.collect_lazy_sources,
    ) catch {
      err => raise ValidationFailed(@validator.format_validation_error(err))
    }
    self.context.module_.codes[body_index] = code
    if self.collect_lazy_sources && !src.is_empty() {
      self.sources[body_index] = src[:].to_owned()
    }
    self.decoded_mask[body_index] = true
    self.sources_decoded_mask[body_index] = true
  }
  self.sources.get(body_index).unwrap_or([])
}

///|
/// Unlinked single-function compilation result avoiding transient `Artifact`
/// and `FunctionCode` wrapping on the lazy installation hot path.
pub struct CompiledNovaBody {
  function_index : Int32
  conditional_paths : Int32
  entry_offset : Int32
  frame_size : Int32
  object : @code_object.UnlinkedCodeObject
  priv owner : Ref[Unit]
  priv promoted : (@artifact.CompatibilityManifest, @artifact.FunctionCode)?
}

///|
/// Export with the compiler that produced this body. Its manifest and
/// dependency identities must describe the same module as the machine code.
pub fn CompiledNovaBody::to_artifact(
  self : CompiledNovaBody,
  compiler : NovaCompiler,
) -> @artifact.Artifact raise JITCompileError {
  guard physical_equal(self.owner, compiler.owner) else {
    raise LoweringFailed(
      self.function_index,
      "Nova body belongs to another compiler",
    )
  }
  let (manifest, code) = self.promoted.unwrap_or_else(() => {
    let code = artifact_function_from_code_object(
      self.object,
      frame_size=self.frame_size,
      function_index=self.function_index,
      signature=compiler.context.signatures[self.function_index],
    )
    (compiler.entry_manifest(), { ..code, entry_offset: self.entry_offset, })
  })
  compiler.entry_from_code(compiler.with_source_digest(manifest), code)
}

///|
fn NovaCompiler::compile_raw_object(
  self : NovaCompiler,
  index : Int32,
  budget~ : Int32? = None,
  mutable_callee~ : ((Int32) -> Bool)? = None,
) -> ((@code_object.UnlinkedCodeObject, Int32), Int32) raise JITCompileError {
  let body_index = index - self.imports.length()
  let transient = self.is_lazy &&
    body_index >= 0 &&
    body_index < self.decoded_mask.length() &&
    !self.decoded_mask[body_index]
  let flat = if transient && self.collect_lazy_sources {
    self.validated.prevalidated_flat_body(body_index) catch {
      err => raise ValidationFailed(@validator.format_validation_error(err))
    }
  } else {
    None
  }
  let sources = if flat is Some(_) {
    []
  } else if transient {
    let (code, src, _, _) = self.validated.function_with_sources_checked(
      body_index,
      capture_sources=self.collect_lazy_sources,
      retain=false,
    ) catch {
      err => raise ValidationFailed(@validator.format_validation_error(err))
    }
    self.context.module_.codes[body_index] = code
    // Component callers already supplied offsets. A transient decode only
    // collects its own sources when no external map was provided.
    if !self.collect_lazy_sources {
      self.sources.get(body_index).unwrap_or([])
    } else if src.is_empty() {
      []
    } else {
      src[:].to_owned()
    }
  } else {
    self.ensure_body_decoded(body_index)
  }
  defer (if transient && flat is None {
    self.context.module_.codes[body_index] = { locals: [], body: [], }
  })
  self.context.compile_body(
    index,
    budget~,
    mutable_callee~,
    sources~,
    flat~,
    osr=Some(self.osr),
  ) catch {
    @nova.ExperimentalInstruction(ordinal, op) =>
      raise NovaExperimental(
        index,
        "Nova: instruction \{ordinal}: experimental instruction \{op}",
      )
    e => raise LoweringFailed(index, "Nova: \{e}")
  }
}

///|
/// An initial budget enables VMContext-relative heat accounting.
pub fn NovaCompiler::compile_function(
  self : NovaCompiler,
  index : Int32,
  budget~ : Int32? = None,
  mutable_callee~ : ((Int32) -> Bool)? = None,
) -> @artifact.FunctionCode raise JITCompileError {
  let ((object, frame_size), _) = self.compile_raw_object(
    index,
    budget~,
    mutable_callee~,
  )
  artifact_function_from_code_object(
    object,
    frame_size~,
    function_index=index,
    signature=self.context.signatures[index],
  )
}

///|
fn NovaCompiler::with_source_digest(
  self : NovaCompiler,
  manifest : @artifact.CompatibilityManifest,
) -> @artifact.CompatibilityManifest {
  guard self.source_digest is Some(digest) else { return manifest }
  {
    ..manifest,
    module_identity: {
      ..manifest.module_identity,
      source_digest: digest.force(),
    },
  }
}

///|
/// Entry stubs for in-memory binding only. This image has no binary identity.
pub fn NovaCompiler::runtime_entry_image(
  self : NovaCompiler,
) -> @artifact.Artifact {
  { manifest: self.manifest, imports: self.imports, functions: [], }
}

///|
pub fn NovaCompiler::cached_module_summary(
  self : NovaCompiler,
) -> @artifact.ModuleCacheSummary? {
  guard self.validated.cached_compilation_summary() is Some((units, depth)) else {
    return None
  }
  Some(
    ModuleCacheSummary(
      required_wasm_features=self.validated.required_feature_bits(),
      compilation_units=units,
      max_compilation_depth=depth,
      uses_continuation_gc_storage=self.validated.uses_continuation_gc_storage(),
    ),
  )
}

///|
fn nova_manifest_inputs(
  mod_ : @types.Module,
  source_module : Bytes,
  actual_memory_max~ : Int32?,
  force_subtype_indirect_check~ : Bool?,
  enable_cancellation~ : Bool,
  nan_canonicalization~ : Bool,
  formbt~ : Bool,
  closed_table~ : Bool,
) -> (String?, Bool, @artifact.ModuleIdentity, @artifact.CompilationPolicy) {
  let subtype_reason = match force_subtype_indirect_check {
    Some(true) => Some("tiered")
    Some(false) => None
    None => module_indirect_subtype_check_reason(mod_)
  }
  let effective_closed_table = closed_table && !mod_.tables.is_empty()
  let semantic_features = if actual_memory_max is None &&
    subtype_reason is Some(_) &&
    !effective_closed_table {
    nova_semantic_feature_bytes(formbt~)
  } else {
    jit_semantic_feature_bytes(
      actual_memory_max,
      subtype_reason is Some(_),
      AllFunctions,
      formbt~,
      closed_table=effective_closed_table,
    )
  }
  let identity = artifact_module_identity(
    "nova", source_module, semantic_features,
  )
  let policy = jit_artifact_policy(enable_cancellation, nan_canonicalization~)
  (subtype_reason, effective_closed_table, identity, policy)
}

///|
pub fn build_nova_promotion_lookup_manifest_from_declarations(
  decl_mod : @types.Module,
  source_module : Bytes,
  actual_memory_max~ : Int32? = None,
  force_subtype_indirect_check~ : Bool? = Some(true),
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
) -> @artifact.CompatibilityManifest raise JitPipelineError {
  let target = host_native_target()
  let os = cross_compilation_abi()
  let (_, _, module_identity, base_policy) = nova_manifest_inputs(
    decl_mod,
    source_module,
    actual_memory_max~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
  )
  let policy = { ..base_policy, call_binding: StableEntry, }
  build_artifact_manifest(
    target,
    os,
    module_identity~,
    context_shape=context_shape(decl_mod),
    policy~,
    required_cpu_features=[],
  )
}

///|
pub fn NovaCompiler::entry_image(self : NovaCompiler) -> @artifact.Artifact {
  {
    ..self.runtime_entry_image(),
    manifest: self.with_source_digest(self.manifest),
  }
}

///|
/// Only an unchanged binary identifies reusable, ordinary MilkIR entries.
pub fn NovaCompiler::promotion_manifest(
  self : NovaCompiler,
) -> @artifact.CompatibilityManifest? {
  guard self.source_digest is Some(_) else { return None }
  Some(self.with_source_digest(self.entry_manifest()))
}

///|
fn NovaCompiler::entry_manifest(
  self : NovaCompiler,
) -> @artifact.CompatibilityManifest {
  let policy = { ..self.manifest.policy, call_binding: StableEntry, }
  { ..self.manifest, policy, required_cpu_features: [], }
}

///|
/// Compile one baseline, promoted, or OSR body directly into an unlinked code
/// object without building a full `Artifact` unless requested for caching.
pub fn NovaCompiler::compile_single_body(
  self : NovaCompiler,
  index : Int32,
  budget~ : Int32? = None,
  optimize~ : Bool = false,
  osr_ordinal~ : Int32 = 0,
  mutable_callee~ : ((Int32) -> Bool)? = None,
) -> CompiledNovaBody raise JITCompileError {
  let body_index = index - self.imports.length()
  guard body_index >= 0 && body_index < self.context.module_.codes.length() else {
    raise LoweringFailed(index, "expected a defined Nova function")
  }
  if osr_ordinal != 0 && (!optimize || !self.osr.contains((index, osr_ordinal))) {
    raise LoweringFailed(index, "invalid Nova OSR entry")
  }
  if !optimize {
    let ((object, frame_size), conditional_paths) = self.compile_raw_object(
      index,
      budget~,
      mutable_callee~,
    )
    return {
      function_index: index,
      conditional_paths,
      entry_offset: 0,
      frame_size,
      object,
      owner: self.owner,
      promoted: None,
    }
  }
  self.ensure_body_decoded(body_index) |> ignore
  let manifest = self.entry_manifest()
  let request : NovaPromotion = {
    body: body_index,
    nova: self,
    ordinal: osr_ordinal,
    emitted: None,
  }
  let plan : CompilationPlan = {
    code: self.context.module_,
    manifest,
    actual_memory_max: self.actual_memory_max,
    subtype_reason: self.subtype_reason,
    formbt: self.formbt,
    closed_table: self.closed_table,
    // The continuation has a private signature. Even when the ordinary
    // body is final, recursion must use the instance's normal call slot.
    mutable_callee: if osr_ordinal == 0 {
      mutable_callee
    } else {
      Some(i => i == index || (mutable_callee is Some(check) && check(i)))
    },
    promotion: Some(request),
    mask: None,
    count: 1,
  }
  let (image, _) = plan.compile(
    preparation_us=0L,
    debug=false,
    dump_on_trap=false,
    instruction_sources=self.sources,
    on_debug=None,
  )
  guard image.functions.length() == 1 &&
    image.functions[0].identity.function_index == index &&
    request.emitted is Some(emitted) else {
    raise LoweringFailed(index, "unexpected tier-up image")
  }
  let function = image.functions[0]
  // Only OSR appends an entry stub and needs a new verified object.
  let (code, object) = if osr_ordinal == 0 {
    (function, emitted)
  } else {
    let bytes = self.context.osr_code(
      index,
      function.identity.signature,
      function.code[:],
    ) catch {
      e => raise LoweringFailed(index, e.to_string())
    }
    let code = {
      ..function,
      entry_offset: function.code.length(),
      code: bytes,
    }
    let object = @code_object.build(
      emitted.architecture(),
      code.code,
      relocations=code.relocations,
      sources=code.sources,
      traps=code.traps,
      safepoints=code.safepoints,
      unwind=code.unwind,
    ) catch {
      e => raise LoweringFailed(index, "Nova code object: \{e}")
    }
    (code, object)
  }
  {
    function_index: index,
    conditional_paths: 0,
    entry_offset: code.entry_offset,
    frame_size: code.frame_size,
    object,
    owner: self.owner,
    promoted: Some((image.manifest, code)),
  }
}

///|
/// Produce a transient single-body image. A mutable callee uses its instance
/// slot. Final callees keep symbolic relocations for the native linker.
pub fn NovaCompiler::compile_entry(
  self : NovaCompiler,
  index : Int32,
  budget~ : Int32? = None,
  optimize~ : Bool = false,
  osr_ordinal~ : Int32 = 0,
  mutable_callee~ : ((Int32) -> Bool)? = None,
) -> @artifact.Artifact raise JITCompileError {
  self
  .compile_single_body(index, budget~, optimize~, osr_ordinal~, mutable_callee~)
  .to_artifact(self)
}

///|
/// Rebuild the symbolic dependencies of one body before instance binding.
pub fn NovaCompiler::entry_from_code(
  self : NovaCompiler,
  manifest : @artifact.CompatibilityManifest,
  code : @artifact.FunctionCode,
) -> @artifact.Artifact raise JITCompileError {
  let index = code.identity.function_index
  let imports = []
  let seen = Set([index])
  for r in code.relocations {
    let name = match r.target {
      Code(s) => s.name
      External(s) => s.name
      _ => continue
    }
    if @artifact.parse_default_wasm_func_symbol(name) is Some(i) &&
      seen.insert_and_check(i) {
      if i < self.imports.length() {
        imports.push(self.imports[i])
      } else {
        guard self.context.signatures.get(i) is Some(signature) else {
          raise LoweringFailed(index, "invalid Nova call target")
        }
        imports.push({
          function_index: i,
          module_name: "nova",
          function_name: name,
          symbol: ExternalSymbol(name),
          signature,
        })
      }
    }
  }
  { manifest, imports, functions: [code], }
}
