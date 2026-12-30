///|
/// Stage markers for `compile_module` progress callbacks.
pub(all) enum CompileStage {
  Parse
  Verify
  Translate
  Optimize
  Lower
  Regalloc
  Codegen
  Link
  Done
  Failed
}

///|
pub fn CompileStage::to_string(self : CompileStage) -> String {
  match self {
    Parse => "parse"
    Verify => "verify"
    Translate => "translate"
    Optimize => "optimize"
    Lower => "lower"
    Regalloc => "regalloc"
    Codegen => "codegen"
    Link => "link"
    Done => "done"
    Failed => "failed"
  }
}

///|
pub impl Show for CompileStage with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend CompileStage with Show::{output}

///|
/// Diagnostic data for one absolute function index, including imported functions
/// in the numbering. Unrequested snapshots stay absent.
pub(all) struct JitFunctionDiagnostics {
  index : Int32
  name : String
  milkir : String?
  optimized : String?
  native : Result[NativeSnapshot, String]
}

///|
/// The filter limits rendering and callbacks. After a native error, compilation
/// collects the remaining diagnostics before returning the first lowering error.
pub(all) struct JitDiagnosticsObserver {
  function_index : Int32?
  milkir : Bool
  optimized : Bool
  vcode : VCodeDetail
  on_function : (JitFunctionDiagnostics) -> Unit
}

///|
/// Structured compile progress event.
pub struct CompileProgress {
  stage : CompileStage
  func_idx : Int32?
  func_name : String?
  total_funcs : Int32
  compiled_funcs : Int32
  elapsed_us : Int64
  message : String?
}

///|
pub fn CompileProgress::CompileProgress(
  stage : CompileStage,
  total_funcs : Int32,
  compiled_funcs : Int32,
  elapsed_us : Int64,
  func_idx~ : Int32? = None,
  func_name~ : String? = None,
  message~ : String? = None,
) -> CompileProgress {
  {
    stage,
    func_idx,
    func_name,
    total_funcs,
    compiled_funcs,
    elapsed_us,
    message,
  }
}

///|
fn emit_compile_progress(
  on_progress : ((CompileProgress) -> Unit?)?,
  stage : CompileStage,
  compile_start : @perf.PerfTick?,
  total_funcs : Int32,
  compiled_funcs : Int32,
  func_idx~ : Int32? = None,
  func_name~ : String? = None,
  message~ : String? = None,
) -> Unit {
  guard on_progress is Some(notify) && compile_start is Some(start) else {
    return
  }
  notify(
    CompileProgress(
      stage,
      total_funcs,
      compiled_funcs,
      @perf.elapsed_us(start),
      func_idx~,
      func_name~,
      message~,
    ),
  )
  |> ignore
}

///|
pub(all) suberror JITCompileError {
  ParseFailed(String)
  ValidationFailed(String)
  TargetFailed(String)
  ManifestFailed(String)
  OptimizationFailed(Int32, String)
  LoweringFailed(Int32, String)
  NovaExperimental(Int32, String)
  Cancelled
}

///|
pub impl Show for JITCompileError with fn output(self, logger) {
  match self {
    ParseFailed(message)
    | ValidationFailed(message)
    | TargetFailed(message)
    | ManifestFailed(message) => logger.write_string(message)
    OptimizationFailed(index, message)
    | LoweringFailed(index, message)
    | NovaExperimental(index, message) =>
      logger.write_string("function \{index}: \{message}")
    Cancelled => logger.write_string("compilation cancelled")
  }
}

///|
pub extend JITCompileError with Show::{to_string, output}

///|
fn jit_artifact_policy(
  enable_cancellation : Bool,
  nan_canonicalization~ : Bool = false,
) -> @artifact.CompilationPolicy {
  {
    code_model: Small,
    call_binding: DirectBody,
    nan_canonicalization,
    cancellation_safepoints: enable_cancellation,
    debug_info: false,
  }
}

///|
fn append_i64_identity_bytes(bytes : Array[Byte], value : Int64) -> Unit {
  for shift in 0..<8 {
    bytes.push((value >> (shift * 8)).to_byte())
  }
}

///|
const JIT_FEATURE_TAG_FORMBT : Byte = b'\x05'

///|
fn nova_semantic_feature_bytes(formbt~ : Bool) -> Bytes {
  if formbt {
    Bytes::from_array([JIT_FEATURE_TAG_FORMBT])
  } else {
    b""
  }
}

///|
priv enum CompileSelection {
  AllFunctions
  LocalMask(Array[Bool])
  Roots(Array[Int32])
}

///|
fn resolve_compile_selection(
  local_func_count : Int32,
  local_compile_mask : Array[Bool]?,
  compile_roots : Array[Int32]?,
) -> CompileSelection {
  match local_compile_mask {
    Some(mask) if mask.length() == local_func_count && count_true_mask(mask) > 0 =>
      LocalMask(mask.copy())
    _ =>
      match compile_roots {
        Some(roots) => Roots(canonicalize_compile_roots(roots[:]))
        None => AllFunctions
      }
  }
}

///|
fn jit_semantic_feature_bytes(
  actual_memory_max : Int32?,
  use_subtype_indirect_check : Bool,
  selection : CompileSelection,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
) -> Bytes {
  let bytes : Array[Byte] = [1]
  match actual_memory_max {
    Some(max) => {
      bytes.push(1)
      append_i64_identity_bytes(bytes, max.to_int64())
    }
    None => bytes.push(0)
  }
  bytes.push(if use_subtype_indirect_check { 1 } else { 0 })
  match selection {
    LocalMask(mask) => {
      bytes.push(1)
      append_i64_identity_bytes(bytes, mask.length().to_int64())
      for enabled in mask {
        bytes.push(if enabled { 1 } else { 0 })
      }
    }
    Roots(roots) => {
      bytes.push(2)
      append_i64_identity_bytes(bytes, roots.length().to_int64())
      for root in roots {
        append_i64_identity_bytes(bytes, root.to_int64())
      }
    }
    AllFunctions => bytes.push(0)
  }
  if formbt {
    bytes.push(JIT_FEATURE_TAG_FORMBT)
  }
  if closed_table {
    bytes.push(7)
  }
  Bytes::from_array(bytes)
}

///|
fn table_elem_type_may_need_subtype_check(elem_type : @types.ValueType) -> Bool {
  match elem_type {
    FuncRef | NullFuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) =>
      false
    _ => true
  }
}

///|
pub fn module_indirect_subtype_check_reason(mod_ : @types.Module) -> String? {
  for subtype in mod_.types {
    if subtype.supertypes.length() > 0 {
      return Some("type has declared supertypes")
    }
    match subtype.composite {
      Func(_) => ()
      _ => return Some("module defines non-func GC composite types")
    }
  }
  for table in mod_.tables {
    if table_elem_type_may_need_subtype_check(table.type_.elem_type) {
      return Some(
        "table element type requires subtype checks: \{table.type_.elem_type.to_string()}",
      )
    }
  }
  None
}

///|
pub fn build_jit_artifact_manifest(
  mod_ : @types.Module,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
) -> @artifact.CompatibilityManifest raise JitPipelineError {
  plan_jit_compilation(
    mod_,
    source_module~,
    instance_rewritten~,
    rewritten_binary~,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
    target~,
    identity_namespace~,
  ).manifest
}

///|
/// Build the lookup manifest for a binary input from its declaration sections
/// alone without decoding Section-10 function bodies.
pub fn build_jit_lookup_manifest_from_declarations(
  decl_mod : @types.Module,
  source_module : Bytes,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  identity_namespace~ : String = "wasm-module",
) -> @artifact.CompatibilityManifest raise JitPipelineError {
  let subtype_reason = match force_subtype_indirect_check {
    Some(true) => Some("forced")
    Some(false) => None
    None => module_indirect_subtype_check_reason(decl_mod)
  }
  let selection = resolve_compile_selection(
    decl_mod.funcs.length(),
    local_compile_mask,
    compile_roots,
  )
  let features = jit_semantic_feature_bytes(
    actual_memory_max,
    subtype_reason is Some(_),
    selection,
    formbt~,
    closed_table~,
  )
  let identity = artifact_module_identity(
    identity_namespace, source_module, features,
  )
  let policy = jit_artifact_policy(enable_cancellation, nan_canonicalization~)
  let host_target = host_native_target()
  let required_cpu_features = match host_target {
    AArch64 => {
      let shared = decl_mod.memories.any(memory => memory.is_shared) ||
        decl_mod.imports.any(item => item.desc is Memory(m) && m.is_shared)
      if shared {
        host_cpu_features()
      } else {
        []
      }
    }
    X64 => host_cpu_features()
  }
  build_host_artifact_manifest(
    module_identity=identity,
    context_shape=context_shape(decl_mod),
    required_cpu_features~,
    policy~,
  )
}

///|
/// A validated compilation owns the snapshot used for both cache identity
/// and lowering. Callers can inspect the manifest before compiling.
pub struct CompilationPlan {
  priv code : @types.Module
  manifest : @artifact.CompatibilityManifest
  priv mask : Array[Bool]?
  priv count : Int32
  priv actual_memory_max : Int32?
  priv subtype_reason : String?
  priv formbt : Bool
  priv closed_table : Bool
  priv mutable_callee : ((Int32) -> Bool)?
  priv promotion : NovaPromotion?
}

///|
// Every successful single-body plan returns its verified object alongside the image.
priv struct NovaPromotion {
  body : Int32
  nova : NovaCompiler
  ordinal : Int32
  mut emitted : @code_object.UnlinkedCodeObject?
}

///|
pub fn CompilationPlan::prepare(
  validated : @validator.ValidatedModule,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
) -> CompilationPlan raise JitPipelineError {
  plan_jit_compilation(
    validated.snapshot(),
    source_module~,
    instance_rewritten~,
    rewritten_binary~,
    actual_memory_max~,
    local_compile_mask~,
    compile_roots~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
    target~,
    identity_namespace~,
  )
}

///|
/// A native cache supplies verified single-function code and stores freshly
/// emitted bodies. The compiler itself performs no file access.
pub(all) struct ScalarCache {
  lookup : (Int32) -> @artifact.FunctionCode?
  record : (@artifact.FunctionCode) -> Unit
}

///|
fn plan_jit_compilation(
  mod_ : @types.Module,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  actual_memory_max~ : Int32? = None,
  local_compile_mask~ : Array[Bool]? = None,
  compile_roots~ : Array[Int32]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
) -> CompilationPlan raise JitPipelineError {
  let subtype_reason = match force_subtype_indirect_check {
    Some(true) => Some("forced")
    Some(false) => None
    None => module_indirect_subtype_check_reason(mod_)
  }
  let source = source_module.unwrap_or_else(fn() { @encoder.encode_bytes(mod_) })
  let selection = resolve_compile_selection(
    mod_.codes.length(),
    local_compile_mask,
    compile_roots,
  )
  let candidate_mask = match selection {
    LocalMask(mask) => Some(mask)
    Roots(roots) => build_compile_mask(mod_, roots[:])
    AllFunctions => None
  }
  let selected = match candidate_mask {
    Some(mask) if mask.length() == mod_.codes.length() => count_true_mask(mask)
    _ => 0
  }
  let effective_compile_mask = if selected > 0 {
    candidate_mask.map(m => m.copy())
  } else {
    None
  }
  let features = jit_semantic_feature_bytes(
    actual_memory_max,
    subtype_reason is Some(_),
    selection,
    formbt~,
    closed_table~,
  )
  let semantic_features = if rewritten_binary is Some(binary) {
    features + b"\x03" + binary
  } else if instance_rewritten {
    features + b"\x03" + @encoder.encode_bytes(mod_)
  } else {
    features
  }
  let identity = artifact_module_identity(
    identity_namespace, source, semantic_features,
  )
  let policy = jit_artifact_policy(enable_cancellation, nan_canonicalization~)
  let manifest = match target {
    Some(target) =>
      build_artifact_manifest(
        target,
        cross_compilation_abi(),
        module_identity=identity,
        context_shape=context_shape(mod_),
        required_cpu_features=wasm_host_cpu_requirements(
          mod_,
          target~,
          local_compile_mask?=effective_compile_mask,
          closed_table~,
        ),
        policy~,
      )
    None =>
      build_host_artifact_manifest(
        module_identity=identity,
        context_shape=context_shape(mod_),
        required_cpu_features=wasm_host_cpu_requirements(
          mod_,
          local_compile_mask?=effective_compile_mask,
          closed_table~,
        ),
        policy~,
      )
  }
  {
    code: mod_,
    manifest,
    actual_memory_max,
    subtype_reason,
    formbt,
    closed_table,
    mutable_callee: None,
    promotion: None,
    mask: effective_compile_mask,
    count: if selected > 0 {
      selected
    } else {
      mod_.codes.length()
    },
  }
}

///|
/// Prefer binary/text debug names, then exports, then a stable index fallback.
pub fn jit_function_name(mod_ : @types.Module, func_idx : Int32) -> String {
  resolve_jit_function_name(mod_, func_idx, None)
}

///|
fn resolve_jit_function_name(
  mod_ : @types.Module,
  func_idx : Int32,
  indexed_exports : Map[Int32, String]?,
) -> String {
  if mod_.func_names.get(func_idx) is Some(name) && !name.is_empty() {
    return name
  }
  if indexed_exports is Some(exports) {
    if exports.get(func_idx) is Some(name) {
      return name
    }
  } else {
    for exp in mod_.exports {
      if exp.desc is Func(idx) && idx == func_idx && !exp.name.is_empty() {
        return exp.name
      }
    }
  }
  "func_\{func_idx}"
}

///|
// Keep the first nonempty alias. Resolve names on demand so a sparse compile
// mask doesn't allocate default strings for every function in the module.
fn indexed_function_names(mod_ : @types.Module) -> (Int32) -> String {
  let exports : Map[Int32, String] = Map([])
  for exp in mod_.exports {
    if exp.desc is Func(i) && !exp.name.is_empty() && !exports.contains(i) {
      exports[i] = exp.name
    }
  }
  let index = Some(exports)
  fn(i) { resolve_jit_function_name(mod_, i, index) }
}

///|
pub fn build_explicit_jit_function_names(
  mod_ : @types.Module,
) -> Map[Int32, String] {
  let names : Map[Int32, String] = Map([])
  for index, name in mod_.func_names {
    if !name.is_empty() {
      names[index] = name
    }
  }
  for exp in mod_.exports {
    if exp.desc is Func(idx) && !exp.name.is_empty() && !names.contains(idx) {
      names[idx] = exp.name
    }
  }
  names
}

///|
pub fn build_jit_function_names(mod_ : @types.Module) -> Array[String] {
  let total_funcs = @types.count_func_imports(mod_.imports) +
    mod_.funcs.length()
  Array::makei(total_funcs, indexed_function_names(mod_))
}

///|
fn count_true_mask(mask : Array[Bool]) -> Int32 {
  let mut count = 0
  for item in mask {
    if item {
      count = count + 1
    }
  }
  count
}

///|
/// Compile module bytes into a v16 JIT artifact and emit structured progress.
/// Native builds default to the host. Other builds require an explicit
/// architecture and use the Linux GNU ABI without optional host features.
pub fn compile_module(
  module_bytes : Bytes,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  target? : NativeTarget,
  diagnostics~ : JitDiagnosticsObserver? = None,
  on_progress? : (CompileProgress) -> Unit?,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  formbt~ : Bool = false,
) -> @artifact.Artifact raise JITCompileError {
  let compile_start = on_progress.map(_ => @perf.tick_now())
  emit_compile_progress(on_progress, Parse, compile_start, 0, 0)
  let (wasm_module, instruction_sources) = @parser.parse_module_with_sources(
    module_bytes,
  ) catch {
    e => {
      let message = e.to_string()
      emit_compile_progress(
        on_progress,
        Failed,
        compile_start,
        0,
        0,
        message=Some(message),
      )
      raise ParseFailed(message)
    }
  }
  emit_compile_progress(
    on_progress,
    Verify,
    compile_start,
    wasm_module.codes.length(),
    0,
  )
  @validator.validate_module(wasm_module, features~) catch {
    e => {
      let message = match e {
        WithContext(ctx) => ctx.format()
        _ => @validator.format_validation_error(e)
      }
      emit_compile_progress(
        on_progress,
        Failed,
        compile_start,
        wasm_module.codes.length(),
        0,
        message=Some(message),
      )
      raise ValidationFailed(message)
    }
  }
  let (artifact, _) = compile_trusted_module_to_jit(
    wasm_module,
    debug=false,
    dump_on_trap=false,
    actual_memory_max=None,
    source_module=Some(module_bytes),
    target~,
    instruction_sources~,
    on_progress?,
    compile_start~,
    diagnostics~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
  )
  artifact
}

///|
/// Compile a WASM module to a v16 JIT artifact in memory.
///
/// Decoded modules are untrusted at this public seam and are fully validated
/// before frontend translation. `actual_memory_max` overrides the memory limit
/// used for imported memories.
pub fn compile_module_to_jit(
  mod_ : @types.Module,
  debug~ : Bool,
  dump_on_trap~ : Bool,
  actual_memory_max~ : Int32? = None,
  on_progress? : (CompileProgress) -> Unit?,
  compile_start~ : @perf.PerfTick? = None,
  local_compile_mask~ : Array[Bool]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
  check_cancel~ : () -> Bool = fn() { false },
  on_debug~ : ((String) -> Unit)? = None,
  diagnostics~ : JitDiagnosticsObserver? = None,
) -> (@artifact.Artifact, JITDebugDB?) raise JITCompileError {
  if check_cancel() {
    raise Cancelled
  }
  // Progress callbacks may mutate caller-owned section arrays. Validate and
  // compile one privately owned snapshot.
  let mod_ = mod_.snapshot()
  let progress_start = on_progress.map(_ => {
    compile_start.unwrap_or_else(@perf.tick_now)
  })
  @validator.validate_module(mod_, features~) catch {
    error => {
      let message = match error {
        WithContext(context) => context.format()
        _ => @validator.format_validation_error(error)
      }
      emit_compile_progress(
        on_progress,
        Failed,
        progress_start,
        mod_.codes.length(),
        0,
        message=Some(message),
      )
      raise ValidationFailed(message)
    }
  }
  compile_trusted_module_to_jit(
    mod_,
    debug~,
    dump_on_trap~,
    actual_memory_max~,
    on_progress?,
    compile_start=progress_start,
    local_compile_mask~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    source_module~,
    instance_rewritten~,
    rewritten_binary~,
    instruction_sources~,
    formbt~,
    closed_table=closed_table && standalone_table_candidate(mod_),
    target~,
    identity_namespace~,
    check_cancel~,
    on_debug~,
    diagnostics~,
  )
}

///|
/// Compile an already validated module carrying protected `@validator.ValidatedModule`
/// evidence without re-running `validate_module`.
pub fn compile_validated_module_to_jit(
  validated : @validator.ValidatedModule,
  debug~ : Bool,
  dump_on_trap~ : Bool,
  actual_memory_max~ : Int32? = None,
  on_progress? : (CompileProgress) -> Unit?,
  compile_start~ : @perf.PerfTick? = None,
  local_compile_mask~ : Array[Bool]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
  check_cancel~ : () -> Bool = fn() { false },
  on_debug~ : ((String) -> Unit)? = None,
  diagnostics~ : JitDiagnosticsObserver? = None,
) -> (@artifact.Artifact, JITDebugDB?) raise JITCompileError {
  if check_cancel() {
    raise Cancelled
  }
  let mod_ = validated.snapshot()
  compile_trusted_module_to_jit(
    mod_,
    debug~,
    dump_on_trap~,
    actual_memory_max~,
    on_progress?,
    compile_start~,
    local_compile_mask~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    source_module~,
    instance_rewritten~,
    rewritten_binary~,
    instruction_sources~,
    formbt~,
    closed_table=closed_table && standalone_table_candidate(mod_),
    target~,
    identity_namespace~,
    check_cancel~,
    on_debug~,
    diagnostics~,
  )
}

///|
/// The compile mask controls which bodies exist in the artifact. A diagnostics
/// filter only controls observation. Finish the plan after a lowering failure
/// when collecting diagnostics, then reject the entire partial artifact.
fn compile_planned_functions(
  body_count : Int32,
  imports : Int32,
  mask : Array[Bool]?,
  diagnostics : JitDiagnosticsObserver?,
  compile : (Int32, Int32, JitDiagnosticsObserver?) -> Unit raise JITCompileError,
) -> Unit raise JITCompileError {
  let mut first_failure : JITCompileError? = None
  for body in 0..<body_count {
    if mask is Some(enabled) && !enabled[body] {
      continue
    }
    let index = imports + body
    let observer = match diagnostics {
      Some(d) if d.function_index is None || d.function_index == Some(index) =>
        Some(d)
      _ => None
    }
    compile(body, index, observer) catch {
      LoweringFailed(_, _) as err if diagnostics is Some(_) =>
        if first_failure is None {
          first_failure = Some(err)
        }
      err => raise err
    }
  }
  if first_failure is Some(error) {
    raise error
  }
}

///|
/// Compile an already validated, privately owned `mod_` snapshot. Callers that
/// still expose `mod_` to external mutation must snapshot before calling this.
fn compile_trusted_module_to_jit(
  mod_ : @types.Module,
  debug~ : Bool,
  dump_on_trap~ : Bool,
  actual_memory_max~ : Int32? = None,
  on_progress? : (CompileProgress) -> Unit?,
  compile_start~ : @perf.PerfTick? = None,
  local_compile_mask~ : Array[Bool]? = None,
  force_subtype_indirect_check~ : Bool? = None,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  source_module~ : Bytes? = None,
  instance_rewritten~ : Bool = false,
  rewritten_binary~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  formbt~ : Bool = false,
  closed_table~ : Bool = false,
  target~ : NativeTarget? = None,
  identity_namespace~ : String = "wasm-module",
  check_cancel~ : () -> Bool = fn() { false },
  on_debug~ : ((String) -> Unit)? = None,
  diagnostics~ : JitDiagnosticsObserver? = None,
) -> (@artifact.Artifact, JITDebugDB?) raise JITCompileError {
  let progress_start = on_progress.map(_ => {
    compile_start.unwrap_or_else(@perf.tick_now)
  })
  let plan_tick = if @perf.enabled() { Some(@perf.tick_now()) } else { None }
  if target is None {
    let _ = host_native_target() catch {
      err => {
        let message = match err {
          UnsupportedHostArchitecture(tag=0) =>
            "No native host target. Select X64 or AArch64 explicitly."
          _ => err.to_string()
        }
        emit_compile_progress(
          on_progress,
          Failed,
          progress_start,
          mod_.codes.length(),
          0,
          message=Some(message),
        )
        raise TargetFailed(message)
      }
    }
  }
  let plan = plan_jit_compilation(
    mod_,
    source_module~,
    instance_rewritten~,
    rewritten_binary~,
    actual_memory_max~,
    local_compile_mask~,
    force_subtype_indirect_check~,
    enable_cancellation~,
    nan_canonicalization~,
    formbt~,
    closed_table~,
    target~,
    identity_namespace~,
  ) catch {
    err => {
      let message = err.to_string()
      emit_compile_progress(
        on_progress,
        Failed,
        progress_start,
        mod_.codes.length(),
        0,
        message=Some(message),
      )
      raise ManifestFailed(message)
    }
  }
  plan.compile(
    preparation_us=plan_tick.map(@perf.elapsed_us).unwrap_or(0L),
    progress_start?,
    debug~,
    dump_on_trap~,
    instruction_sources~,
    on_progress?,
    check_cancel~,
    on_debug~,
    diagnostics~,
  )
}

///|
priv enum InlineCandidate {
  Scalar
  Product(also_scalar~ : Bool)
}

///|
priv struct InlineLeaves {
  pending : Map[Int32, InlineCandidate]
  by_type : Map[Int32, Array[Int32]]
  probed : Set[Int32]
  lazy_nova : NovaCompiler?
  templates : Map[Int32, @milkir.Function]
  osr : Map[Int32, @milkir.Function]
}

///|
fn InlineLeaves::has_candidates(self : InlineLeaves) -> Bool {
  !self.pending.is_empty() || self.lazy_nova is Some(_)
}

///|
fn classify_inline_candidate(
  module_ : @types.Module,
  local_index : Int32,
  promotion~ : Bool,
  formbt~ : Bool,
) -> InlineCandidate? {
  let is_scalar = promotion &&
    @wasm_frontend.scalar_callee_candidate(
      module_,
      local_index,
      include_void_leaves=formbt,
    )
  let code = module_.codes[local_index]
  // Limb multiplication often exceeds the raw scalar leaf limit and needs
  // scalar folding into `umulh` before classification.
  if code.locals.length() <= 8 &&
    code.body.length() <= 96 &&
    code.body is [.., I64Store(_, _, _)] &&
    code.body.any(op => op is (I64Mul | I64MulWideU)) &&
    !code.body.any(op => {
      op is (Block(_, _) | Loop(_, _) | If(_, _, _) | TryTable(_, _, _))
    }) {
    let ty = module_.validated_func_type_at(module_.funcs[local_index])
    if ty.results.is_empty() &&
      ty.params.all(p => p is (I32 | I64)) &&
      @wasm_frontend.independent_scalar_body(code, ty, false) {
      return Some(Product(also_scalar=is_scalar))
    }
  }
  if is_scalar {
    Some(Scalar)
  } else {
    None
  }
}

///|
// A promotion compiles one caller at a time. Index candidates once (or probe
// lazily on demand when backed by `ModuleSkeleton`) and translate each target
// only when a promoted body references it.
fn InlineLeaves::collect(
  module_ : @types.Module,
  imports : Int32,
  promotion~ : Bool,
  formbt~ : Bool,
  lazy_nova~ : NovaCompiler? = None,
) -> InlineLeaves {
  let pending : Map[Int32, InlineCandidate] = Map([])
  let by_type : Map[Int32, Array[Int32]] = Map([])
  if lazy_nova is Some(nova) {
    if promotion {
      for i, type_index in module_.funcs {
        let byte_len = nova.validated.function_body_byte_length(i)
        if byte_len > 0 &&
          byte_len <= 1536 &&
          module_.validated_func_type_at(type_index).results.length() == 1 {
          let index = imports + i
          match by_type.get(type_index) {
            Some(group) => group.push(index)
            None => by_type[type_index] = [index]
          }
        }
      }
    }
    return {
      pending,
      by_type,
      probed: Set([]),
      lazy_nova: Some(nova),
      templates: Map([]),
      osr: Map([]),
    }
  }
  for i in 0..<module_.codes.length() {
    if classify_inline_candidate(module_, i, promotion~, formbt~) is Some(kind) {
      let index = imports + i
      pending[index] = kind
      if kind is (Scalar | Product(also_scalar=true)) {
        let type_index = module_.funcs[i]
        if module_.validated_func_type_at(type_index).results.length() == 1 {
          match by_type.get(type_index) {
            Some(group) => group.push(index)
            None => by_type[type_index] = [index]
          }
        }
      }
    }
  }
  {
    pending,
    by_type,
    probed: Set([]),
    lazy_nova: None,
    templates: Map([]),
    osr: Map([]),
  }
}

///|
fn InlineLeaves::resolve_candidate_kind(
  self : InlineLeaves,
  index : Int32,
  mod_ : @types.Module,
  num_imports : Int32,
  promotion~ : Bool,
  formbt~ : Bool,
) -> InlineCandidate? {
  if self.pending.get(index) is Some(kind) {
    self.pending.remove(index)
    return Some(kind)
  }
  guard self.lazy_nova is Some(nova) && self.probed.insert_and_check(index) else {
    return None
  }
  let local_idx = index - num_imports
  guard local_idx >= 0 && local_idx < mod_.codes.length() else { return None }
  let byte_len = nova.validated.function_body_byte_length(local_idx)
  if byte_len <= 0 || byte_len > 1536 {
    return None
  }
  let _ = nova.ensure_body_decoded(local_idx) catch { _ => return None }
  classify_inline_candidate(mod_, local_idx, promotion~, formbt~)
}

///|
fn InlineLeaves::prepare_roots(
  self : InlineLeaves,
  worklist : Array[@milkir.Function],
  initial_target : Int32?,
  mod_ : @types.Module,
  num_imports : Int32,
  translation_ctx : @wasm_frontend.TranslationContext,
  wasm_validation_context : @wasm_milkir.WasmValidationContext,
  scalar_callees : Map[Int32, @milkir.Function],
  instruction_sources : Array[Array[@types.InstructionSource]],
  promotion~ : Bool,
  nan_canonicalization~ : Bool,
  formbt~ : Bool,
) -> Unit {
  let call_ref_types : Array[Int32] = []
  fn translate_one(i : Int32, index : Int32) -> @milkir.Function {
    let code = mod_.codes[i]
    let body = @wasm_frontend.translate_function_body(
      translation_ctx,
      "inline_\{index}",
      mod_.validated_func_type_at(mod_.funcs[i]),
      code.locals,
      code.body,
      instruction_sources=instruction_sources.get(i).unwrap_or([]),
    )
    if nan_canonicalization {
      @optimize.canonicalize_nans(body)
    }
    body
  }
  fn materialize_one(index : Int32) -> @milkir.Function? {
    if scalar_callees.get(index) is Some(existing) {
      return Some(existing)
    }
    guard self.resolve_candidate_kind(
        index,
        mod_,
        num_imports,
        promotion~,
        formbt~,
      )
      is Some(kind) else {
      return None
    }
    let i = index - num_imports
    let mut body = translate_one(i, index)
    let mut scan_callees = kind is Scalar
    if kind is Product(also_scalar~) {
      @optimize.optimize(body) |> ignore
      let is_wide_product = body.blocks is [leaf] &&
        leaf
        .instruction_ids()
        .any(j => {
          body.instruction_at(j).opcode is Scalar(IntBinary(UnsignedMulHigh))
        })
      if !is_wide_product {
        if !also_scalar {
          return None
        }
        body = translate_one(i, index)
        scan_callees = true
      }
    }
    scalar_callees[index] = body
    // Private continuations cannot own allocation stack maps. Filter
    // translated blocks, including the arms of checked leaves.
    if promotion &&
      !body.blocks.any(b => {
        b
        .instruction_ids()
        .any(j => {
          let opcode = body.instruction_at(j).opcode
          opcode is Ext(_, _) && @effects.analyze(opcode).allocation
        })
      }) {
      self.osr[index] = body
    }
    if promotion && scan_callees {
      worklist.push(body)
    }
    Some(body)
  }
  if initial_target is Some(index) {
    materialize_one(index) |> ignore
  }
  fn drain_worklist() -> Unit {
    while worklist.pop() is Some(current) && self.has_candidates() {
      for block in current.blocks {
        for id in block.instruction_ids() {
          guard current.instruction_at(id).opcode is Ext(ext, _) &&
            @wasm_milkir.decode(ext) is Some(op) else {
            continue
          }
          match op {
            WasmCall(i) => materialize_one(i) |> ignore
            GetFuncRef(i) if promotion => materialize_one(i) |> ignore
            CallRef(type_index) if promotion &&
              self.by_type.contains(type_index) &&
              !call_ref_types.contains(type_index) =>
              call_ref_types.push(type_index)
            _ => ()
          }
          if !self.has_candidates() {
            self.by_type.clear()
            worklist.clear()
            return
          }
        }
      }
    }
    worklist.clear()
  }
  drain_worklist()
  let mut type_cursor = 0
  while type_cursor < call_ref_types.length() && self.has_candidates() {
    let type_index = call_ref_types[type_cursor]
    type_cursor += 1
    guard self.by_type.get(type_index) is Some(group) else { continue }
    self.by_type.remove(type_index)
    for index in group; admissible = 0 {
      guard materialize_one(index) is Some(body) else { continue admissible }
      drain_worklist()
      if @wasm_optimize.is_guarded_reference_candidate(
          index,
          body,
          scalar_callees,
          wasm_validation_context,
          expand_adapters=formbt,
        ) {
        if admissible + 1 >= 2 {
          break
        }
        continue admissible + 1
      }
      continue admissible
    }
  }
  if !self.has_candidates() {
    self.by_type.clear()
  }
}

///|
pub fn CompilationPlan::compile(
  self : CompilationPlan,
  preparation_us~ : Int64,
  progress_start? : @perf.PerfTick,
  scalar_cache~ : ScalarCache? = None,
  debug~ : Bool,
  dump_on_trap~ : Bool,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
  on_progress? : (CompileProgress) -> Unit?,
  check_cancel~ : () -> Bool = fn() { false },
  on_debug~ : ((String) -> Unit)?,
  diagnostics~ : JitDiagnosticsObserver? = None,
) -> (@artifact.Artifact, JITDebugDB?) raise JITCompileError {
  let progress_start = on_progress.map(_ => {
    progress_start.unwrap_or_else(@perf.tick_now)
  })
  let perf_on = @perf.enabled()
  let module_tick = if perf_on { Some(@perf.tick_now()) } else { None }
  let module_preparation_tick = if perf_on && @perf.detail_enabled() {
    module_tick
  } else {
    None
  }
  let debug_db = if dump_on_trap { Some(JITDebugDB()) } else { None }
  let num_imports = @types.count_func_imports(self.code.imports)
  let {
    code: mod_,
    manifest,
    mask: compile_mask,
    count: total_compile_funcs,
    actual_memory_max,
    formbt,
    closed_table,
    subtype_reason,
    mutable_callee,
    promotion,
  } = self
  let enable_cancellation = manifest.policy.cancellation_safepoints
  let nan_canonicalization = manifest.policy.nan_canonicalization
  if perf_on {
    @perf.reset_module(total_compile_funcs)
  }
  if debug && on_debug is Some(log_debug) {
    if subtype_reason is Some(reason) {
      log_debug("JIT: indirect-call subtype check mode enabled (\{reason})")
    } else {
      log_debug("JIT: indirect-call exact mode enabled (canonical type ids)")
    }
  }
  let {
    translation_ctx,
    validation_ctx: wasm_validation_context,
    inline_leaves: candidates,
    immutable_tables,
  } = if promotion is Some({ nova, .. }) && nova.frontend is Some(frontend) {
    frontend
  } else {
    let (lazy_promotion, effect_summary) = match promotion {
      Some({ nova, .. }) => (nova.is_lazy, nova.validated.function_effects())
      None => (false, None)
    }
    let ctx = @wasm_frontend.translation_context_from_module(
      mod_,
      wasm_frontend_embedding_environment(
        cancellation_safepoints=enable_cancellation,
        context_shape=manifest.context_shape,
      ),
      memory_max_override=actual_memory_max,
      analyze_whole_module_effects=!lazy_promotion,
      effect_summary~,
    )
    let candidates = InlineLeaves::collect(
      mod_,
      num_imports,
      promotion=promotion is Some(_),
      formbt~,
      lazy_nova=match promotion {
        Some({ nova, .. }) if nova.is_lazy => Some(nova)
        _ => None
      },
    )
    let tables = if closed_table {
      match promotion {
        Some({ nova, .. }) if nova.is_lazy =>
          match nova.validated.mutated_tables() {
            Some(mutated) => private_tables(mod_, mutated_tables=mutated)
            None => Map([])
          }
        _ => private_tables(mod_)
      }
    } else {
      Map([])
    }
    let frontend : NovaPromotionFrontend = {
      translation_ctx: ctx,
      validation_ctx: @wasm_frontend.wasm_validation_context(ctx),
      inline_leaves: candidates,
      immutable_tables: tables,
    }
    if promotion is Some({ nova, .. }) {
      nova.frontend = Some(frontend)
    }
    frontend
  }
  let scalar_callees = if manifest.policy.call_binding is DirectBody {
    // Private table specialization can inline a target with no direct callers.
    let leaves = translation_ctx.scalar_callees(
      mod_,
      local_compile_mask?=if immutable_tables.is_empty() {
        compile_mask
      } else {
        None
      },
      instruction_sources~,
      include_void_leaves=formbt,
    )
    if nan_canonicalization {
      leaves.values().each(@optimize.canonicalize_nans)
    }
    leaves
  } else {
    candidates.templates
  }
  let mut compiled_count = 0
  let imports : Array[@artifact.ImportIdentity] = []
  let functions : Array[@artifact.FunctionCode] = []
  // Nova collects only the imports referenced by the promoted body.
  if promotion is None {
    for imp in mod_.imports {
      if imp.desc is Func(type_idx) {
        let func_type = mod_.validated_func_type_at(type_idx)
        imports.push(
          wasm_import_identity(
            imports.length(),
            imp.mod_name,
            imp.name,
            func_type,
          ),
        )
      }
    }
  }
  let function_name = if total_compile_funcs == 1 {
    fn(i) { jit_function_name(mod_, i) }
  } else {
    indexed_function_names(mod_)
  }
  fn report_function(
    index : Int32,
    stage : CompileStage,
    message : String?,
  ) -> Unit {
    guard on_progress is Some(_) else { return }
    emit_compile_progress(
      on_progress,
      stage,
      progress_start,
      total_compile_funcs,
      if stage is Link {
        compiled_count + 1
      } else {
        compiled_count
      },
      func_idx=Some(index),
      func_name=Some(function_name(index)),
      message~,
    )
  }
  let native_compiler = {
    ..NativeCompiler::for_manifest(manifest),
    mutable_callee,
    on_stage: on_progress.map(_ => {
      fn(index, stage) { report_function(index, stage, None) }
    }),
  }
  if module_preparation_tick is Some(tick) {
    @perf.record_module_subphase_us(
      "module_preparation",
      preparation_us + @perf.elapsed_us(tick),
    )
  }
  fn compile_body(
    i : Int32,
    func_idx : Int32,
    observer : JitDiagnosticsObserver?,
  ) -> Unit raise JITCompileError {
    if check_cancel() {
      raise Cancelled
    }
    if scalar_cache is Some(cache) && (cache.lookup)(func_idx) is Some(entry) {
      functions.push(entry)
      compiled_count += 1
      return
    }
    let function_preparation_tick = if perf_on && @perf.detail_enabled() {
      Some(@perf.tick_now())
    } else {
      None
    }
    let type_idx = mod_.funcs[i]
    let func_type = mod_.validated_func_type_at(type_idx)
    let func_name = function_name(func_idx)
    report_function(func_idx, Translate, None)
    let code = mod_.codes[i]
    let sources = instruction_sources.get(i).unwrap_or([])
    let (func_type, locals, osr_ordinal) = if promotion
      is Some({ nova, ordinal, .. }) &&
      ordinal != 0 {
      (nova.osr[(func_idx, ordinal)], ReadOnlyArray::from_array([]), ordinal)
    } else {
      (func_type, code.locals, 0)
    }
    let translation_tick = if perf_on && @perf.detail_enabled() {
      Some(@perf.tick_now())
    } else {
      None
    }
    let function_preparation_us = function_preparation_tick.map(
      @perf.elapsed_us,
    )
    let ir_func = if promotion is None &&
      !closed_table &&
      !dump_on_trap &&
      diagnostics is None &&
      translation_ctx.take_scalar_callee(scalar_callees, i) is Some(template) {
      template
    } else {
      let translated = @wasm_frontend.translate_function_body(
        translation_ctx,
        func_name,
        func_type,
        locals,
        code.body,
        instruction_sources=sources,
        osr_ordinal~,
      )
      if nan_canonicalization {
        @optimize.canonicalize_nans(translated)
      }
      translated
    }
    let before = if observer is Some(d) && d.milkir {
      Some(ir_func.print(show_offsets=true))
    } else {
      None
    }
    let translation_us = translation_tick.map(@perf.elapsed_us)
    report_function(func_idx, Optimize, None)
    let optimize_tick = if perf_on { Some(@perf.tick_now()) } else { None }
    if perf_on {
      @perf.begin_function(
        func_idx,
        func_name,
        @optimize.instruction_count(ir_func),
      )
      if function_preparation_us is Some(duration_us) {
        @perf.record_compile_subphase_us("function_preparation", duration_us)
      }
      if translation_us is Some(duration_us) {
        @perf.record_compile_subphase_us("frontend_translation", duration_us)
      }
      @perf.install_milkir_metrics_sink()
    }
    if candidates.has_candidates() {
      candidates.prepare_roots(
        [ir_func],
        None,
        mod_,
        num_imports,
        translation_ctx,
        wasm_validation_context,
        scalar_callees,
        instruction_sources,
        promotion=promotion is Some(_),
        nan_canonicalization~,
        formbt~,
      )
    }
    let _ = @wasm_optimize.optimize(
      ir_func,
      wasm_validation_context,
      scalar_callees=if osr_ordinal == 0 {
        scalar_callees
      } else {
        candidates.osr
      },
      prepare_callee=if candidates.has_candidates() {
        fn(index) {
          candidates.prepare_roots(
            [],
            Some(index),
            mod_,
            num_imports,
            translation_ctx,
            wasm_validation_context,
            scalar_callees,
            instruction_sources,
            promotion=promotion is Some(_),
            nan_canonicalization~,
            formbt~,
          )
        }
      } else {
        _ => ()
      },
      specialize_bulk_memory=fn(f) { translation_ctx.specialize_bulk_memory(f) },
      immutable_tables~,
      expand_checked_leaves=formbt,
      verify_ir=compiler_validation(),
    ) catch {
      err => {
        if perf_on {
          @perf.clear_milkir_metrics_sink()
        }
        let message = err.to_string()
        report_function(func_idx, Failed, Some(message))
        raise OptimizationFailed(func_idx, message)
      }
    }
    if perf_on {
      @perf.clear_milkir_metrics_sink()
    }
    if optimize_tick is Some(tick) {
      @perf.record_stage_us(Optimize, @perf.elapsed_us(tick))
    }
    let ir_dump = if debug_db is Some(_) || (observer is Some(d) && d.optimized) {
      Some(ir_func.print(show_offsets=true))
    } else {
      None
    }
    report_function(func_idx, Lower, None)
    let debug_vcode : Ref[(String, String)?]? = debug_db.map(_ => Ref(None))
    let native_observer : NativeObserver? = if observer is Some(_) ||
      debug_vcode is Some(_) {
      Some({
        detail: if debug_vcode is Some(_) {
          Allocated
        } else {
          observer.unwrap().vcode
        },
        on_native: fn(native) {
          if debug_vcode is Some(saved) {
            saved.val = Some(
              (native.target_vcode.unwrap(), native.allocated_vcode.unwrap()),
            )
          }
          if observer is Some(d) {
            (d.on_function)({
              index: func_idx,
              name: func_name,
              milkir: before,
              optimized: if d.optimized {
                ir_dump
              } else {
                None
              },
              native: Ok({
                ..native,
                target_vcode: if d.vcode is NoVCode {
                  None
                } else {
                  native.target_vcode
                },
                allocated_vcode: if d.vcode is Allocated {
                  native.allocated_vcode
                } else {
                  None
                },
              }),
            })
          }
        },
      })
    } else {
      None
    }
    let entry = native_compiler.compile_body_code(
      ir_func,
      wasm_validation_context,
      function_index=func_idx,
      signature=wasm_function_signature(func_type),
      diagnostics=native_observer,
      promotion~,
    ) catch {
      err => {
        let message = err.to_string()
        report_function(func_idx, Failed, Some(message))
        if observer is Some(d) {
          (d.on_function)({
            index: func_idx,
            name: func_name,
            milkir: before,
            optimized: if d.optimized {
              ir_dump
            } else {
              None
            },
            native: Err(message),
          })
        }
        raise LoweringFailed(func_idx, message)
      }
    }
    let function_finalization_tick = if perf_on && @perf.detail_enabled() {
      Some(@perf.tick_now())
    } else {
      None
    }
    if scalar_cache is Some(cache) {
      (cache.record)(entry)
    }
    functions.push(entry)
    if check_cancel() {
      raise Cancelled
    }
    report_function(func_idx, Link, None)
    if perf_on {
      if function_finalization_tick is Some(tick) {
        @perf.record_compile_subphase_us(
          "function_finalization",
          @perf.elapsed_us(tick),
        )
      }
      if function_preparation_tick is Some(tick) {
        @perf.record_function_compile_us(@perf.elapsed_us(tick))
      }
      @perf.finish_function(
        @optimize.instruction_count(ir_func),
        entry.code.length(),
      )
    }
    if debug_db is Some(db) {
      let (vcode, allocation) = debug_vcode.unwrap().val.unwrap()
      db.set(
        func_idx,
        JITFunctionDebug(
          ir_dump.unwrap(),
          vcode,
          allocation,
          entry.code
          .map(fn(byte) { @types.to_hex_byte(byte.to_int()) })
          .join(" "),
        ),
      )
    }
    compiled_count = compiled_count + 1
    if on_debug is Some(log_debug) &&
      total_compile_funcs > 10 &&
      (compiled_count % 10 == 0 || compiled_count == total_compile_funcs) {
      log_debug(
        "JIT: Compiled \{compiled_count}/\{total_compile_funcs} functions",
      )
    }
  }
  if promotion is Some({ body, .. }) {
    compile_body(body, num_imports + body, None)
  } else {
    compile_planned_functions(
      mod_.codes.length(),
      num_imports,
      compile_mask,
      diagnostics,
      compile_body,
    )
  }
  if manifest.policy.call_binding is DirectBody &&
    !link_module_functions(functions) {
    let message = "module code image exceeds the native size limit"
    emit_compile_progress(
      on_progress,
      Failed,
      progress_start,
      total_compile_funcs,
      compiled_count,
      message=Some(message),
    )
    raise TargetFailed(message)
  }
  if module_tick is Some(tick) {
    @perf.set_module_compile_us(preparation_us + @perf.elapsed_us(tick))
  }
  emit_compile_progress(
    on_progress,
    Done,
    progress_start,
    total_compile_funcs,
    compiled_count,
  )
  let manifest = {
    ..manifest,
    required_cpu_features: native_compiler.emitted_cpu_features(),
  }
  ({ manifest, imports, functions, }, debug_db)
}

///|
#cfg(target="native")
fn cross_compilation_abi() -> @artifact.OperatingSystemAbi raise JitPipelineError {
  host_operating_system_abi()
}

///|
/// Portable builds produce baseline artifacts for the Linux GNU ABI.
#cfg(not(target="native"))
fn cross_compilation_abi() -> @artifact.OperatingSystemAbi {
  LinuxGnu
}
