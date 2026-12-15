///|
/// Snapshot and encode the validated input once, on the first promotion.
struct TierCompiler {
  code : @types.Module
  source : Bytes
}

///|
pub fn TierCompiler::TierCompiler(
  validated : @validator.ValidatedModule,
) -> TierCompiler {
  let code = validated.snapshot()
  { code, source: @encoder.encode_bytes(code), }
}

///|
/// Produce one transient image. A regular compile mask may include an entire
/// reachable call graph and allow interprocedural optimization. Here even a
/// small cold callee must retain its own entry and execution counter.
pub fn TierCompiler::compile_hot_function(
  self : TierCompiler,
  index : Int32,
  opt_level~ : Int32,
  actual_memory_max~ : Int32?,
  nan_canonicalization~ : Bool,
  formbt~ : Bool,
) -> @artifact.Artifact raise JITCompileError {
  let mod_ = self.code
  let base = @types.count_func_imports(mod_.imports)
  guard index >= base && index - base < mod_.codes.length() else {
    raise TargetFailed("cannot promote function \{index}")
  }
  let mask = Array::make(mod_.codes.length(), false)
  mask[index - base] = true
  let plan = plan_jit_compilation(
    mod_,
    opt_level,
    source_module=Some(self.source),
    local_compile_mask=Some(mask),
    tiered=true,
    identity_namespace="tiered",
    enable_cancellation=true,
    force_subtype_indirect_check=Some(true),
    actual_memory_max~,
    nan_canonicalization~,
    formbt~,
  ) catch {
    err => raise ManifestFailed(err.to_string())
  }
  let (image, _) = plan.compile(
    preparation_us=0L,
    progress_start=@perf.tick_now(),
    debug=false,
    dump_on_trap=false,
    instruction_sources=[],
    on_progress=fn(_) { None },
    on_debug=None,
  )
  image
}

///|
/// The installer resolves both local code relocations and imports through
/// wasm.func.N. Keep the original index space, including for table entries.
fn bind_cold_callees(
  mod_ : @types.Module,
  hot : @artifact.FunctionCode,
  imports : Array[@artifact.ImportIdentity],
) -> Unit {
  let base = imports.length()
  let targets : Set[String] = Set([])
  for relocation in hot.relocations {
    if relocation.target is Code(symbol) {
      targets.insert(symbol.name)
    }
  }
  // Keep a bridge for each declared ref.func target, even when the table
  // slot is filled after installation. A table alone doesn't make every
  // definition addressable.
  let refs : Set[Int32] = Set([])
  fn collect(body : ArrayView[@types.Instruction]) {
    for op in body {
      if op is RefFunc(index) {
        refs.insert(index)
      }
    }
  }
  for element in mod_.elems {
    for init in element.init {
      collect(init)
    }
  }
  for global in mod_.globals {
    collect(global.init)
  }
  for table in mod_.tables {
    if table.init is Some(init) {
      collect(init)
    }
  }
  for export_ in mod_.exports {
    if export_.desc is Func(index) {
      refs.insert(index)
    }
  }
  for i, ty in mod_.funcs {
    let index = base + i
    if index != hot.identity.function_index &&
      (refs.contains(index) || targets.contains(wasm_function_symbol(index))) {
      imports.push(
        wasm_import_identity(
          index,
          "tier",
          index.to_string(),
          mod_.validated_func_type_at(ty),
        ),
      )
    }
  }
}
