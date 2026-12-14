///|
/// Version of the Wasmoon internal JIT calling and runtime contract.
pub const WASMOON_JIT_ABI_VERSION : Int32 = 8

///|
/// Revision of the current direct native target code generator.
///
/// Advance this value whenever compiler changes can alter emitted code while
/// preserving the artifact format and JIT ABI. Persistent caches use it as part
/// of their compatibility identity.
pub const WASMOON_CODEGEN_REVISION : String = "direct-vcode-80"

///|
extern "c" fn codegen_layout() -> Bytes = "wasmoon_codegen_layout"

///|
let native_codegen_revision : String = {
  let layout = @hex.encode(Bytes::from_array(@crypto.sha256(codegen_layout())))
  let mode = if offset_reference_codegen_enabled {
    "-offset-experiment-11"
  } else {
    ""
  }
  "\{WASMOON_CODEGEN_REVISION}-\{layout}\{mode}"
}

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
const X64_FMA_FEATURE : String = "x64-fma"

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
const X64_FMA_BIT : Int32 = 32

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
  if (mask & X64_FMA_BIT) != 0 {
    out.push({ name: X64_FMA_FEATURE, })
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
}

///|
priv struct X64ModuleScanEnv {
  mod_ : @types.Module
  func_types : Array[@types.FuncType?]
  global_is_xmm : Array[Bool]
  tag_types : Array[@types.FuncType?]
}

///|
fn build_x64_module_scan_env(mod_ : @types.Module) -> X64ModuleScanEnv {
  let func_types : Array[@types.FuncType?] = []
  let global_is_xmm : Array[Bool] = []
  let tag_types : Array[@types.FuncType?] = []
  for imp in mod_.imports {
    match imp.desc {
      Func(type_idx) => func_types.push(mod_.func_type_at(type_idx))
      Global(gt) => global_is_xmm.push(is_xmm_value_type(gt.value_type))
      Tag(type_idx) => tag_types.push(mod_.func_type_at(type_idx))
      _ => ()
    }
  }
  for type_idx in mod_.funcs {
    func_types.push(mod_.func_type_at(type_idx))
  }
  for g in mod_.globals {
    global_is_xmm.push(is_xmm_value_type(g.type_.value_type))
  }
  for tag in mod_.tags {
    tag_types.push(mod_.func_type_at(tag.type_idx))
  }
  { mod_, func_types, global_is_xmm, tag_types, }
}

///|
fn cont_func_type_at(
  mod_ : @types.Module,
  cont_type_idx : Int32,
) -> @types.FuncType? {
  match mod_.types.get(cont_type_idx) {
    Some(sub) =>
      match sub.composite {
        Cont(func_type_idx) => mod_.func_type_at(func_type_idx)
        _ => None
      }
    None => None
  }
}

///|
fn block_type_signature(
  mod_ : @types.Module,
  bt : @types.BlockType,
) -> (ArrayView[@types.ValueType], ArrayView[@types.ValueType]) {
  match bt {
    Empty => ([], [])
    Value(vt) => ([], [vt])
    MultiValue(results) => ([], results[:])
    InlineType(params, results) => (params[:], results[:])
    TypeIndex(type_idx) =>
      match mod_.func_type_at(type_idx) {
        Some(ft) => (ft.params[:], ft.results[:])
        None => ([], [])
      }
  }
}

///|
fn pop_stack_n(stack : Array[Bool], count : Int32) -> Unit {
  for _ in 0..<count {
    let _ = stack.pop()
  }
}

///|
fn push_value_types(
  stack : Array[Bool],
  types : ArrayView[@types.ValueType],
) -> Unit {
  for vt in types {
    stack.push(is_xmm_value_type(vt))
  }
}

///|
fn scan_x64_body(
  env : X64ModuleScanEnv,
  local_is_xmm : Array[Bool],
  body : ReadOnlyArray[@types.Instruction],
  block_params : ArrayView[@types.ValueType],
  scan : X64BodyScan,
) -> Unit {
  let stack : Array[Bool] = []
  push_value_types(stack, block_params)
  let mut prev_is_i32_const = false
  let mut prev_is_i64_const = false
  let mut unreachable_tail = false
  for instruction in body {
    if unreachable_tail {
      // Dead instructions after an unconditional control transfer in the same
      // structured block are never executed or lowered to machine code.
      continue
    }
    let mut cur_is_i32_const = false
    let mut cur_is_i64_const = false
    match instruction {
      Nop | DataDrop(_) | ElemDrop(_) => ()
      Unreachable
      | Br(_)
      | BrTable(_, _)
      | Return
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | Throw(_)
      | ThrowRef => {
        stack.clear()
        unreachable_tail = true
      }
      Block(bt, inner) | Loop(bt, inner) | TryTable(bt, _, inner) => {
        let (params, results) = block_type_signature(env.mod_, bt)
        pop_stack_n(stack, params.length())
        scan_x64_body(env, local_is_xmm, inner, params, scan)
        push_value_types(stack, results)
      }
      If(bt, yes, no) => {
        let _ = stack.pop()
        let (params, results) = block_type_signature(env.mod_, bt)
        pop_stack_n(stack, params.length())
        scan_x64_body(env, local_is_xmm, yes, params, scan)
        scan_x64_body(env, local_is_xmm, no, params, scan)
        push_value_types(stack, results)
      }
      BrIf(_) | BrOnNonNull(_) => {
        let _ = stack.pop()
      }
      BrOnNull(_) | BrOnCast(_, _, _) | BrOnCastFail(_, _, _) => {
        let _ = stack.pop()
        stack.push(false)
      }
      Call(func_idx) =>
        match env.func_types.get(func_idx) {
          Some(Some(ft)) => {
            pop_stack_n(stack, ft.params.length())
            push_value_types(stack, ft.results[:])
          }
          _ => stack.clear()
        }
      CallIndirect(type_idx, _) | CallRef(type_idx) => {
        let _ = stack.pop()
        match env.mod_.func_type_at(type_idx) {
          Some(ft) => {
            pop_stack_n(stack, ft.params.length())
            push_value_types(stack, ft.results[:])
          }
          None => stack.clear()
        }
      }
      ContNew(_) => {
        let _ = stack.pop()
        stack.push(false)
      }
      ContBind(input_idx, output_idx) => {
        let bound_count = match
          (
            cont_func_type_at(env.mod_, input_idx),
            cont_func_type_at(env.mod_, output_idx),
          ) {
          (Some(before), Some(after)) if before.params.length() >=
            after.params.length() =>
            before.params.length() - after.params.length()
          _ => 0
        }
        pop_stack_n(stack, 1 + bound_count)
        stack.push(false)
      }
      Suspend(tag_idx) =>
        match env.tag_types.get(tag_idx) {
          Some(Some(ft)) => {
            pop_stack_n(stack, ft.params.length())
            push_value_types(stack, ft.results[:])
          }
          _ => stack.clear()
        }
      Resume(cont_idx, _) =>
        match cont_func_type_at(env.mod_, cont_idx) {
          Some(ft) => {
            pop_stack_n(stack, 1 + ft.params.length())
            push_value_types(stack, ft.results[:])
          }
          None => stack.clear()
        }
      ResumeThrow(cont_idx, tag_idx, _) => {
        let tag_params = match env.tag_types.get(tag_idx) {
          Some(Some(ft)) => ft.params.length()
          _ => 0
        }
        pop_stack_n(stack, 1 + tag_params)
        match cont_func_type_at(env.mod_, cont_idx) {
          Some(ft) => push_value_types(stack, ft.results[:])
          None => stack.clear()
        }
      }
      ResumeThrowRef(cont_idx, _) => {
        pop_stack_n(stack, 2)
        match cont_func_type_at(env.mod_, cont_idx) {
          Some(ft) => push_value_types(stack, ft.results[:])
          None => stack.clear()
        }
      }
      Switch(cont_idx, _) =>
        match cont_func_type_at(env.mod_, cont_idx) {
          Some(ft) if !ft.params.is_empty() => {
            pop_stack_n(stack, ft.params.length())
            match ft.params[ft.params.length() - 1] {
              RefContTyped(other_idx) | RefNullContTyped(other_idx) =>
                match cont_func_type_at(env.mod_, other_idx) {
                  Some(other_ft) => push_value_types(stack, other_ft.params[:])
                  None => stack.clear()
                }
              _ => stack.clear()
            }
          }
          _ => stack.clear()
        }
      Drop => {
        let _ = stack.pop()
      }
      Select => {
        let _ = stack.pop()
        let second = stack.pop()
        let first = stack.pop()
        let selected_xmm = match (first, second) {
          (Some(a), Some(b)) => a || b
          (Some(a), None) => a
          (None, Some(b)) => b
          (None, None) => false
        }
        if selected_xmm {
          scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        }
        stack.push(selected_xmm)
      }
      SelectTyped(tys) => {
        let _ = stack.pop()
        pop_stack_n(stack, tys.length() * 2)
        for ty in tys {
          let xmm = is_xmm_value_type(ty)
          if xmm {
            scan.direct_mask = scan.direct_mask | X64_AVX_BIT
          }
          stack.push(xmm)
        }
      }
      LocalGet(idx) => stack.push(local_is_xmm.get(idx).unwrap_or(false))
      LocalSet(_) => {
        let _ = stack.pop()
      }
      LocalTee(idx) => {
        let _ = stack.pop()
        stack.push(local_is_xmm.get(idx).unwrap_or(false))
      }
      GlobalGet(idx) => stack.push(env.global_is_xmm.get(idx).unwrap_or(false))
      GlobalSet(_) => {
        let _ = stack.pop()
      }
      I32Const(v) => {
        cur_is_i32_const = true
        if v == -1 {
          scan.has_i32_neg1 = true
        }
        stack.push(false)
      }
      I64Const(v) => {
        cur_is_i64_const = true
        if v == -1L {
          scan.has_i64_neg1 = true
        }
        stack.push(false)
      }
      RefNull(_)
      | RefFunc(_)
      | MemorySize(_)
      | TableSize(_)
      | StructNewDefault(_) => stack.push(false)
      F32Const(_) | F64Const(_) => stack.push(true)
      V128Const(bytes) => {
        if v128_const_uses_rip_pool(bytes) {
          scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        }
        stack.push(true)
      }
      I32Popcnt | I64Popcnt => {
        scan.direct_mask = scan.direct_mask | X64_POPCNT_BIT
        let _ = stack.pop()
        stack.push(false)
      }
      I32Clz | I64Clz => {
        scan.direct_mask = scan.direct_mask | X64_LZCNT_BIT
        let _ = stack.pop()
        stack.push(false)
      }
      I32Ctz | I64Ctz => {
        scan.direct_mask = scan.direct_mask | X64_BMI1_BIT
        let _ = stack.pop()
        stack.push(false)
      }
      I32And => {
        scan.has_i32_and = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64And => {
        scan.has_i64_and = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32Xor => {
        scan.has_i32_xor = true
        scan.has_i32_merge = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64Xor => {
        scan.has_i64_xor = true
        scan.has_i64_merge = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32Or | I32Add => {
        scan.has_i32_merge = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64Or | I64Add => {
        scan.has_i64_merge = true
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32Rotl | I32Rotr => {
        if prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64Rotl | I64Rotr => {
        if prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32Shl => {
        scan.has_i32_shl = true
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32ShrU => {
        scan.has_i32_shru = true
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I32ShrS => {
        if !prev_is_i32_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64Shl => {
        scan.has_i64_shl = true
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64ShrU => {
        scan.has_i64_shru = true
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I64ShrS => {
        if !prev_is_i64_const {
          scan.direct_mask = scan.direct_mask | X64_BMI2_BIT
        }
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      StructNew(type_idx) => {
        let count = match env.mod_.struct_type_at(type_idx) {
          Some(st) => st.fields.length()
          None => 0
        }
        pop_stack_n(stack, count)
        stack.push(false)
      }
      StructGet(type_idx, field_idx)
      | StructGetS(type_idx, field_idx)
      | StructGetU(type_idx, field_idx) => {
        let _ = stack.pop()
        let xmm = match env.mod_.struct_type_at(type_idx) {
          Some(st) =>
            match st.fields.get(field_idx) {
              Some(f) => f.storage_type is Val(vt) && is_xmm_value_type(vt)
              None => false
            }
          None => false
        }
        stack.push(xmm)
      }
      StructSet(_, _) => pop_stack_n(stack, 2)
      ArrayNew(_) | ArrayNewData(_, _) | ArrayNewElem(_, _) | TableGrow(_) => {
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      ArrayNewDefault(_) | ArrayLen | TableGet(_) | MemoryGrow(_) => {
        let _ = stack.pop()
        stack.push(false)
      }
      ArrayNewFixed(_, length) => {
        pop_stack_n(stack, length)
        stack.push(false)
      }
      ArrayGet(type_idx) | ArrayGetS(type_idx) | ArrayGetU(type_idx) => {
        pop_stack_n(stack, 2)
        let xmm = match env.mod_.array_type_at(type_idx) {
          Some(at) =>
            at.element.storage_type is Val(vt) && is_xmm_value_type(vt)
          None => false
        }
        stack.push(xmm)
      }
      ArraySet(_)
      | TableFill(_)
      | TableCopy(_, _)
      | TableInit(_, _)
      | MemoryInit(_, _)
      | MemoryCopy(_, _)
      | MemoryFill(_) => pop_stack_n(stack, 3)
      ArrayFill(_) | ArrayInitData(_, _) | ArrayInitElem(_) =>
        pop_stack_n(stack, 4)
      ArrayCopy(_, _) => pop_stack_n(stack, 5)
      Atomic(op, _, _, _) =>
        if op == 0x00 || (op >= 0x1E && op <= 0x47) {
          pop_stack_n(stack, 2)
          stack.push(false)
        } else if op == 0x01 || op == 0x02 || (op >= 0x48 && op <= 0x4E) {
          pop_stack_n(stack, 3)
          stack.push(false)
        } else if op >= 0x10 && op <= 0x16 {
          let _ = stack.pop()
          stack.push(false)
        } else if op >= 0x17 && op <= 0x1D {
          pop_stack_n(stack, 2)
        }
      I64Add128 | I64Sub128 => {
        pop_stack_n(stack, 4)
        stack.push(false)
        stack.push(false)
      }
      I64MulWideS | I64MulWideU => {
        pop_stack_n(stack, 2)
        stack.push(false)
        stack.push(false)
      }
      TableSet(_)
      | I32Store(_, _, _)
      | I64Store(_, _, _)
      | F32Store(_, _, _)
      | F64Store(_, _, _)
      | I32Store8(_, _, _)
      | I32Store16(_, _, _)
      | I64Store8(_, _, _)
      | I64Store16(_, _, _)
      | I64Store32(_, _, _)
      | V128Store(_, _, _)
      | V128Store8Lane(_, _, _, _)
      | V128Store16Lane(_, _, _, _)
      | V128Store32Lane(_, _, _, _)
      | V128Store64Lane(_, _, _, _) => pop_stack_n(stack, 2)
      I32Load(_, _, _)
      | I64Load(_, _, _)
      | I32Load8S(_, _, _)
      | I32Load8U(_, _, _)
      | I32Load16S(_, _, _)
      | I32Load16U(_, _, _)
      | I64Load8S(_, _, _)
      | I64Load8U(_, _, _)
      | I64Load16S(_, _, _)
      | I64Load16U(_, _, _)
      | I64Load32S(_, _, _)
      | I64Load32U(_, _, _)
      | RefIsNull
      | RefAsNonNull
      | RefTest(_)
      | RefTestNull(_)
      | RefCast(_)
      | RefCastNull(_)
      | RefI31
      | I31GetS
      | I31GetU
      | AnyConvertExtern
      | ExternConvertAny
      | I32Eqz
      | I32Extend8S
      | I32Extend16S
      | I64Eqz
      | I64Extend8S
      | I64Extend16S
      | I64Extend32S
      | I32WrapI64
      | I32TruncF32S
      | I32TruncF32U
      | I32TruncF64S
      | I32TruncF64U
      | I64ExtendI32S
      | I64ExtendI32U
      | I64TruncF32S
      | I64TruncF32U
      | I64TruncF64S
      | I64TruncF64U
      | I32ReinterpretF32
      | I64ReinterpretF64
      | I32TruncSatF32S
      | I32TruncSatF32U
      | I32TruncSatF64S
      | I32TruncSatF64U
      | I64TruncSatF32S
      | I64TruncSatF32U
      | I64TruncSatF64S
      | I64TruncSatF64U
      | I8x16ExtractLaneS(_)
      | I8x16ExtractLaneU(_)
      | I16x8ExtractLaneS(_)
      | I16x8ExtractLaneU(_)
      | I32x4ExtractLane(_)
      | I64x2ExtractLane(_)
      | V128AnyTrue
      | I8x16AllTrue
      | I8x16Bitmask
      | I16x8AllTrue
      | I16x8Bitmask
      | I32x4AllTrue
      | I32x4Bitmask
      | I64x2AllTrue
      | I64x2Bitmask => {
        let _ = stack.pop()
        stack.push(false)
      }
      I32Eq
      | I32Ne
      | I32LtS
      | I32LtU
      | I32GtS
      | I32GtU
      | I32LeS
      | I32LeU
      | I32GeS
      | I32GeU
      | I32Sub
      | I32Mul
      | I32DivS
      | I32DivU
      | I32RemS
      | I32RemU
      | I64Eq
      | I64Ne
      | I64LtS
      | I64LtU
      | I64GtS
      | I64GtU
      | I64LeS
      | I64LeU
      | I64GeS
      | I64GeU
      | I64Sub
      | I64Mul
      | I64DivS
      | I64DivU
      | I64RemS
      | I64RemU
      | F32Eq
      | F32Ne
      | F32Lt
      | F32Gt
      | F32Le
      | F32Ge
      | F64Eq
      | F64Ne
      | F64Lt
      | F64Gt
      | F64Le
      | F64Ge
      | RefEqInstr => {
        pop_stack_n(stack, 2)
        stack.push(false)
      }
      I8x16Popcnt | I32x4ExtAddPairwiseI16x8U => {
        scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        let _ = stack.pop()
        stack.push(true)
      }
      F32Load(_, _, _)
      | F64Load(_, _, _)
      | F32Abs
      | F32Neg
      | F32Ceil
      | F32Floor
      | F32Trunc
      | F32Nearest
      | F32Sqrt
      | F64Abs
      | F64Neg
      | F64Ceil
      | F64Floor
      | F64Trunc
      | F64Nearest
      | F64Sqrt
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
      | I8x16Splat
      | I16x8Splat
      | I32x4Splat
      | I64x2Splat
      | F32x4Splat
      | F64x2Splat
      | F32x4ExtractLane(_)
      | F64x2ExtractLane(_)
      | V128Not
      | I8x16Abs
      | I8x16Neg
      | I16x8ExtAddPairwiseI8x16S
      | I16x8ExtAddPairwiseI8x16U
      | I16x8Abs
      | I16x8Neg
      | I16x8ExtendLowI8x16S
      | I16x8ExtendHighI8x16S
      | I16x8ExtendLowI8x16U
      | I16x8ExtendHighI8x16U
      | I32x4ExtAddPairwiseI16x8S
      | I32x4Abs
      | I32x4Neg
      | I32x4ExtendLowI16x8S
      | I32x4ExtendHighI16x8S
      | I32x4ExtendLowI16x8U
      | I32x4ExtendHighI16x8U
      | I64x2Abs
      | I64x2Neg
      | I64x2ExtendLowI32x4S
      | I64x2ExtendHighI32x4S
      | I64x2ExtendLowI32x4U
      | I64x2ExtendHighI32x4U
      | F32x4Ceil
      | F32x4Floor
      | F32x4Trunc
      | F32x4Nearest
      | F32x4Abs
      | F32x4Neg
      | F32x4Sqrt
      | F64x2Ceil
      | F64x2Floor
      | F64x2Trunc
      | F64x2Nearest
      | F64x2Abs
      | F64x2Neg
      | F64x2Sqrt
      | I32x4TruncSatF32x4S
      | I32x4TruncSatF32x4U
      | F32x4ConvertI32x4S
      | F32x4ConvertI32x4U
      | I32x4TruncSatF64x2SZero
      | I32x4TruncSatF64x2UZero
      | F64x2ConvertLowI32x4S
      | F64x2ConvertLowI32x4U
      | F32x4DemoteF64x2Zero
      | F64x2PromoteLowF32x4
      | I32x4RelaxedTruncF32x4S
      | I32x4RelaxedTruncF32x4U
      | I32x4RelaxedTruncF64x2SZero
      | I32x4RelaxedTruncF64x2UZero => {
        let _ = stack.pop()
        stack.push(true)
      }
      V128Load8Lane(_, _, _, _)
      | V128Load16Lane(_, _, _, _)
      | V128Load32Lane(_, _, _, _)
      | V128Load64Lane(_, _, _, _)
      | F32Min
      | F32Max
      | F32Copysign
      | F64Min
      | F64Max
      | F64Copysign
      | I8x16ReplaceLane(_)
      | I16x8ReplaceLane(_)
      | I32x4ReplaceLane(_)
      | I64x2ReplaceLane(_)
      | F32x4ReplaceLane(_)
      | F64x2ReplaceLane(_)
      | I8x16Eq
      | I8x16Ne
      | I8x16LtS
      | I8x16LtU
      | I8x16GtS
      | I8x16GtU
      | I8x16LeS
      | I8x16LeU
      | I8x16GeS
      | I8x16GeU
      | I16x8Eq
      | I16x8Ne
      | I16x8LtS
      | I16x8LtU
      | I16x8GtS
      | I16x8GtU
      | I16x8LeS
      | I16x8LeU
      | I16x8GeS
      | I16x8GeU
      | I32x4Eq
      | I32x4Ne
      | I32x4LtS
      | I32x4LtU
      | I32x4GtS
      | I32x4GtU
      | I32x4LeS
      | I32x4LeU
      | I32x4GeS
      | I32x4GeU
      | I64x2Eq
      | I64x2Ne
      | I64x2LtS
      | I64x2GtS
      | I64x2LeS
      | I64x2GeS
      | F32x4Eq
      | F32x4Ne
      | F32x4Lt
      | F32x4Gt
      | F32x4Le
      | F32x4Ge
      | F64x2Eq
      | F64x2Ne
      | F64x2Lt
      | F64x2Gt
      | F64x2Le
      | F64x2Ge
      | I8x16Shl
      | I8x16ShrS
      | I8x16ShrU
      | I16x8Shl
      | I16x8ShrS
      | I16x8ShrU
      | I16x8ExtMulLowI8x16S
      | I16x8ExtMulHighI8x16S
      | I16x8ExtMulLowI8x16U
      | I16x8ExtMulHighI8x16U
      | I32x4Shl
      | I32x4ShrS
      | I32x4ShrU
      | I32x4ExtMulLowI16x8S
      | I32x4ExtMulHighI16x8S
      | I32x4ExtMulLowI16x8U
      | I32x4ExtMulHighI16x8U
      | I64x2Shl
      | I64x2ShrS
      | I64x2ShrU
      | I64x2Mul
      | I64x2ExtMulLowI32x4S
      | I64x2ExtMulHighI32x4S
      | I64x2ExtMulLowI32x4U
      | I64x2ExtMulHighI32x4U
      | F32x4Min
      | F32x4Max
      | F64x2Min
      | F64x2Max
      | I8x16RelaxedSwizzle => {
        pop_stack_n(stack, 2)
        stack.push(true)
      }
      F32x4RelaxedMadd
      | F32x4RelaxedNmadd
      | F64x2RelaxedMadd
      | F64x2RelaxedNmadd => {
        scan.direct_mask = scan.direct_mask | X64_AVX_BIT | X64_FMA_BIT
        pop_stack_n(stack, 3)
        stack.push(true)
      }
      V128Bitselect
      | I8x16RelaxedLaneselect
      | I16x8RelaxedLaneselect
      | I32x4RelaxedLaneselect
      | I64x2RelaxedLaneselect
      | I32x4RelaxedDotI8x16I7x16AddS => {
        scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        pop_stack_n(stack, 3)
        stack.push(true)
      }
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
      | I8x16Shuffle(_)
      | I8x16Swizzle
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
      | I16x8RelaxedQ15mulrS
      | I16x8RelaxedDotI8x16I7x16S => {
        scan.direct_mask = scan.direct_mask | X64_AVX_BIT
        pop_stack_n(stack, 2)
        stack.push(true)
      }
    }
    prev_is_i32_const = cur_is_i32_const
    prev_is_i64_const = cur_is_i64_const
  }
}

///|
fn collect_x64_function_feature_usage(
  env : X64ModuleScanEnv,
  code_index : Int32,
  code : @types.FunctionCode,
) -> Int32 {
  let local_is_xmm : Array[Bool] = []
  if code_index >= 0 && code_index < env.mod_.funcs.length() {
    if env.mod_.func_type_at(env.mod_.funcs[code_index]) is Some(ft) {
      for param in ft.params {
        local_is_xmm.push(is_xmm_value_type(param))
      }
    }
  }
  for local_ty in code.locals {
    local_is_xmm.push(is_xmm_value_type(local_ty))
  }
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
  }
  scan_x64_body(env, local_is_xmm, code.body, [], scan)
  let mut used = scan.direct_mask
  if (scan.has_i32_and && scan.has_i32_xor && scan.has_i32_neg1) ||
    (scan.has_i64_and && scan.has_i64_xor && scan.has_i64_neg1) {
    used = used | X64_BMI1_BIT
  }
  if (scan.has_i32_shl && scan.has_i32_shru && scan.has_i32_merge) ||
    (scan.has_i64_shl && scan.has_i64_shru && scan.has_i64_merge) {
    used = used | X64_BMI2_BIT
  }
  used
}

///|
fn collect_body_callees(
  body : ReadOnlyArray[@types.Instruction],
  num_imports : Int32,
  num_codes : Int32,
  table_callees : Array[Int32],
  table_enqueued : Ref[Bool],
  reachable : Array[Bool],
  worklist : Array[Int32],
) -> Unit {
  for instruction in body {
    match instruction {
      Block(_, inner) | Loop(_, inner) | TryTable(_, _, inner) =>
        collect_body_callees(
          inner, num_imports, num_codes, table_callees, table_enqueued, reachable,
          worklist,
        )
      If(_, yes, no) => {
        collect_body_callees(
          yes, num_imports, num_codes, table_callees, table_enqueued, reachable,
          worklist,
        )
        collect_body_callees(
          no, num_imports, num_codes, table_callees, table_enqueued, reachable, worklist,
        )
      }
      Call(func_idx) | ReturnCall(func_idx) | RefFunc(func_idx) => {
        let callee = func_idx - num_imports
        if callee >= 0 && callee < num_codes && !reachable[callee] {
          reachable[callee] = true
          worklist.push(callee)
        }
      }
      CallIndirect(_, _) | ReturnCallIndirect(_, _) =>
        if !table_enqueued.val {
          table_enqueued.val = true
          for callee in table_callees {
            if !reachable[callee] {
              reachable[callee] = true
              worklist.push(callee)
            }
          }
        }
      _ => ()
    }
  }
}

///|
fn reachable_compiled_codes(
  mod_ : @types.Module,
  local_compile_mask : Array[Bool]?,
  allow_inlining~ : Bool = true,
  closed_table~ : Bool = false,
) -> Array[Bool] {
  let num_codes = mod_.codes.length()
  let roots = match local_compile_mask {
    Some(mask) if mask.length() == num_codes && mask.any(b => b) => mask
    _ => return Array::make(num_codes, true)
  }
  let reachable = roots.copy()
  if !allow_inlining {
    return reachable
  }
  let worklist : Array[Int32] = []
  for i, included in reachable {
    if included {
      worklist.push(i)
    }
  }
  let num_imports = @types.count_func_imports(mod_.imports)
  let table_callees : Array[Int32] = []
  if closed_table {
    let seen_table = Array::make(num_codes, false)
    for target_idx in private_table_targets(mod_).values() {
      let callee = target_idx - num_imports
      if callee >= 0 && callee < num_codes && !seen_table[callee] {
        seen_table[callee] = true
        table_callees.push(callee)
      }
    }
  }
  let table_enqueued = Ref(table_callees.is_empty())
  while worklist.pop() is Some(code_idx) {
    collect_body_callees(
      mod_.codes[code_idx].body,
      num_imports,
      num_codes,
      table_callees,
      table_enqueued,
      reachable,
      worklist,
    )
  }
  reachable
}

///|
/// Select optional host features only for code reachable from the compiled
/// functions on the requested target. Cross-target compilation never records
/// host features from a different architecture.
pub fn wasm_host_cpu_requirements(
  mod_ : @types.Module,
  target? : NativeTarget,
  local_compile_mask? : Array[Bool],
  allow_inlining~ : Bool = true,
  closed_table~ : Bool = false,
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
      if @platform.target_arch() == 2 && shared && @platform.has_aarch64_lse() {
        let reachable = reachable_compiled_codes(
          mod_,
          local_compile_mask,
          allow_inlining~,
          closed_table~,
        )
        for code_index, code in mod_.codes {
          if reachable[code_index] && contains_atomic_add(code.body) {
            features.push({ name: AARCH64_LSE_FEATURE, })
            break
          }
        }
      }
    }
    Some(X64) => {
      let host_x64 = if @platform.target_arch() == 1 {
        @platform.x64_feature_mask()
      } else {
        0
      }
      if host_x64 != 0 {
        let reachable = reachable_compiled_codes(
          mod_,
          local_compile_mask,
          allow_inlining~,
          closed_table~,
        )
        let env = build_x64_module_scan_env(mod_)
        let mut used = 0
        for code_index, code in mod_.codes {
          if !reachable[code_index] {
            continue
          }
          used = used |
            collect_x64_function_feature_usage(env, code_index, code)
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
    codegen_revision: native_codegen_revision,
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
    codegen_revision: native_codegen_revision,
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
  let mut fma = false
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
    } else if feature.name == X64_FMA_FEATURE {
      fma = true
    }
  }
  { popcnt, lzcnt, bmi1, bmi2, avx, fma, }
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
pub fn NativeCompiler::emitted_cpu_features(
  self : NativeCompiler,
) -> Array[@artifact.CpuFeature] {
  self.backend.emitted_cpu_features()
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
  on_diagnostics~ : ((JitPipelineDiagnostics) -> Unit)? = None,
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
      on_diagnostics~,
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
