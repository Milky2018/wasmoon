///|
extern "c" fn executable_mapping_count() -> Int32 = "wasmoon_jit_exec_mapping_count"

///|
fn transaction_test_artifact() -> @artifact.Artifact raise @wasmoon_jit.JitPipelineError {
  let code = match @wasmoon_jit.host_native_target() {
    X64 => [b'\xc3']
    AArch64 => [b'\xc0', b'\x03', b'\x5f', b'\xd6']
  }
  {
    manifest: @wasmoon_jit.build_host_artifact_manifest(
      module_identity=@wasmoon_jit.artifact_module_identity(
        "registration-rollback-test", b"registration-rollback-source", b"registration-rollback-features",
      ),
      policy={
        optimization_level: O2,
        code_model: Small,
        call_binding: DirectBody,
        nan_canonicalization: false,
        cancellation_safepoints: false,
        debug_info: false,
      },
    ),
    imports: [],
    functions: [
      {
        identity: {
          function_index: 0,
          symbol: CodeSymbol("wasm.func.0"),
          signature: Signature([], []),
        },
        entry_offset: 0,
        frame_size: 0,
        code,
        relocations: [],
        sources: [],
        traps: [],
        safepoints: [],
        unwind: [],
      },
    ],
  }
}

///|
fn transaction_test_loaded_artifact() -> @wasmoon_jit.LoadedArtifact raise {
  let artifact = transaction_test_artifact()
  @wasmoon_jit.verify_artifact(
    artifact,
    @wasmoon_jit.artifact_compatibility(
      artifact.manifest,
      available_cpu_features=[],
      runtime_symbols=[],
      data_symbols=[],
    ),
  )
}

///|
test "safepoint registration failure precedes executable installation" {
  let before = executable_mapping_count()
  let error = try
    load_artifact_with_imports_using_registrar(
      transaction_test_loaded_artifact(),
      [([], [])],
      fn(_, _) { UnsupportedImportFunction },
      [],
      None,
      fn(_) { false },
    )
  catch {
    error => error
  } noraise {
    _ => fail("expected metadata registration to fail")
  }
  debug_inspect(
    error,
    content=(
      #|FunctionMetadataRegistrationFailed(
      #|  func_idx=0,
      #|  message="failed to register GC safepoints",
      #|)
    ),
  )
  assert_eq(executable_mapping_count(), before)
}

///|
test "trap code follows callable registry rebinding and executable lifetime" {
  let artifact = transaction_test_loaded_artifact()
  let caller = JITModule::load_artifact(artifact, [([], [])])
  defer caller.close()
  let callee = JITModule::load_artifact(transaction_test_loaded_artifact(), [
    ([], []),
  ])
  defer callee.close()
  let registry = @wasmoon_jit.NativeCallableRegistry()
  caller.bind_callable_registry(registry, [], [])
  let code = caller.trap_code.unwrap()
  let pc = callee.address_ranges[0].start
  callee.bind_callable_registry(registry, [], [])
  assert_true(find_trap_symbols(code, pc) is Some(_))
  callee.bind_callable_registry(NativeCallableRegistry(), [], [])
  assert_true(find_trap_symbols(code, pc) is None)
  callee.bind_callable_registry(registry, [], [])
  let release = callee.retain_callable_owner()
  callee.close()
  assert_true(find_trap_symbols(code, pc) is Some(_))
  release()
  assert_true(find_trap_symbols(code, pc) is None)
}

///|
test "one native image dispatches to the importing instance after its sibling closes" {
  let module_ = @wat.parse(
    (
      #|(module (import "env" "value" (func $value (result i32)))
      #|  (func (export "run") (result i32) call $value))
    ),
  )
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    module_,
    opt_level=0,
    debug=false,
    dump_on_trap=false,
  )
  let loaded = @wasmoon_jit.verify_artifact(
    artifact,
    @wasmoon_jit.artifact_compatibility(
      artifact.manifest,
      available_cpu_features=artifact.manifest.required_cpu_features,
      runtime_symbols=@wasmoon_jit.wasmoon_runtime_external_symbols(),
      data_symbols=[],
    ),
  )
  fn bind(address : Int32) -> JITModule raise {
    let jm = JITModule::load_with_import_resolver(
      loaded,
      [([], [I32]), ([], [I32])],
      fn(_, _) { HostImportFunctionAddr(address) },
      function_names=["value", "run"],
    )
    jm.set_hostcall_frame_callback(frame => {
      frame.set_result(0, frame.function.to_int64())
      HostcallCompleted
    })
    jm
  }
  // Mutating the original input or an inspection copy cannot change the verified image.
  artifact.imports.clear()
  loaded.verified().artifact.functions.clear()
  loaded.artifact().imports.clear()
  let a = bind(17)
  defer a.close()
  let b = bind(42)
  defer b.close()
  assert_eq(a.address_ranges[0].start, b.address_ranges[0].start)
  let first = a.context.unwrap()
  let second = b.context.unwrap()
  assert_eq(
    first.entry_trampoline([], [I32]),
    second.entry_trampoline([], [I32]),
  )
  assert_not_eq(
    first.entry_trampoline([I32], []),
    first.entry_trampoline([], [I32]),
  )
  assert_not_eq(a.get_func_ptr(1), b.get_func_ptr(1))
  assert_eq(a.call_with_context(a.get_func_by_name("run").unwrap(), []), [17L])
  a.close()
  assert_eq(b.call_with_context(b.get_func_by_name("run").unwrap(), []), [42L])
}
