///|
/// Share the module snapshot across compilations. Build the optimizing
/// frontend only when the first function is promoted.
pub struct NovaCompiler {
  priv context : @nova.Context
  priv imports : Array[@artifact.ImportIdentity]
  priv manifest : @artifact.CompatibilityManifest
  priv sources : Array[Array[@types.InstructionSource]]
  priv mut frontend : (
    @wasm_frontend.TranslationContext,
    @wasm_milkir.WasmValidationContext,
  )?
}

///|
pub fn NovaCompiler::prepare(
  validated : @validator.ValidatedModule,
  target : NativeTarget,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
) -> NovaCompiler raise JITCompileError {
  let mod_ = validated.snapshot()
  let imports = []
  let signatures = []
  let mut memory = mod_.memories.get(0)
  let mut imported_memory = false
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
        signatures.push(id.signature)
      }
      Memory(mt) if !imported_memory => {
        memory = Some(mt)
        imported_memory = true
      }
      _ => ()
    }
  }
  for t in mod_.funcs {
    signatures.push(wasm_function_signature(mod_.validated_func_type_at(t)))
  }
  let shape = context_shape(mod_)
  let memory32 = if memory is Some(mt) && !mt.is_memory64 && !mt.is_shared {
    Some(shaped_vmcontext_layout(shape).memory0_offset)
  } else {
    None
  }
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
    memory32~,
    globals_offset=shaped_vmcontext_layout(shape).globals_offset,
    symbols=wasm_runtime_symbols(),
    signature=wasm_function_signature,
    canonical=nan_canonicalization,
  )
  // Instance-local images never enter the persistent artifact cache.
  // WAT and rewritten modules have no source binary to hash.
  let source = source_module.unwrap_or(b"")
  let manifest = build_artifact_manifest(
    target,
    os,
    module_identity=artifact_module_identity("nova", source, b""),
    context_shape=shape,
    policy=jit_artifact_policy(0, enable_cancellation, nan_canonicalization~),
  )
  { context, imports, manifest, sources: instruction_sources, frontend: None, }
}

///|
/// With tiering enabled, `heat` pairs the entry cell address with its initial budget.
pub fn NovaCompiler::compile_function(
  self : NovaCompiler,
  index : Int32,
  heat~ : (Int64, Int32)? = None,
  call_slot~ : ((Int32) -> Int64?)? = None,
) -> @artifact.FunctionCode raise JITCompileError {
  let sources = self.sources.get(index - self.imports.length()).unwrap_or([])
  let (object, frame_size) = self.context.compile_function(
    index,
    heat~,
    call_slot~,
    sources~,
  ) catch {
    e => raise LoweringFailed(index, "Nova: \{e}")
  }
  let code = artifact_function_from_code_object(
    object,
    frame_size~,
    function_index=index,
    signature=self.context.signatures[index],
  )
  code
}

///|
pub fn NovaCompiler::entry_image(self : NovaCompiler) -> @artifact.Artifact {
  { manifest: self.manifest, imports: self.imports, functions: [], }
}

///|
/// Produce a transient single-body image. A mutable callee uses its instance
/// slot. Final callees keep symbolic relocations for the native linker.
pub fn NovaCompiler::compile_entry(
  self : NovaCompiler,
  index : Int32,
  heat~ : (Int64, Int32)? = None,
  optimize~ : Bool = false,
  call_slot~ : ((Int32) -> Int64?)? = None,
) -> @artifact.Artifact raise JITCompileError {
  let body_index = index - self.imports.length()
  guard body_index >= 0 && body_index < self.context.module_.codes.length() else {
    raise LoweringFailed(index, "expected a defined Nova function")
  }
  let policy = { ..self.manifest.policy, call_binding: StableEntry, }
  let manifest = { ..self.manifest, policy, }
  let (code, manifest) = if optimize {
    let plan : CompilationPlan = {
      code: self.context.module_,
      manifest: { ..manifest, policy: { ..policy, optimization_level: O2, }, },
      opt_level: 2,
      actual_memory_max: None,
      subtype_reason: Some("tiered"),
      formbt: false,
      closed_table: false,
      call_slot,
      promotion: Some((body_index, self)),
      mask: None,
      count: 1,
    }
    let (image, _) = plan.compile(
      preparation_us=0L,
      progress_start=@perf.tick_now(),
      debug=false,
      dump_on_trap=false,
      instruction_sources=self.sources,
      on_progress=_ => None,
      on_debug=None,
    )
    guard image.functions.length() == 1 &&
      image.functions[0].identity.function_index == index else {
      raise LoweringFailed(index, "unexpected tier-up image")
    }
    (image.functions[0], image.manifest)
  } else {
    (self.compile_function(index, heat~, call_slot~), manifest)
  }
  let imports = []
  let seen = Set([index])
  for r in code.relocations {
    let name = match r.target {
      Code(s) => s.name
      External(s) => s.name
      _ => continue
    }
    if name.strip_prefix("wasm.func.") is Some(suffix) &&
      (Some(@string.parse_int(suffix, radix=10)) catch { _ => None }) is Some(i) &&
      seen.insert_and_check(i) {
      if i < self.imports.length() {
        imports.push(self.imports[i])
      } else {
        imports.push({
          function_index: i,
          module_name: "nova",
          function_name: name,
          symbol: ExternalSymbol(name),
          signature: self.context.signatures[i],
        })
      }
    }
  }
  { manifest, imports, functions: [code], }
}
