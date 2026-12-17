///|
test "artifact Wasm signatures preserve scalar vector and reference carriers" {
  debug_inspect(
    wasm_function_signature({
      params: [I32, I64, F32, F64, V128, FuncRef, ExternRef, AnyRef],
      results: [RefFuncTyped(7), RefNullArray(3)],
    }),
    content=(
      #|{
      #|  params: [I32, I64, F32, F64, V128, GcRef64, GcRef64, GcRef64],
      #|  results: [GcRef64, GcRef64],
      #|}
    ),
  )
}

///|
test "CPU feature requirements respect target architecture and only mark genuinely used x64 extensions" {
  let popcnt_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "p") (param i32) (result i32)
      #|    local.get 0
      #|    i32.popcnt))
    ),
  )
  // Cross-compiling x64-eligible instructions to AArch64 must never record x64 features.
  assert_true(wasm_host_cpu_requirements(popcnt_mod, target=AArch64).is_empty())
  let aarch64_manifest = build_jit_artifact_manifest(
    popcnt_mod,
    2,
    source_module=Some(b"popcnt-cross"),
    enable_cancellation=false,
    target=Some(AArch64),
  )
  assert_true(aarch64_manifest.required_cpu_features.is_empty())

  let atomic_add_mod = @core_wat.parse(
    (
      #|(module
      #|  (memory 1 1 shared)
      #|  (func (export "a") (param i32) (result i32)
      #|    i32.const 0
      #|    local.get 0
      #|    i32.atomic.rmw.add))
    ),
  )
  // Cross-compiling shared atomic-add to X64 must never record aarch64-lse.
  assert_true(wasm_host_cpu_requirements(atomic_add_mod, target=X64).is_empty())

  // Plain integer AND, integer select, and constant shift use baseline x64 instructions.
  let baseline_int_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "and_select_shl") (param i32 i32 i32) (result i32)
      #|    (select
      #|      (i32.and (local.get 0) (local.get 1))
      #|      (i32.shl (local.get 0) (i32.const 2))
      #|      (local.get 2))))
    ),
  )
  assert_true(
    wasm_host_cpu_requirements(baseline_int_mod, target=X64).is_empty(),
  )

  // Complement AND (`a & ~b`), float select, and variable shift opt into BMI1 / AVX / BMI2 on capable x64 hosts.
  let modern_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "andn") (param i32 i32) (result i32)
      #|    (i32.and (local.get 0) (i32.xor (local.get 1) (i32.const -1))))
      #|  (func (export "fselect") (param f64 f64 i32) (result f64)
      #|    (select (local.get 0) (local.get 1) (local.get 2)))
      #|  (func (export "vshl") (param i32 i32) (result i32)
      #|    (i32.shl (local.get 0) (local.get 1))))
    ),
  )
  let host_x64 = @platform.x64_feature_mask()
  let reqs = wasm_host_cpu_requirements(modern_mod, target=X64)
  assert_eq(
    reqs.any(f => f.name == "x64-bmi1"),
    @platform.target_arch() == 1 && (host_x64 & X64_BMI1_BIT) != 0,
  )
  assert_eq(
    reqs.any(f => f.name == "x64-bmi2"),
    @platform.target_arch() == 1 && (host_x64 & X64_BMI2_BIT) != 0,
  )
  assert_eq(
    reqs.any(f => f.name == "x64-avx"),
    @platform.target_arch() == 1 && (host_x64 & X64_AVX_BIT) != 0,
  )

  // Unused or unrelated float parameters/locals must not make an integer `select` require AVX.
  let unused_f64_select_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "iselect_unused_f64") (param i32 i32 i32 f64) (result i32)
      #|    (select (local.get 0) (local.get 1) (local.get 2)))
      #|  (func (export "iselect_drop_f64") (param i32 i32 i32 f64) (result i32)
      #|    (drop (local.get 3))
      #|    (select (local.get 0) (local.get 1) (local.get 2))))
    ),
  )
  assert_true(
    wasm_host_cpu_requirements(unused_f64_select_mod, target=X64).is_empty(),
  )
  let (unused_f64_artifact, _) = compile_module_to_jit(
    unused_f64_select_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    target=Some(X64),
  )
  assert_true(unused_f64_artifact.manifest.required_cpu_features.is_empty())

  // Functions excluded by `local_compile_mask` and not inlined must not add CPU requirements,
  // while inlined callees that emit optional ISA instructions must still record them.
  let masked_popcnt_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "id") (param i32) (result i32)
      #|    local.get 0)
      #|  (func (export "pop") (param i32) (result i32)
      #|    local.get 0
      #|    i32.popcnt))
    ),
  )
  assert_true(
    wasm_host_cpu_requirements(masked_popcnt_mod, target=X64, local_compile_mask=[
      true, false,
    ]).is_empty(),
  )
  let masked_manifest = build_jit_artifact_manifest(
    masked_popcnt_mod,
    2,
    local_compile_mask=Some([true, false]),
    target=Some(X64),
  )
  assert_true(masked_manifest.required_cpu_features.is_empty())
  let (masked_artifact, _) = compile_module_to_jit(
    masked_popcnt_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    local_compile_mask=Some([true, false]),
    target=Some(X64),
  )
  assert_true(masked_artifact.manifest.required_cpu_features.is_empty())

  let inlined_popcnt_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "caller") (param i32) (result i32)
      #|    (call 1 (local.get 0)))
      #|  (func (param i32) (result i32)
      #|    (i32.popcnt (local.get 0))))
    ),
  )
  let (inlined_o2_artifact, _) = compile_module_to_jit(
    inlined_popcnt_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    local_compile_mask=Some([true, false]),
    target=Some(X64),
  )
  assert_eq(
    inlined_o2_artifact.manifest.required_cpu_features.any(f => {
      f.name == "x64-popcnt"
    }),
    @platform.target_arch() == 1 && (host_x64 & X64_POPCNT_BIT) != 0,
  )
  let (not_inlined_o0_artifact, _) = compile_module_to_jit(
    inlined_popcnt_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=0,
    local_compile_mask=Some([true, false]),
    target=Some(X64),
  )
  assert_true(not_inlined_o0_artifact.manifest.required_cpu_features.is_empty())

  // Relaxed FMA must record both `x64-avx` and `x64-fma` whenever VEX FMA3 is emitted,
  // and never emit `vfmadd213*` when `x64-fma` is absent from `required_cpu_features`.
  let relaxed_fma_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "rmadd") (param v128 v128 v128) (result v128)
      #|    local.get 0
      #|    local.get 1
      #|    local.get 2
      #|    f32x4.relaxed_madd))
    ),
  )
  let (relaxed_fma_artifact, _) = compile_module_to_jit(
    relaxed_fma_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    target=Some(X64),
  )
  let host_has_fma = @platform.target_arch() == 1 &&
    (host_x64 & X64_AVX_BIT) != 0 &&
    (host_x64 & X64_FMA_BIT) != 0
  assert_eq(
    relaxed_fma_artifact.manifest.required_cpu_features.any(f => {
      f.name == "x64-fma"
    }),
    host_has_fma,
  )
  if host_has_fma {
    assert_true(
      relaxed_fma_artifact.manifest.required_cpu_features.any(f => {
        f.name == "x64-avx"
      }),
    )
  } else {
    let fma_code = relaxed_fma_artifact.functions[0].code
    let mut emitted_fma213 = false
    for i in 0..<(fma_code.length() - 4) {
      if fma_code[i] == 0xC4 &&
        (fma_code[i + 1] & 0x1F) == 0x02 &&
        fma_code[i + 3] == 0xA8 {
        emitted_fma213 = true
      }
    }
    inspect(emitted_fma213, content="false")
  }

  // GC array bulk ops (`array.fill`, `array.init_data`, `array.init_elem`) each pop 4 operands,
  // leaving earlier `f64` operands intact for a trailing float `select`.
  let gc_array_bulk_select_mod = @core_wat.parse(
    (
      #|(module
      #|  (type $arr (array (mut i32)))
      #|  (data $d "01234567")
      #|  (func (export "fill_then_fselect")
      #|    (param $x f64) (param $y f64) (param $a (ref null $arr)) (param $c i32)
      #|    (result f64)
      #|    local.get $x
      #|    local.get $y
      #|    local.get $a
      #|    i32.const 0
      #|    i32.const 7
      #|    i32.const 1
      #|    array.fill $arr
      #|    local.get $a
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 1
      #|    array.init_data $arr $d
      #|    local.get $c
      #|    select))
    ),
  )
  let gc_reqs = wasm_host_cpu_requirements(gc_array_bulk_select_mod, target=X64)
  assert_eq(
    gc_reqs.any(f => f.name == "x64-avx"),
    @platform.target_arch() == 1 && (host_x64 & X64_AVX_BIT) != 0,
  )
  let (gc_artifact, _) = compile_module_to_jit(
    gc_array_bulk_select_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    target=Some(X64),
  )
  assert_eq(
    gc_artifact.manifest.required_cpu_features.any(f => f.name == "x64-avx"),
    @platform.target_arch() == 1 && (host_x64 & X64_AVX_BIT) != 0,
  )

  // Closed-table indirect call reachability deduplicates table targets linearly across multiple sites.
  let closed_table_mod = @core_wat.parse(
    (
      #|(module
      #|  (type $t (func (param i32) (result i32)))
      #|  (table 2 2 funcref)
      #|  (elem (i32.const 0) func 1 1)
      #|  (func (export "entry") (param i32) (result i32)
      #|    (i32.add
      #|      (call_indirect (type $t) (local.get 0) (i32.const 0))
      #|      (call_indirect (type $t) (local.get 0) (i32.const 1))))
      #|  (func (param i32) (result i32)
      #|    (i32.popcnt (local.get 0))))
    ),
  )
  let closed_reqs = wasm_host_cpu_requirements(
    closed_table_mod,
    target=X64,
    local_compile_mask=[true, false],
    closed_table=true,
  )
  assert_eq(
    closed_reqs.any(f => f.name == "x64-popcnt"),
    @platform.target_arch() == 1 && (host_x64 & X64_POPCNT_BIT) != 0,
  )

  // Swizzle, relaxed swizzle, and i16x8/i32x4 extended multiplies emit VEX instructions on AVX hosts,
  // while i64x2 extended multiplies use GPR `imul` without AVX.
  let host_has_avx = @platform.target_arch() == 1 &&
    (host_x64 & X64_AVX_BIT) != 0
  for
    opcode in [
      "i8x16.swizzle", "i8x16.relaxed_swizzle", "i16x8.extmul_low_i8x16_s", "i32x4.extmul_high_i16x8_u",
    ] {
    let simd_mod = @core_wat.parse(
      "(module (func (export \"f\") (param v128 v128) (result v128) local.get 0 local.get 1 " +
      opcode +
      "))",
    )
    let scanned = wasm_host_cpu_requirements(simd_mod, target=X64)
    assert_eq(scanned.any(f => f.name == "x64-avx"), host_has_avx)
    let (compiled, _) = compile_module_to_jit(
      simd_mod,
      debug=false,
      dump_on_trap=false,
      opt_level=2,
      target=Some(X64),
    )
    assert_eq(compiled.manifest.required_cpu_features == scanned, true)
  }
  let i64_extmul_mod = @core_wat.parse(
    (
      #|(module
      #|  (func (export "f") (param v128 v128) (result v128)
      #|    local.get 0
      #|    local.get 1
      #|    i64x2.extmul_low_i32x4_s))
    ),
  )
  assert_true(wasm_host_cpu_requirements(i64_extmul_mod, target=X64).is_empty())
  let (i64_extmul_artifact, _) = compile_module_to_jit(
    i64_extmul_mod,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    target=Some(X64),
  )
  assert_true(i64_extmul_artifact.manifest.required_cpu_features.is_empty())
}

///|
test "feature selection follows the called table after imported tables" {
  let m = @core_wat.parse(
    (
      #|(module
      #|  (type $t (func (result i32)))
      #|  (import "host" "table" (table 1 1 funcref))
      #|  (table 1 1 funcref) (table 1 1 funcref)
      #|  (elem (table 0) (i32.const 0) func 1)
      #|  (elem (table 1) (i32.const 0) func 1)
      #|  (elem (table 2) (i32.const 0) func 2)
      #|  (func (type $t) i32.const 0 call_indirect 2 (type $t))
      #|  (func (type $t) i32.const 1)
      #|  (func (type $t) i32.const 2))
    ),
  )
  let roots = Some([true, false, false])
  assert_eq(reachable_compiled_codes(m, roots, closed_table=true), [
    true, false, true,
  ])
  assert_eq(reachable_compiled_codes(m, roots), [true, false, false])
}
