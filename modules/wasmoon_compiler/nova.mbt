///|
/// Share the module snapshot across compilations. Build the optimizing
/// frontend only when the first function is promoted.
pub struct NovaCompiler {
  priv context : @nova.Context
  priv imports : Array[@artifact.ImportIdentity]
  priv manifest : @artifact.CompatibilityManifest
  priv has_source : Bool
  priv sources : Array[Array[@types.InstructionSource]]
  priv osr : Map[(Int32, Int32), @types.FuncType]
  priv mut frontend : (
    @wasm_frontend.TranslationContext,
    @wasm_milkir.WasmValidationContext,
    InlineLeaves,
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
      _ => ()
    }
  }
  for t in mod_.funcs {
    signatures.push(wasm_function_signature(mod_.validated_func_type_at(t)))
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
    memories_offset=layout.memories_offset,
    table_sizes_offset=layout.table_sizes_offset,
    globals_offset=layout.globals_offset,
    symbols=wasm_runtime_symbols(),
    signature=wasm_function_signature,
    canonical=nan_canonicalization,
  )
  // WAT and rewritten modules have no source binary to hash.
  let source = source_module.unwrap_or(b"")
  let manifest = build_artifact_manifest(
    target,
    os,
    module_identity=artifact_module_identity("nova", source, b""),
    context_shape=shape,
    policy=jit_artifact_policy(0, enable_cancellation, nan_canonicalization~),
  )
  {
    context,
    imports,
    manifest,
    has_source: source_module is Some(_),
    sources: instruction_sources,
    frontend: None,
    osr: {},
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
  let sources = self.sources.get(index - self.imports.length()).unwrap_or([])
  let (object, frame_size) = self.context.compile_function(
    index,
    budget~,
    mutable_callee~,
    sources~,
    osr=Some(self.osr),
  ) catch {
    @nova.ExperimentalInstruction(ordinal, op) =>
      raise NovaExperimental(
        index,
        "Nova: instruction \{ordinal}: experimental instruction \{op}",
      )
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
/// Only an unchanged binary identifies reusable, ordinary O2 entries.
pub fn NovaCompiler::promotion_manifest(
  self : NovaCompiler,
) -> @artifact.CompatibilityManifest? {
  guard self.has_source else { return None }
  Some(self.entry_manifest(true))
}

///|
fn NovaCompiler::entry_manifest(
  self : NovaCompiler,
  optimize : Bool,
) -> @artifact.CompatibilityManifest {
  let policy = {
    ..self.manifest.policy,
    call_binding: StableEntry,
    optimization_level: if optimize {
      O2
    } else {
      O0
    },
  }
  { ..self.manifest, policy, required_cpu_features: [], }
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
  let body_index = index - self.imports.length()
  guard body_index >= 0 && body_index < self.context.module_.codes.length() else {
    raise LoweringFailed(index, "expected a defined Nova function")
  }
  let manifest = self.entry_manifest(optimize)
  if osr_ordinal != 0 && (!optimize || !self.osr.contains((index, osr_ordinal))) {
    raise LoweringFailed(index, "invalid Nova OSR entry")
  }
  let (code, manifest) = if optimize {
    let plan : CompilationPlan = {
      code: self.context.module_,
      manifest,
      opt_level: 2,
      actual_memory_max: None,
      subtype_reason: Some("tiered"),
      formbt: false,
      closed_table: false,
      // The continuation has a private signature. Even when the ordinary
      // body is final, recursion must use the instance's normal call slot.
      mutable_callee: if osr_ordinal == 0 {
        mutable_callee
      } else {
        Some(i => i == index || (mutable_callee is Some(check) && check(i)))
      },
      promotion: Some((body_index, self, osr_ordinal)),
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
    let function = image.functions[0]
    let code = if osr_ordinal != 0 {
      let bytes = self.context.osr_code(
        index,
        function.identity.signature,
        function.code[:],
      ) catch {
        e => raise LoweringFailed(index, e.to_string())
      }
      { ..function, entry_offset: function.code.length(), code: bytes, }
    } else {
      function
    }
    (code, image.manifest)
  } else {
    (self.compile_function(index, budget~, mutable_callee~), manifest)
  }
  self.entry_from_code(manifest, code)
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
