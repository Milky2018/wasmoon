///|
fn artifact_wbtest_manifest(
  target : NativeTarget,
) -> @artifact.CompatibilityManifest {
  let policy : @artifact.CompilationPolicy = {
    optimization_level: O2,
    code_model: Small,
    call_binding: DirectBody,
    nan_canonicalization: false,
    cancellation_safepoints: true,
    debug_info: false,
  }
  build_artifact_manifest(
    target,
    MacOS,
    module_identity=artifact_module_identity(
      "artifact-producer", b"source-module", b"gc,simd,reference-types",
    ),
    policy~,
  )
}

///|
test "artifact producer preserves symbolic imported and internal code targets" {
  let source = @native.SourceLocation("calls.wat", 9, 4)
  let object = @code_object.build(
    X64,
    [
      b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00', b'\xe8', b'\x00', b'\x00', b'\x00',
      b'\x00', b'\xc3',
    ],
    relocations=[
      Relocation(1, X64PcRelative32, Code(CodeSymbol("wasm.func.0"))),
      Relocation(6, X64PcRelative32, Code(CodeSymbol("wasm.func.2"))),
    ],
    sources=[SourceSite(0, source)],
    traps=[TrapSite(5, User(7), source~)],
    safepoints=[
      SafepointSite(
        5,
        GcAndCancellation,
        [Stack(offset=8, ty=GcRef64)],
        source~,
        stack_map=StackMapMetadata(0, argument_root_count=1),
      ),
    ],
    unwind=[UnwindDirective(1, StackAlloc(size=16))],
  )
  let function = artifact_function_from_code_object(
    object,
    frame_size=16,
    function_index=2,
    signature=Signature([], []),
  )
  debug_inspect(
    function,
    content=(
      #|{
      #|  identity: {
      #|    function_index: 2,
      #|    symbol: { name: "wasm.func.2" },
      #|    signature: { params: [], results: [] },
      #|  },
      #|  entry_offset: 0,
      #|  frame_size: 16,
      #|  code: [0xe8, 0x00, 0x00, 0x00, 0x00, 0xe8, 0x00, 0x00, 0x00, 0x00, 0xc3],
      #|  relocations: [
      #|    {
      #|      offset: 1,
      #|      kind: X64PcRelative32,
      #|      target: Code({ name: "wasm.func.0" }),
      #|      addend: 0,
      #|    },
      #|    {
      #|      offset: 6,
      #|      kind: X64PcRelative32,
      #|      target: Code({ name: "wasm.func.2" }),
      #|      addend: 0,
      #|    },
      #|  ],
      #|  sources: [
      #|    {
      #|      offset: 0,
      #|      length: 0,
      #|      source: {
      #|        file: "calls.wat",
      #|        line: 9,
      #|        column: 4,
      #|        byte_offset: None,
      #|        inline_origin: None,
      #|      },
      #|    },
      #|  ],
      #|  traps: [
      #|    {
      #|      offset: 5,
      #|      reason: User(7),
      #|      source: Some(
      #|        {
      #|          file: "calls.wat",
      #|          line: 9,
      #|          column: 4,
      #|          byte_offset: None,
      #|          inline_origin: None,
      #|        },
      #|      ),
      #|    },
      #|  ],
      #|  safepoints: [
      #|    {
      #|      offset: 5,
      #|      kind: GcAndCancellation,
      #|      roots: [Stack(offset=8, ty=GcRef64)],
      #|      source: Some(
      #|        {
      #|          file: "calls.wat",
      #|          line: 9,
      #|          column: 4,
      #|          byte_offset: None,
      #|          inline_origin: None,
      #|        },
      #|      ),
      #|      stack_map: Some({ id: 0, argument_root_count: 1 }),
      #|    },
      #|  ],
      #|  unwind: [{ offset: 1, operation: StackAlloc(size=16) }],
      #|}
    ),
  )
  let artifact : @artifact.Artifact = {
    manifest: artifact_wbtest_manifest(X64),
    imports: [
      wasm_import_identity(0, "env", "host", { params: [], results: [], }),
    ],
    functions: [function],
  }
  let compatibility = artifact_compatibility(
    artifact.manifest,
    available_cpu_features=[],
    runtime_symbols=[],
    data_symbols=[],
  )
  let loaded = verify_artifact(artifact, compatibility)
  let first = NativeJITContext::try_alloc(3).unwrap()
  let second = NativeJITContext::try_alloc(3).unwrap()
  assert_true(loaded.bind_safepoints(first))
  assert_true(loaded.bind_safepoints(second))
  inspect(
    @native_test_support.safepoints_shared(first.handle, second.handle),
    content="1",
  )

  debug_inspect(
    loaded.artifact(),
    content=(
      #|{
      #|  manifest: {
      #|    format_version: 14,
      #|    target: {
      #|      architecture: X64,
      #|      operating_system_abi: MacOS,
      #|      endianness: Little,
      #|      pointer_width: Bits64,
      #|    },
      #|    required_cpu_features: [],
      #|    jit_abi_version: 8,
      $|    codegen_revision: "\{artifact.manifest.codegen_revision}",
      #|    module_identity: {
      #|      name: "artifact-producer",
      #|      source_digest: sha256:211dcf04280f2ac1d686baab63a361ea45dd13543dac493b14e3af963860a86c,
      #|      semantic_features_digest: sha256:db16a81b3b565b635f74daa02c4509ba368390794c615783c40d28ccd8db40c1,
      #|    },
      #|    policy: {
      #|      optimization_level: O2,
      #|      code_model: Small,
      #|      call_binding: DirectBody,
      #|      nan_canonicalization: false,
      #|      cancellation_safepoints: true,
      #|      debug_info: false,
      #|    },
      #|    context_shape: Legacy,
      #|  },
      #|  imports: [
      #|    {
      #|      function_index: 0,
      #|      module_name: "env",
      #|      function_name: "host",
      #|      symbol: { name: "wasm.func.0" },
      #|      signature: { params: [], results: [] },
      #|    },
      #|  ],
      #|  functions: [
      #|    {
      #|      identity: {
      #|        function_index: 2,
      #|        symbol: { name: "wasm.func.2" },
      #|        signature: { params: [], results: [] },
      #|      },
      #|      entry_offset: 0,
      #|      frame_size: 16,
      #|      code: [0xe8, 0x00, 0x00, 0x00, 0x00, 0xe8, 0x00, 0x00, 0x00, 0x00, 0xc3],
      #|      relocations: [
      #|        {
      #|          offset: 1,
      #|          kind: X64PcRelative32,
      #|          target: Code({ name: "wasm.func.0" }),
      #|          addend: 0,
      #|        },
      #|        {
      #|          offset: 6,
      #|          kind: X64PcRelative32,
      #|          target: Code({ name: "wasm.func.2" }),
      #|          addend: 0,
      #|        },
      #|      ],
      #|      sources: [
      #|        {
      #|          offset: 0,
      #|          length: 0,
      #|          source: {
      #|            file: "calls.wat",
      #|            line: 9,
      #|            column: 4,
      #|            byte_offset: None,
      #|            inline_origin: None,
      #|          },
      #|        },
      #|      ],
      #|      traps: [
      #|        {
      #|          offset: 5,
      #|          reason: User(7),
      #|          source: Some(
      #|            {
      #|              file: "calls.wat",
      #|              line: 9,
      #|              column: 4,
      #|              byte_offset: None,
      #|              inline_origin: None,
      #|            },
      #|          ),
      #|        },
      #|      ],
      #|      safepoints: [
      #|        {
      #|          offset: 5,
      #|          kind: GcAndCancellation,
      #|          roots: [Stack(offset=8, ty=GcRef64)],
      #|          source: Some(
      #|            {
      #|              file: "calls.wat",
      #|              line: 9,
      #|              column: 4,
      #|              byte_offset: None,
      #|              inline_origin: None,
      #|            },
      #|          ),
      #|          stack_map: Some({ id: 0, argument_root_count: 1 }),
      #|        },
      #|      ],
      #|      unwind: [{ offset: 1, operation: StackAlloc(size=16) }],
      #|    },
      #|  ],
      #|}
    ),
  )
  let installed = JitCodeInstaller(fn(target) {
    match target {
      External(symbol) if symbol.name == "wasm.func.0" => Some(42L)
      _ => None
    }
  }).install(loaded.verified())
  defer installed.release()
  debug_inspect(installed.entry_address(0), content="Some(42)")
}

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
