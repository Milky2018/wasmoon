///|
extern "c" fn executable_mapping_count() -> Int32 = "wasmoon_jit_exec_mapping_count"

///|
fn transaction_test_artifact(
  signature~ : @artifact.Signature = Signature([], []),
) -> @artifact.Artifact raise @wasmoon_jit.JitPipelineError {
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
          signature,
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
fn transaction_test_loaded_artifact(
  signature~ : @artifact.Signature = Signature([], []),
) -> @wasmoon_jit.LoadedArtifact raise {
  let artifact = transaction_test_artifact(signature~)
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
      Map([]),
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
  let callee = JITModule::load_artifact(artifact, [([], [])])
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
test "entry code is shared across instances and outlives the first context" {
  let baseline = executable_mapping_count()
  let loaded = transaction_test_loaded_artifact(signature=Signature([F64], []))
  let first = JITModule::load_artifact(loaded, [([F64], [])])
  defer first.close()
  let second = JITModule::load_artifact(loaded, [([F64], [])])
  defer second.close()
  let before = executable_mapping_count()
  let address = first.context.unwrap().entry_trampoline([F64], [])
  assert_eq(second.context.unwrap().entry_trampoline([F64], []), address)
  assert_eq(executable_mapping_count(), before + 1)
  first.close()
  assert_eq(second.call_with_context(second.get_func(0).unwrap(), [0L]), [])
  second.close()
  let next = JITModule::load_artifact(loaded, [([F64], [])])
  defer next.close()
  assert_eq(next.context.unwrap().entry_trampoline([F64], []), address)
  loaded.entry_trampolines().clear()
  assert_eq(next.call_with_context(next.get_func(0).unwrap(), [0L]), [])
  next.close()
  assert_eq(executable_mapping_count(), baseline)
}

///|
test "an explicit entry cache shares code across independently verified artifacts" {
  let cache = @wasmoon_jit.EntryTrampolineCache()
  let first = JITModule::load_artifact(
    transaction_test_loaded_artifact(signature=Signature([F64], [])),
    [([F64], [])],
    entry_cache=cache,
  )
  let address = first.context.unwrap().entry_trampoline([F64], [])
  first.close()
  let second = JITModule::load_artifact_with_imports(
    transaction_test_loaded_artifact(signature=Signature([F64], [])),
    [([F64], [])],
    Map([]),
    entry_cache=cache,
  )
  defer second.close()
  assert_eq(second.context.unwrap().entry_trampoline([F64], []), address)
  assert_eq(second.call_with_context(second.get_func(0).unwrap(), [0L]), [])
}

///|
test "entry code sharing preserves per-context quota admission and release" {
  for params in [[], [@types.ValueType::F64]] {
    let loaded = transaction_test_loaded_artifact(
      signature=if params.is_empty() {
        Signature([], [])
      } else {
        Signature([F64], [])
      },
    )
    let budget = @runtime.ResourceBudget::new()
    let first = JITModule::load_artifact(
      loaded,
      [(params, [])],
      resource_budget=Some(budget),
    )
    defer first.close()
    let base = budget.used(CodeBytes)
    let address = first.context.unwrap().entry_trampoline(params, [])
    let charge = budget.used(CodeBytes) - base
    assert_true(charge > 0L)
    let limited = @runtime.ResourceBudget::new(code_bytes=base + charge - 1L)
    let denied = JITModule::load_artifact(
      loaded,
      [(params, [])],
      resource_budget=Some(limited),
    )
    defer denied.close()
    try denied.context.unwrap().entry_trampoline(params, []) catch {
      JITResourceLimit(CodeBytes) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("cached entry bypassed the code quota")
    }
    assert_eq(limited.used(CodeBytes), base)
    let second = JITModule::load_artifact(
      loaded,
      [(params, [])],
      resource_budget=Some(budget),
    )
    defer second.close()
    for _ in 0..<2 {
      assert_eq(second.context.unwrap().entry_trampoline(params, []), address)
    }
    assert_eq(budget.used(CodeBytes), 2L * (base + charge))
    first.close()
    assert_eq(budget.used(CodeBytes), base + charge)
    second.close()
    assert_eq(budget.used(CodeBytes), 0L)
  }
}

///|
test "integer entries need no executable installation" {
  let original = executable_mapping_count()
  let cache = @wasmoon_jit.EntryTrampolineCache()
  let entries = cache.bind(None)
  for params in 0..<3 {
    for results in 0..<2 {
      assert_true(
        entries.address(Array::make(params, I32), Array::make(results, I64)) !=
        0L,
      )
    }
  }
  assert_eq(executable_mapping_count(), original)
}

///|
fn transaction_test_imports() -> @artifact.Artifact raise {
  let artifact = transaction_test_artifact()
  for i in 0..<3 {
    artifact.imports.push({
      function_index: i,
      module_name: "env",
      function_name: "f\{i}",
      symbol: ExternalSymbol("wasm.func.\{i}"),
      signature: Signature([], []),
    })
  }
  artifact
}

///|
fn transaction_test_import_size() -> Int64 raise {
  let target = @wasmoon_jit.host_native_target()
  @wasmoon_jit.build_hostcall_import_trampoline_for_target([], [], 0, target).code
  .length()
  .to_int64()
}

///|
test "host import quota stops staging before a later missing import and rolls back" {
  let artifact = transaction_test_imports()
  let imports = Map([("env", Map([("f0", -1L), ("f1", -2L)]))])
  let size = transaction_test_import_size()
  let before = executable_mapping_count()
  for limit in [0L, size, 2L * size] {
    let budget = @runtime.ResourceBudget::new(code_bytes=limit)
    try
      stage_artifact_imports(
        artifact,
        [([], []), ([], []), ([], [])],
        imports,
        Some(budget),
      )
    catch {
      CodeQuotaExceeded => assert_true(limit < 2L * size)
      UnsupportedImport(import_idx=2, module_name=_, func_name=_) =>
        assert_eq(limit, 2L * size)
      err => fail(err.to_string())
    } noraise {
      _ => fail("expected import staging failure")
    }
    assert_eq(budget.used(CodeBytes), 0L)
    assert_eq(executable_mapping_count(), before)
  }
}

///|
test "host import batch packs code around direct bindings and charges exactly once" {
  let artifact = transaction_test_imports()
  let imports = Map([("env", Map([("f0", -1L), ("f1", 123L), ("f2", -2L)]))])
  let size = transaction_test_import_size()
  let before = executable_mapping_count()
  let denied = @runtime.ResourceBudget::new(code_bytes=2L * size - 1L)
  try
    stage_artifact_imports(
      artifact,
      [([], []), ([], []), ([], [])],
      imports,
      Some(denied),
    )
  catch {
    CodeQuotaExceeded => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("expected code quota rejection")
  }
  assert_eq(denied.used(CodeBytes), 0L)
  assert_eq(executable_mapping_count(), before)
  let budget = @runtime.ResourceBudget::new(code_bytes=2L * size)
  let (targets, batch) = stage_artifact_imports(
    artifact,
    [([], []), ([], []), ([], [])],
    imports,
    Some(budget),
  )
  let code = batch.unwrap()
  assert_eq(executable_mapping_count(), before + 1)
  assert_eq(targets["wasm.func.0"], code.entry_address())
  assert_eq(targets["wasm.func.1"], 123L)
  assert_eq(targets["wasm.func.2"], code.entry_address() + size)
  assert_eq(budget.used(CodeBytes), 2L * size)
  code.release()
  assert_eq(budget.used(CodeBytes), 0L)
  assert_eq(executable_mapping_count(), before)
}
