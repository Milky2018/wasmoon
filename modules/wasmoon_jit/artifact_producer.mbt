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
fn is_xmm_value_type(ty : @types.ValueType) -> Bool {
  ty is (F32 | F64 | V128)
}

///|
fn v128_const_uses_rip_pool(bytes : Bytes) -> Bool {
  if bytes.length() != 16 {
    return false
  }
  let mut low = 0UL
  let mut high = 0UL
  for i in 0..<8 {
    low = low | (bytes[i].to_uint64() << (i * 8))
    high = high | (bytes[8 + i].to_uint64() << (i * 8))
  }
  if low == 0UL && high == 0UL {
    return false
  }
  if low == 0xFFFFFFFFFFFFFFFFUL && high == 0xFFFFFFFFFFFFFFFFUL {
    return false
  }
  if low == high {
    return (low & 0xFFFFFFFFUL) != low >> 32
  }
  high != 0UL
}

///|
priv struct X64BodyScan {
  mut direct_mask : Int32
  mut has_i32_and : Bool
  mut has_i32_xor : Bool
  mut has_i32_neg1 : Bool
  mut has_i64_and : Bool
  mut has_i64_xor : Bool
  mut has_i64_neg1 : Bool
  mut has_i32_shl : Bool
  mut has_i32_shru : Bool
  mut has_i32_merge : Bool
  mut has_i64_shl : Bool
  mut has_i64_shru : Bool
  mut has_i64_merge : Bool
  mut has_untyped_select : Bool
  mut has_xmm_producer : Bool
  mut has_global_get : Bool
  mut has_type_producer : Bool
}

///|
fn scan_x64_body(
  body : ReadOnlyArray[@types.Instruction],
  scan : X64BodyScan,
) -> Unit {
  let mut prev_is_i32_const = false
  let mut prev_is_i64_const = false
  for instruction in body {
    let mut cur_is_i32_const = false
    let mut cur_is_i64_const = false
    match instruction {
      Block(_, inner) | Loop(_, inner) | TryTable(_, _, inner) =>
        scan_x64_body(inner, scan)
      If(_, yes, no) => {
        scan_x64_body(yes, scan)
        scan_x64_body(no, scan)
      }
      I32Const(v) => {
        cur_is_i32_const = true
        if v == -1 {
          scan.has_i32_neg1 = true
        }
      }
      I64Const(v) => {
        cur_is_i64_const = true
        if v == -1L {
          scan.has_i64_neg1 = true
        }
      }
      I32Popcnt | I64Popcnt =>
        scan.direct_mask = scan.direct_mask | X64_POPCNT_BIT
      I32Clz | I64Clz => scan.direct_mask = scan.direct_mask | X64_LZCNT_BIT
      I32Ctz | I64Ctz => scan.direct_mask = scan.direct_mask | X64_BMI1_BIT
      I32And => scan.has_i32_and = true
      I64And => scan.has_i64_and = true
      I32Xor => {
        scan.has_i32_xor = true
        scan.has_i32_merge = true
      }
      I64Xor => {
        scan.has_i64_xor = true
        scan.has_i64_merge = true
      }
      I32Or | I32Add => scan.has_i32_merge = true
      I64Or | I64Add => scan.has_i64_merge = true
      I32Rotl | I32Rotr =>
        if prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      I64Rotl | I64Rotr =>
        if prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      I32Shl => {
        scan.has_i32_shl = true
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      }
      I32ShrU => {
        scan.has_i32_shru = true
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      }
      I32ShrS =>
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      I64Shl => {
        scan.has_i64_shl = true
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      }
      I64ShrU => {
        scan.has_i64_shru = true
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      }
      I64ShrS =>
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
      Select => scan.has_untyped_select = true
      SelectTyped(tys) =>
        if tys.any(is_xmm_value_type) {
          scan.direct_mask = scan.direct_mask | X64_AVX_BIT
          scan.has_xmm_producer = true
        }
      GlobalGet(_) => scan.has_global_get = true
      Call(_)
      | CallIndirect(_, _)
      | CallRef(_)
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | StructGet(_, _)
      | ArrayGet(_) => scan.has_type_producer = true
      V128Const(bytes) => {
        scan.has_xmm_producer = true
        if v128_const_uses_rip_pool(bytes) {
          scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        }
      }
      F32Const(_)
      | F64Const(_)
      | F32Load(_, _, _)
      | F64Load(_, _, _)
      | F32Abs
      | F32Neg
      | F32Ceil
      | F32Floor
      | F32Trunc
      | F32Nearest
      | F32Sqrt
      | F32Min
      | F32Max
      | F32Copysign
      | F64Abs
      | F64Neg
      | F64Ceil
      | F64Floor
      | F64Trunc
      | F64Nearest
      | F64Sqrt
      | F64Min
      | F64Max
      | F64Copysign
      | F32ConvertI32S
      | F32ConvertI32U
      | F32ConvertI64S
      | F32ConvertI64U
      | F32DemoteF64
      | F64ConvertI32S
      | F64ConvertI32U
      | F64ConvertI64S
      | F64ConvertI64U
      | F64PromoteF32
      | F32ReinterpretI32
      | F64ReinterpretI64
      | V128Load(_, _, _)
      | V128Load8x8S(_, _, _)
      | V128Load8x8U(_, _, _)
      | V128Load16x4S(_, _, _)
      | V128Load16x4U(_, _, _)
      | V128Load32x2S(_, _, _)
      | V128Load32x2U(_, _, _)
      | V128Load8Splat(_, _, _)
      | V128Load16Splat(_, _, _)
      | V128Load32Splat(_, _, _)
      | V128Load64Splat(_, _, _)
      | V128Load32Zero(_, _, _)
      | V128Load64Zero(_, _, _)
      | V128Load8Lane(_, _, _, _)
      | V128Load16Lane(_, _, _, _)
      | V128Load32Lane(_, _, _, _)
      | V128Load64Lane(_, _, _, _)
      | I8x16Splat
      | I16x8Splat
      | I32x4Splat
      | I64x2Splat
      | F32x4Splat
      | F64x2Splat => scan.has_xmm_producer = true
      F32Add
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
      | I8x16Shuffle(_)
      | I8x16Swizzle
      | I8x16Popcnt
      | I32x4ExtAddPairwiseI16x8U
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
      | I32x4RelaxedDotI8x16I7x16AddS => {
        scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        scan.has_xmm_producer = true
      }
      _ => ()
    }
    prev_is_i32_const = cur_is_i32_const
    prev_is_i64_const = cur_is_i64_const
  }
}

///|
fn module_has_xmm_global(mod_ : @types.Module) -> Bool {
  mod_.globals.any(g => is_xmm_value_type(g.type_.value_type)) ||
  mod_.imports.any(imp => {
    imp.desc is Global(gt) && is_xmm_value_type(gt.value_type)
  })
}

///|
fn module_has_xmm_composite_result(mod_ : @types.Module) -> Bool {
  mod_.types.any(sub => {
    match sub.composite {
      Func(ft) => ft.results.any(is_xmm_value_type)
      Struct(st) =>
        st.fields.any(f => f.storage_type is Val(vt) && is_xmm_value_type(vt))
      Array(at) => at.element.storage_type is Val(vt) && is_xmm_value_type(vt)
      Cont(_) => false
    }
  })
}

///|
fn collect_x64_function_feature_usage(
  mod_ : @types.Module,
  code_index : Int32,
  code : @types.FunctionCode,
  xmm_globals : Bool,
  xmm_composite : Bool,
) -> Int32 {
  let scan : X64BodyScan = {
    direct_mask: 0,
    has_i32_and: false,
    has_i32_xor: false,
    has_i32_neg1: false,
    has_i64_and: false,
    has_i64_xor: false,
    has_i64_neg1: false,
    has_i32_shl: false,
    has_i32_shru: false,
    has_i32_merge: false,
    has_i64_shl: false,
    has_i64_shru: false,
    has_i64_merge: false,
    has_untyped_select: false,
    has_xmm_producer: false,
    has_global_get: false,
    has_type_producer: false,
  }
  scan_x64_body(code.body, scan)
  let mut used = scan.direct_mask
  if (scan.has_i32_and && scan.has_i32_xor && scan.has_i32_neg1) ||
    (scan.has_i64_and && scan.has_i64_xor && scan.has_i64_neg1) {
    used = used | X64_BMI1_BIT
  }
  if (scan.has_i32_shl && scan.has_i32_shru && scan.has_i32_merge) ||
    (scan.has_i64_shl && scan.has_i64_shru && scan.has_i64_merge) {
    used = used | X64_BMI2_BIT
  }
  if scan.has_untyped_select && (used & X64_AVX_BIT) == 0 {
    let sig_has_xmm = if code_index >= 0 && code_index < mod_.funcs.length() {
      let type_idx = mod_.funcs[code_index]
      if type_idx >= 0 && type_idx < mod_.types.length() {
        match mod_.types[type_idx].composite {
          Func(ft) =>
            ft.params.any(is_xmm_value_type) ||
            ft.results.any(is_xmm_value_type)
          _ => false
        }
      } else {
        false
      }
    } else {
      false
    }
    if scan.has_xmm_producer ||
      sig_has_xmm ||
      code.locals.any(is_xmm_value_type) ||
      (scan.has_global_get && xmm_globals) ||
      (scan.has_type_producer && xmm_composite) {
      used = used | X64_AVX_BIT
    }
  }
  used
}

///|
/// Select optional host features only for modules that contain eligible
/// operations on the requested target. Cross-target compilation never records
/// host features from a different architecture.
pub fn wasm_host_cpu_requirements(
  mod_ : @types.Module,
  target? : NativeTarget,
) -> Array[@artifact.CpuFeature] {
  let effective_target : NativeTarget? = match target {
    Some(selected) => Some(selected)
    None =>
      match @platform.target_arch() {
        1 => Some(X64)
        2 => Some(AArch64)
        _ => None
      }
  }
  let features : Array[@artifact.CpuFeature] = []
  match effective_target {
    Some(AArch64) => {
      let shared = mod_.memories.any(memory => memory.is_shared) ||
        mod_.imports.any(item => item.desc is Memory(memory) && memory.is_shared)
      if @platform.target_arch() == 2 &&
        shared &&
        @platform.has_aarch64_lse() &&
        mod_.codes.any(code => contains_atomic_add(code.body)) {
        features.push({ name: AARCH64_LSE_FEATURE, })
      }
    }
    Some(X64) => {
      let host_x64 = if @platform.target_arch() == 1 {
        @platform.x64_feature_mask()
      } else {
        0
      }
      if host_x64 != 0 {
        let xmm_globals = module_has_xmm_global(mod_)
        let xmm_composite = module_has_xmm_composite_result(mod_)
        let mut used = 0
        for code_index, code in mod_.codes {
          used = used |
            collect_x64_function_feature_usage(
              mod_, code_index, code, xmm_globals, xmm_composite,
            )
          if (used & host_x64) == host_x64 {
            break
          }
        }
        append_x64_features_from_mask(features, used & host_x64)
      }
    }
    None => ()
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
