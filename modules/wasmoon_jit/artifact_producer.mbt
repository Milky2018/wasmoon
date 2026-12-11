///|
/// Version of the Wasmoon internal JIT calling and runtime contract.
pub const WASMOON_JIT_ABI_VERSION : Int32 = 8

///|
/// Revision of the current direct native target code generator.
///
/// Advance this value whenever compiler changes can alter emitted code while
/// preserving the artifact format and JIT ABI. Persistent caches use it as part
/// of their compatibility identity.
pub const WASMOON_CODEGEN_REVISION : String = "direct-vcode-75"

///|
const AARCH64_LSE_FEATURE : String = "aarch64-lse"

///|
const X64_POPCNT_FEATURE : String = "x64-popcnt"

///|
const X64_LZCNT_FEATURE : String = "x64-lzcnt"

///|
const X64_BMI1_FEATURE : String = "x64-bmi1"

///|
const X64_BMI2_FEATURE : String = "x64-bmi2"

///|
const X64_AVX_FEATURE : String = "x64-avx"

///|
const X64_POPCNT_BIT : Int32 = 1

///|
const X64_LZCNT_BIT : Int32 = 2

///|
const X64_BMI1_BIT : Int32 = 4

///|
const X64_BMI2_BIT : Int32 = 8

///|
const X64_AVX_BIT : Int32 = 16

///|
fn append_x64_features_from_mask(
  out : Array[@artifact.CpuFeature],
  mask : Int32,
) -> Unit {
  if (mask & X64_POPCNT_BIT) != 0 {
    out.push({ name: X64_POPCNT_FEATURE, })
  }
  if (mask & X64_LZCNT_BIT) != 0 {
    out.push({ name: X64_LZCNT_FEATURE, })
  }
  if (mask & X64_BMI1_BIT) != 0 {
    out.push({ name: X64_BMI1_FEATURE, })
  }
  if (mask & X64_BMI2_BIT) != 0 {
    out.push({ name: X64_BMI2_FEATURE, })
  }
  if (mask & X64_AVX_BIT) != 0 {
    out.push({ name: X64_AVX_FEATURE, })
  }
}

///|
pub fn host_cpu_features() -> Array[@artifact.CpuFeature] {
  let features : Array[@artifact.CpuFeature] = []
  if @platform.has_aarch64_lse() {
    features.push({ name: AARCH64_LSE_FEATURE, })
  }
  append_x64_features_from_mask(features, @platform.x64_feature_mask())
  features
}

///|
fn contains_atomic_add(body : ReadOnlyArray[@types.Instruction]) -> Bool {
  body.any(fn(instruction) {
    match instruction {
      // WebAssembly subopcodes for the seven integer RMW-add forms.
      Atomic(op, _, _, _) => op >= 0x1E && op <= 0x24
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
        contains_atomic_add(body)
      If(_, yes, no) => contains_atomic_add(yes) || contains_atomic_add(no)
      _ => false
    }
  })
}

///|
fn collect_x64_feature_usage(body : ReadOnlyArray[@types.Instruction]) -> Int32 {
  let mut used = 0
  for instruction in body {
    match instruction {
      Block(_, inner) | Loop(_, inner) | TryTable(_, _, inner) =>
        used = used | collect_x64_feature_usage(inner)
      If(_, yes, no) =>
        used = used |
          collect_x64_feature_usage(yes) |
          collect_x64_feature_usage(no)
      I32Popcnt | I64Popcnt => used = used | X64_POPCNT_BIT
      I32Clz | I64Clz => used = used | X64_LZCNT_BIT
      I32Ctz | I64Ctz | I32And | I64And => used = used | X64_BMI1_BIT
      I32Shl
      | I32ShrS
      | I32ShrU
      | I32Rotl
      | I32Rotr
      | I64Shl
      | I64ShrS
      | I64ShrU
      | I64Rotl
      | I64Rotr => used = used | X64_BMI2_BIT
      Select
      | SelectTyped(_)
      | F32Const(_)
      | F64Const(_)
      | V128Const(_)
      | F32Neg
      | F32Abs
      | F32Copysign
      | F64Neg
      | F64Abs
      | F64Copysign
      | F32Add
      | F32Sub
      | F32Mul
      | F32Div
      | F64Add
      | F64Sub
      | F64Mul
      | F64Div
      | V128And
      | V128AndNot
      | V128Or
      | V128Xor
      | V128Bitselect
      | I8x16NarrowI16x8S
      | I8x16NarrowI16x8U
      | I16x8NarrowI32x4S
      | I16x8NarrowI32x4U
      | I8x16Add
      | I8x16AddSatS
      | I8x16AddSatU
      | I8x16Sub
      | I8x16SubSatS
      | I8x16SubSatU
      | I8x16MinS
      | I8x16MinU
      | I8x16MaxS
      | I8x16MaxU
      | I8x16AvgrU
      | I16x8Q15MulrSatS
      | I16x8Add
      | I16x8AddSatS
      | I16x8AddSatU
      | I16x8Sub
      | I16x8SubSatS
      | I16x8SubSatU
      | I16x8Mul
      | I16x8MinS
      | I16x8MinU
      | I16x8MaxS
      | I16x8MaxU
      | I16x8AvgrU
      | I32x4Add
      | I32x4Sub
      | I32x4Mul
      | I32x4MinS
      | I32x4MinU
      | I32x4MaxS
      | I32x4MaxU
      | I32x4DotI16x8S
      | I64x2Add
      | I64x2Sub
      | F32x4Add
      | F32x4Sub
      | F32x4Mul
      | F32x4Div
      | F32x4Pmin
      | F32x4Pmax
      | F32x4RelaxedMin
      | F32x4RelaxedMax
      | F64x2Add
      | F64x2Sub
      | F64x2Mul
      | F64x2Div
      | F64x2Pmin
      | F64x2Pmax
      | F64x2RelaxedMin
      | F64x2RelaxedMax
      | I8x16RelaxedLaneselect
      | I16x8RelaxedLaneselect
      | I32x4RelaxedLaneselect
      | I64x2RelaxedLaneselect
      | I16x8RelaxedQ15mulrS
      | I16x8RelaxedDotI8x16I7x16S
      | I32x4RelaxedDotI8x16I7x16AddS => used = used | X64_AVX_BIT
      _ => ()
    }
  }
  used
}

///|
/// Select optional host features only for modules that contain eligible
/// operations. Other artifacts keep the baseline profile.
pub fn wasm_host_cpu_requirements(
  mod_ : @types.Module,
) -> Array[@artifact.CpuFeature] {
  let features : Array[@artifact.CpuFeature] = []
  let shared = mod_.memories.any(memory => memory.is_shared) ||
    mod_.imports.any(item => item.desc is Memory(memory) && memory.is_shared)
  if shared &&
    @platform.has_aarch64_lse() &&
    mod_.codes.any(code => contains_atomic_add(code.body)) {
    features.push({ name: AARCH64_LSE_FEATURE, })
  }
  let host_x64 = @platform.x64_feature_mask()
  if host_x64 != 0 {
    let mut used = 0
    for code in mod_.codes {
      used = used | collect_x64_feature_usage(code.body)
      if (used & host_x64) == host_x64 {
        break
      }
    }
    append_x64_features_from_mask(features, used & host_x64)
  }
  features
}

///|
fn artifact_architecture(target : NativeTarget) -> @code_object.Architecture {
  match target {
    X64 => X64
    AArch64 => AArch64
  }
}

///|
pub fn host_native_target() -> NativeTarget raise JitPipelineError {
  match @platform.target_arch() {
    1 => X64
    2 => AArch64
    value => raise UnsupportedHostArchitecture(tag=value)
  }
}

///|
pub fn artifact_module_identity(
  name : String,
  source_module : Bytes,
  semantic_features : Bytes,
) -> @artifact.ModuleIdentity {
  {
    name,
    source_digest: {
      bytes: Bytes::from_iter(@crypto.sha256(source_module).iter()),
    },
    semantic_features_digest: {
      bytes: Bytes::from_iter(@crypto.sha256(semantic_features).iter()),
    },
  }
}

///|
/// Build the exact compatibility manifest for a selected target.
///
/// `required_cpu_features` contains only optional features beyond the baseline
/// architecture contract. AArch64 Advanced SIMD and x64 SSE2 are baseline
/// requirements of the corresponding Wasmoon targets and are therefore not
/// repeated here.
pub fn build_artifact_manifest(
  target : NativeTarget,
  operating_system_abi : @artifact.OperatingSystemAbi,
  module_identity~ : @artifact.ModuleIdentity,
  policy~ : @artifact.CompilationPolicy,
  required_cpu_features~ : Array[@artifact.CpuFeature] = [],
  context_shape~ : ContextShape = Legacy,
) -> @artifact.CompatibilityManifest {
  {
    format_version: @artifact.FORMAT_VERSION,
    target: {
      architecture: artifact_architecture(target),
      operating_system_abi,
      endianness: Little,
      pointer_width: Bits64,
    },
    required_cpu_features: required_cpu_features.copy(),
    jit_abi_version: WASMOON_JIT_ABI_VERSION,
    codegen_revision: if offset_reference_codegen_enabled {
      WASMOON_CODEGEN_REVISION + "-offset-experiment-11"
    } else {
      WASMOON_CODEGEN_REVISION
    },
    module_identity,
    policy,
    context_shape,
  }
}

///|
pub fn host_operating_system_abi() -> @artifact.OperatingSystemAbi raise JitPipelineError {
  match @platform.operating_system_abi_tag() {
    1 => MacOS
    2 => LinuxGnu
    3 => LinuxMusl
    4 => WindowsMsvc
    value => raise UnsupportedHostOsAbi(tag=value)
  }
}

///|
/// Build a manifest for the current process without guessing an unsupported
/// architecture or operating-system ABI.
pub fn build_host_artifact_manifest(
  module_identity~ : @artifact.ModuleIdentity,
  policy~ : @artifact.CompilationPolicy,
  required_cpu_features~ : Array[@artifact.CpuFeature] = [],
  context_shape~ : ContextShape = Legacy,
) -> @artifact.CompatibilityManifest raise JitPipelineError {
  build_artifact_manifest(
    host_native_target(),
    host_operating_system_abi(),
    module_identity~,
    policy~,
    required_cpu_features~,
    context_shape~,
  )
}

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
    codegen_revision: manifest.codegen_revision,
    module_identity: manifest.module_identity,
    policy: manifest.policy,
    context_shape: manifest.context_shape,
    runtime_symbols: runtime_symbols.copy(),
    data_symbols: data_symbols.copy(),
  }
}

///|
fn wasm_value_type(ty : @types.ValueType) -> @native.ValueType {
  match ty {
    I32 => I32
    I64 => I64
    F32 => F32
    F64 => F64
    V128 => V128
    FuncRef
    | ExternRef
    | RefFunc
    | RefExtern
    | RefFuncTyped(_)
    | RefNullFuncTyped(_)
    | ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont
    | AnyRef
    | ExnRef
    | StructRef
    | ArrayRef
    | RefStruct(_)
    | RefNullStruct(_)
    | RefArray(_)
    | RefNullArray(_)
    | RefAny
    | RefEq
    | RefNullEq
    | RefI31
    | RefNullI31
    | RefStructAbs
    | RefArrayAbs
    | RefNone
    | NullRef
    | NullFuncRef
    | NullExnRef
    | NullExternRef => GcRef64
  }
}

///|
pub fn wasm_function_signature(
  function_type : @types.FuncType,
) -> @native.Signature {
  Signature(
    function_type.params[:].map(wasm_value_type),
    function_type.results[:].map(wasm_value_type),
  )
}

///|
fn wasm_function_symbol(function_index : Int32) -> String {
  "wasm.func.\{function_index}"
}

///|
pub fn wasm_import_identity(
  function_index : Int32,
  module_name : String,
  function_name : String,
  function_type : @types.FuncType,
) -> @artifact.ImportIdentity {
  {
    function_index,
    module_name,
    function_name,
    symbol: ExternalSymbol(wasm_function_symbol(function_index)),
    signature: wasm_function_signature(function_type),
  }
}

///|
fn artifact_function_from_code_object(
  object : @code_object.UnlinkedCodeObject,
  frame_size~ : Int32,
  function_index~ : Int32,
  signature~ : @native.Signature,
) -> @artifact.FunctionCode {
  {
    identity: {
      function_index,
      symbol: CodeSymbol(wasm_function_symbol(function_index)),
      signature,
    },
    entry_offset: 0,
    frame_size,
    code: object.code(),
    relocations: object.relocations(),
    sources: object.sources(),
    traps: object.traps(),
    safepoints: object.safepoints(),
    unwind: object.unwind(),
  }
}

///|
/// Compile one verified Wasm MilkIR body directly into the final unlinked
/// artifact representation. Symbolic relocations are retained unchanged.
struct NativeCompiler {
  countdown_leaves : Set[Int32]
  countdown_callers : Set[Int32]
  countdown_entries : Set[@native.CodeSymbol]
  backend : NativeBackend
  context_layout : VMContextLayout
}

///|
pub fn NativeCompiler::NativeCompiler(
  target : NativeTarget,
  context_shape~ : ContextShape = Legacy,
) -> NativeCompiler {
  native_compiler(
    target,
    context_shape,
    false,
    @x64_target.X64Features::baseline(),
  )
}

///|
fn x64_features_from_manifest(
  required_cpu_features : Array[@artifact.CpuFeature],
) -> @x64_target.X64Features {
  let mut popcnt = false
  let mut lzcnt = false
  let mut bmi1 = false
  let mut bmi2 = false
  let mut avx = false
  for feature in required_cpu_features {
    if feature.name == X64_POPCNT_FEATURE {
      popcnt = true
    } else if feature.name == X64_LZCNT_FEATURE {
      lzcnt = true
    } else if feature.name == X64_BMI1_FEATURE {
      bmi1 = true
    } else if feature.name == X64_BMI2_FEATURE {
      bmi2 = true
    } else if feature.name == X64_AVX_FEATURE {
      avx = true
    }
  }
  { popcnt, lzcnt, bmi1, bmi2, avx, }
}

///|
/// Select code generation from the same manifest that is verified at install.
pub fn NativeCompiler::for_manifest(
  manifest : @artifact.CompatibilityManifest,
) -> NativeCompiler {
  let target : NativeTarget = match manifest.target.architecture {
    AArch64 => AArch64
    X64 => X64
  }
  native_compiler(
    target,
    manifest.context_shape,
    manifest.required_cpu_features.any(feature => {
      feature.name == AARCH64_LSE_FEATURE
    }),
    x64_features_from_manifest(manifest.required_cpu_features),
  )
}

///|
fn native_compiler(
  target : NativeTarget,
  context_shape : ContextShape,
  lse_atomic_add : Bool,
  x64_features : @x64_target.X64Features,
) -> NativeCompiler {
  {
    countdown_leaves: Set([]),
    countdown_callers: Set([]),
    countdown_entries: Set([]),
    backend: NativeBackend::new(target, lse_atomic_add~, x64_features~),
    context_layout: shaped_vmcontext_layout(context_shape),
  }
}

///|
pub fn compile_wasm_body_artifact_function(
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  target : NativeTarget,
  function_index~ : Int32,
  signature~ : @native.Signature,
  context_shape~ : ContextShape = Legacy,
) -> @artifact.FunctionCode raise JitPipelineError {
  NativeCompiler(target, context_shape~).compile_wasm_body_artifact_function(
    function,
    validation_context,
    function_index~,
    signature~,
  )
}

///|
/// Compile one function while retaining target allocator scratch capacity for
/// the next serial call on this compiler.
pub fn NativeCompiler::compile_wasm_body_artifact_function(
  self : NativeCompiler,
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  function_index~ : Int32,
  signature~ : @native.Signature,
) -> @artifact.FunctionCode raise JitPipelineError {
  if function_index < 0 {
    raise InvalidFunctionIndex(index=function_index)
  }
  let leaf = self.countdown_leaves.contains(function_index)
  let candidate = leaf ||
    (
      self.countdown_callers.contains(function_index) &&
      !self.countdown_entries.is_empty()
    )
  fn compile(
    calls : @aarch64_target.CountdownCalls?,
  ) -> (@code_object.UnlinkedCodeObject, Int32) raise JitPipelineError {
    self.compile_wasm_body(
      function,
      validation_context,
      function_index~,
      countdown_calls?=calls,
      record_metrics=@perf.enabled(),
    )
  }
  let (object, frame_size) = if candidate {
    let calls : @aarch64_target.CountdownCalls = {
      leaf,
      binding_offset: PollLayoutField::PollBudget.offset(),
      accepts: target => self.countdown_entries.contains(target),
    }
    try {
      let result = compile(Some(calls))
      if leaf {
        self.countdown_entries.insert(CodeSymbol("wasm.func.\{function_index}"))
      }
      result
    } catch {
      AArch64CompilationFailed(cause=CountdownConventionDeclined) =>
        compile(None)
      error => raise error
    }
  } else {
    compile(None)
  }
  let packaging_tick = detail_metrics_tick(@perf.enabled())
  let result = artifact_function_from_code_object(
    object,
    frame_size~,
    function_index~,
    signature~,
  )
  record_compile_subphase("artifact_packaging", packaging_tick)
  result
}
