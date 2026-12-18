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
  let function = @compiler.artifact_function_from_code_object(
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
      #|    format_version: 15,
      #|    target: {
      #|      architecture: X64,
      #|      operating_system_abi: MacOS,
      #|      endianness: Little,
      #|      pointer_width: Bits64,
      #|    },
      #|    required_cpu_features: [],
      #|    jit_abi_version: 10,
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
async test "cache directory listing distinguishes missing directories and unreadable fallback" {
  let root = @fs.tmpdir(prefix="wasmoon-cache-listing-")
  defer @fs.remove(root, recursive=true)
  let missing_dir = root + "/missing"
  inspect(list_cache_dir_entries(missing_dir) is Missing, content="true")
  let cache_dir = root + "/cache"
  inspect(ensure_jit_cache_dir(cache_dir), content="true")
  inspect(
    list_cache_dir_entries(cache_dir) is Entries(names) && names.is_empty(),
    content="true",
  )

  // Build a baseline Wasm binary with a >128-instruction independent scalar
  // function so `.cwasm.func` is persisted, then verify direct-open fallback
  // when directory listing is `Unreadable`.
  let wasm : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x06', b'\x01', b'\x60', b'\x01', b'\x7e', b'\x01', b'\x7e', b'\x03', b'\x02',
    b'\x01', b'\x00', b'\x0a', b'\x93', b'\x06', b'\x01', b'\x90', b'\x06', b'\x00',
  ]
  for _ in 0..<60 {
    for
      op in [
        b'\x20', b'\x00', b'\x42', b'\x01', b'\x7c', b'\x20', b'\x00', b'\x42', b'\x07',
        b'\x88', b'\x85', b'\x21', b'\x00',
      ] {
      wasm.push(op)
    }
  }
  for op in [b'\x20', b'\x00', b'\x0b'] {
    wasm.push(op)
  }
  let bytes = Bytes::from_array(wasm)
  let input = ValidatedJITInput::parse(bytes)
  let _ = input.load_or_compile(cache_dir~, opt_level=2)
  let plan = @compiler.CompilationPlan::prepare(
    input.validated,
    source_module=Some(input.bytes),
    2,
  )
  let compatibility = jit_artifact_compatibility(plan.manifest)
  let scalar = lookup_scalar_functions(
    cache_dir,
    plan,
    compatibility,
    input.instruction_sources,
    cache_listing=Unreadable,
  )
  inspect(scalar is Some(cache) && cache.lookup(0) is Some(_), content="true")
}
