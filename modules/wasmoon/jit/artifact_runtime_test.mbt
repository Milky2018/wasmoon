///|
fn runtime_artifact_manifest() -> @artifact.CompatibilityManifest raise @wasmoon_jit.JitPipelineError {
  let policy : @artifact.CompilationPolicy = {
    code_model: Small,
    call_binding: DirectBody,
    nan_canonicalization: false,
    cancellation_safepoints: false,
    debug_info: false,
  }
  @wasmoon_jit.build_host_artifact_manifest(
    module_identity=@wasmoon_jit.artifact_module_identity(
      "jit-runtime-test", b"runtime-source", b"baseline",
    ),
    policy~,
  )
}

///|
fn runtime_artifact_code(
  return_value : Int32?,
) -> Array[Byte] raise @wasmoon_jit.JitPipelineError {
  match (@wasmoon_jit.host_native_target(), return_value) {
    (X64, Some(value)) =>
      [
        b'\xb8',
        (value & 0xff).to_byte(),
        ((value >> 8) & 0xff).to_byte(),
        ((value >> 16) & 0xff).to_byte(),
        ((value >> 24) & 0xff).to_byte(),
        b'\xc3',
      ]
    (AArch64, Some(value)) => {
      let instruction = 0x52800000 | ((value & 0xffff) << 5)
      [
        (instruction & 0xff).to_byte(),
        ((instruction >> 8) & 0xff).to_byte(),
        ((instruction >> 16) & 0xff).to_byte(),
        ((instruction >> 24) & 0xff).to_byte(),
        b'\xc0',
        b'\x03',
        b'\x5f',
        b'\xd6',
      ]
    }
    (X64, None) => [b'\xe8', b'\x00', b'\x00', b'\x00', b'\x00', b'\xc3']
    (AArch64, None) =>
      [b'\x00', b'\x00', b'\x00', b'\x94', b'\xc0', b'\x03', b'\x5f', b'\xd6']
  }
}

///|
fn runtime_artifact_function(
  function_index : Int32,
  code : Array[Byte],
  signature : @artifact.Signature,
  relocations~ : Array[@artifact.Relocation] = [],
) -> @artifact.FunctionCode {
  {
    identity: {
      function_index,
      symbol: CodeSymbol("wasm.func.\{function_index}"),
      signature,
    },
    entry_offset: 0,
    frame_size: 0,
    code,
    relocations,
    sources: [],
    traps: [],
    safepoints: [],
    unwind: [],
  }
}

///|
fn load_runtime_artifact(
  artifact : @artifact.Artifact,
  runtime_symbols~ : Array[@artifact.ExternalSymbol] = [],
) -> @wasmoon_jit.LoadedArtifact raise @wasmoon_jit.ArtifactLoadError {
  let compatibility = @wasmoon_jit.artifact_compatibility(
    artifact.manifest,
    available_cpu_features=[],
    runtime_symbols~,
    data_symbols=[],
  )
  @wasmoon_jit.verify_artifact(artifact, compatibility)
}

///|
fn runtime_call_relocation(
  target : @artifact.RelocationTarget,
) -> @artifact.Relocation raise @wasmoon_jit.JitPipelineError {
  match @wasmoon_jit.host_native_target() {
    X64 => Relocation(1, X64PcRelative32, target)
    AArch64 => Relocation(0, AArch64Call26, target)
  }
}

///|
test "JITModule publishes a complete installed artifact" {
  let artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [],
    functions: [
      runtime_artifact_function(
        0,
        runtime_artifact_code(Some(42)),
        Signature([], [I32]),
      ),
    ],
  }
  let jit_module = @jit.JITModule::load_artifact(
    load_runtime_artifact(artifact),
    [FuncType([], [I32])],
    function_names=["answer"],
  )
  guard jit_module.get_func_by_name("answer") is Some(function) else {
    fail("installed function was not published")
  }
  debug_inspect(
    (jit_module.get_func_count(), jit_module.call_with_context(function, [])),
    content="(1, [42])",
  )
}

///|
test "JITModule preserves native fiber allocation failure" {
  let artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [],
    functions: [
      runtime_artifact_function(
        0,
        runtime_artifact_code(Some(42)),
        Signature([], [I32]),
      ),
    ],
  }
  let jit_module = @jit.JITModule::load_artifact(
    load_runtime_artifact(artifact),
    [FuncType([], [I32])],
    function_names=["answer"],
  )
  guard jit_module.get_func_by_name("answer") is Some(function) else {
    fail("installed function was not published")
  }
  guard jit_module.configure_native_fiber_stack_size(9223372036854775807L) else {
    fail("failed to configure native fiber stack size")
  }
  try jit_module.call_with_context(function, []) catch {
    JITNativeFiberFailure(message) =>
      inspect(message, content="StackAllocationFailed(9223372036854775807)")
    error => fail("unexpected JIT invocation error: \{error}")
  } noraise {
    result => fail("expected stack allocation failure, got \{Repr(result)}")
  }
}

///|
fn single_runtime_import(
  function_name : String,
  resolution : @wasmoon_jit.ImportFunctionResolution,
) -> (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution {
  fn(i) {
    if i.module_name == "env" && i.function_name == function_name {
      resolution
    } else {
      UnsupportedImportFunction
    }
  }
}

///|
test "JITModule resolves imported Code symbols transactionally" {
  let relocation = runtime_call_relocation(Code(CodeSymbol("wasm.func.0")))
  let artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [
      {
        function_index: 0,
        module_name: "env",
        function_name: "host",
        symbol: ExternalSymbol("wasm.func.0"),
        signature: Signature([], []),
      },
    ],
    functions: [
      runtime_artifact_function(
        1,
        runtime_artifact_code(None),
        Signature([], []),
        relocations=[relocation],
      ),
    ],
  }
  let installer = @wasmoon_jit.JitCodeInstaller(fn(_) { None })
  let host = installer.install_trampoline_bytes(runtime_artifact_code(Some(0)))
  defer host.release()
  let jit_module = @jit.JITModule::load_with_import_resolver(
    load_runtime_artifact(artifact),
    [FuncType([], []), FuncType([], [])],
    single_runtime_import("host", DirectImportFunction(host.entry_address())),
    function_names=["host", "caller"],
  )
  debug_inspect(
    (
      jit_module.get_func_count(),
      jit_module.get_func_by_name("caller").map(function => function.name),
    ),
    content="(2, Some(\"caller\"))",
  )
}

///|
test "JITModule resolves named Wasmoon runtime symbols" {
  let runtime_symbol = @artifact.ExternalSymbol("wasmoon.runtime.cancel_poll")
  let artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [],
    functions: [
      runtime_artifact_function(
        0,
        runtime_artifact_code(None),
        Signature([], []),
        relocations=[runtime_call_relocation(External(runtime_symbol))],
      ),
    ],
  }
  let jit_module = @jit.JITModule::load_artifact(
    load_runtime_artifact(
      artifact,
      runtime_symbols=@wasmoon_jit.wasmoon_runtime_external_symbols(),
    ),
    [FuncType([], [])],
    function_names=["poller"],
  )
  debug_inspect(
    (
      jit_module.get_func_count(),
      jit_module.get_func_by_name("poller").map(function => function.name),
    ),
    content="(1, Some(\"poller\"))",
  )
}

///|
test "JITModule retains generated hostcall import trampolines" {
  let artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [
      {
        function_index: 0,
        module_name: "env",
        function_name: "hostcall",
        symbol: ExternalSymbol("wasm.func.0"),
        signature: Signature([], []),
      },
    ],
    functions: [],
  }
  let jit_module = @jit.JITModule::load_with_import_resolver(
    load_runtime_artifact(artifact),
    [FuncType([], [])],
    single_runtime_import("hostcall", HostImportFunctionAddr(0)),
  )
  debug_inspect(jit_module.get_func_count(), content="1")
  assert_not_eq(jit_module.get_func_ptr(0), 0L)
}

///|
test "failed artifact replacement leaves the previous module executable" {
  let good_artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [],
    functions: [
      runtime_artifact_function(
        0,
        runtime_artifact_code(Some(42)),
        Signature([], [I32]),
      ),
    ],
  }
  let previous = @jit.JITModule::load_artifact(
    load_runtime_artifact(good_artifact),
    [FuncType([], [I32])],
    function_names=["answer"],
  )
  let missing = @artifact.ExternalSymbol("missing.runtime.symbol")
  let bad_artifact : @artifact.Artifact = {
    manifest: runtime_artifact_manifest(),
    imports: [],
    functions: [
      runtime_artifact_function(
        0,
        runtime_artifact_code(None),
        Signature([], []),
        relocations=[runtime_call_relocation(External(missing))],
      ),
    ],
  }
  let failed = try
    @jit.JITModule::load_artifact(
      load_runtime_artifact(bad_artifact, runtime_symbols=[missing]),
      [FuncType([], [])],
    )
  catch {
    error => error
  } noraise {
    _ => abort("expected unresolved runtime symbol to fail")
  }
  guard previous.get_func_by_name("answer") is Some(function) else {
    fail("previous installed function disappeared")
  }
  debug_inspect(
    (failed, previous.call_with_context(function, [])),
    content=(
      #|(
      #|  ArtifactInstallationFailed(cause=ResolutionFailed(kind="external", name="missing.runtime.symbol")),
      #|  [42],
      #|)
    ),
  )
}
