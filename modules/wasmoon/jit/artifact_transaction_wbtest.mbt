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
test "incomplete signature metadata is rejected before installation" {
  let loaded = transaction_test_loaded_artifact()
  try JITModule::load_artifact(loaded, []) catch {
    FunctionMetadataRegistrationFailed(func_idx=0, ..) => ()
    e => fail(e.to_string())
  } noraise {
    jm => {
      jm.close()
      fail("accepted missing function signature")
    }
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
    load_with_import_resolver_using_registrar(
      transaction_test_loaded_artifact(),
      [FuncType([], [])],
      fn(_) { UnsupportedImportFunction },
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
  let caller = JITModule::load_artifact(artifact, [FuncType([], [])])
  defer caller.close()
  let callee = JITModule::load_artifact(transaction_test_loaded_artifact(), [
    FuncType([], []),
  ])
  defer callee.close()
  let registry = @wasmoon_jit.NativeCallableRegistry()
  caller.bind_callable_registry(registry, [], [])
  let code = caller.trap_code.unwrap()
  let pc = callee.address_ranges[0].start
  assert_true(find_trap_symbols(caller.linked_code.unwrap(), pc) is None)
  callee.bind_callable_registry(registry, [], [])
  assert_true(find_trap_symbols(code, pc) is Some(_))
  let old_registration = callee.trap_code.unwrap()
  callee.bind_callable_registry(NativeCallableRegistry(), [], [])
  assert_true(
    find_trap_symbols(old_registration, caller.address_ranges[0].start) is None,
  )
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
      [FuncType([], [I32]), FuncType([], [I32])],
      fn(_) { HostImportFunctionAddr(address) },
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
  loaded.verified().metadata.functions.clear()
  loaded.artifact().imports.clear()
  let lease = loaded.acquire_image()
  let sibling = loaded.acquire_image()
  lease.functions()[0].identity().signature.results.clear()
  assert_eq(sibling.functions()[0].identity().signature.results.length(), 1)
  assert_eq(
    loaded.artifact().functions[0].identity.signature.results.length(),
    1,
  )
  lease.release()
  sibling.release()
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
  assert_eq(a.export_functions()["run"], a.get_func_ptr(1))
  // Distinct compiled images make the imported code range unambiguous.
  let source = loaded.artifact()
  let caller_image = @wasmoon_jit.verify_artifact(
    source,
    @wasmoon_jit.artifact_compatibility(
      source.manifest,
      available_cpu_features=source.manifest.required_cpu_features,
      runtime_symbols=@wasmoon_jit.wasmoon_runtime_external_symbols(),
      data_symbols=[],
    ),
  )
  let target = a.export_functions()["run"]
  let caller = JITModule::load_with_import_resolver(
    caller_image,
    [FuncType([], [I32]), FuncType([], [I32])],
    fn(i) {
      if i.module_name == "env" && i.function_name == "value" {
        DirectImportFunction(target)
      } else {
        UnsupportedImportFunction
      }
    },
    function_names=["value", "run"],
  )
  defer caller.close()
  let pc = a.address_ranges[0].start
  assert_true(find_trap_symbols(caller.linked_code.unwrap(), pc) is Some(_))
  caller.set_callable_types([], [], [], [])
  assert_true(find_trap_symbols(caller.linked_code.unwrap(), pc) is Some(_))
  assert_eq(
    caller.call_with_context(caller.get_func_by_name("run").unwrap(), []),
    [17L],
  )
  caller.close()
  a.close()
  assert_eq(b.call_with_context(b.get_func_by_name("run").unwrap(), []), [42L])
}

///|
test "shared image and entry charges follow each budget's last lease" {
  let loaded = transaction_test_loaded_artifact()
  let a = @runtime.ResourceBudget::new()
  let b = @runtime.ResourceBudget::new()
  let qa = a.native_quota(CodeBytes)
  let qb = b.native_quota(CodeBytes)
  let first = loaded.acquire_image(code_quota=Some(qa))
  let second = loaded.acquire_image(code_quota=Some(qa))
  let other = loaded.acquire_image(code_quota=Some(qb))
  let image_bytes = qa.used()
  assert_true(image_bytes > 0L)
  assert_eq(qb.used(), image_bytes)
  let x = loaded.entry_trampolines().bind(Some(qa))
  let y = loaded.entry_trampolines().bind(Some(qa))
  let entry = x.address([], [])
  let total = qa.used()
  assert_true(total > image_bytes)
  assert_eq(y.address([], []), entry)
  assert_eq(qa.used(), total)
  first.release()
  x.clear()
  assert_eq(qa.used(), total)
  other.release()
  assert_eq(qb.used(), 0L)
  second.release()
  y.clear()
  assert_eq(qa.used(), 0L)
}

///|
test "image and callable admission return the same CodeBytes error" {
  let loaded = transaction_test_loaded_artifact()
  let probe = @runtime.ResourceBudget::new()
  let image = loaded.acquire_image(
    code_quota=Some(probe.native_quota(CodeBytes)),
  )
  let image_bytes = probe.used(CodeBytes)
  image.release()
  assert_true(image_bytes > 0L)
  for limit in [0L, image_bytes] {
    let budget = @runtime.ResourceBudget::new(code_bytes=limit)
    try
      JITModule::load_artifact(
        loaded,
        [FuncType([], [])],
        resource_budget=Some(budget),
      )
    catch {
      CodeQuotaExceeded => ()
      error => raise error
    } noraise {
      jm => {
        jm.close()
        fail("expected CodeBytes admission failure")
      }
    }
    assert_eq(budget.used(CodeBytes), 0L)
  }
}

///|
test "entry code is shared across instances and outlives the first context" {
  let baseline = executable_mapping_count()
  let loaded = transaction_test_loaded_artifact(signature=Signature([F64], []))
  let first = JITModule::load_artifact(loaded, [FuncType([F64], [])])
  defer first.close()
  let second = JITModule::load_artifact(loaded, [FuncType([F64], [])])
  defer second.close()
  let before = executable_mapping_count()
  let address = first.context.unwrap().entry_trampoline([F64], [])
  assert_eq(second.context.unwrap().entry_trampoline([F64], []), address)
  assert_eq(executable_mapping_count(), before + 1)
  first.close()
  assert_eq(second.call_with_context(second.get_func(0).unwrap(), [0L]), [])
  second.close()
  let next = JITModule::load_artifact(loaded, [FuncType([F64], [])])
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
    [FuncType([F64], [])],
    entry_cache=cache,
  )
  let address = first.context.unwrap().entry_trampoline([F64], [])
  first.close()
  let second = JITModule::load_artifact(
    transaction_test_loaded_artifact(signature=Signature([F64], [])),
    [FuncType([F64], [])],
    entry_cache=cache,
  )
  defer second.close()
  assert_eq(second.context.unwrap().entry_trampoline([F64], []), address)
  assert_eq(second.call_with_context(second.get_func(0).unwrap(), [0L]), [])
}

///|
test "shared entries are charged once per budget and reject insufficient budgets" {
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
      [FuncType(params[:], [])],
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
      [FuncType(params[:], [])],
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
      [FuncType(params[:], [])],
      resource_budget=Some(budget),
    )
    defer second.close()
    for _ in 0..<2 {
      assert_eq(second.context.unwrap().entry_trampoline(params, []), address)
    }
    // Only the bound callable is private to the second context.
    let body = loaded.artifact().functions[0].code.length().to_int64()
    assert_eq(budget.used(CodeBytes), 2L * base - body + charge)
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
  @wasmoon_jit.build_hostcall_import_bytes([], [], 0, target)
  .length()
  .to_int64()
}

///|
test "host import quota stops staging before a later missing import and rolls back" {
  let artifact = transaction_test_imports()
  let imports : Map[String, @wasmoon_jit.ImportFunctionResolution] = Map([
    ("f0", HostImportFunctionAddr(0)),
    ("f1", HostImportFunctionAddr(1)),
  ])
  let size = transaction_test_import_size()
  let before = executable_mapping_count()
  for limit in [0L, size, 2L * size] {
    let budget = @runtime.ResourceBudget::new(code_bytes=limit)
    try
      stage_artifact_imports(
        artifact.imports,
        @wasmoon_jit.host_native_target(),
        [FuncType([], []), FuncType([], []), FuncType([], [])],
        fn(i) {
          if i.module_name == "env" {
            imports.get(i.function_name).unwrap_or(UnsupportedImportFunction)
          } else {
            UnsupportedImportFunction
          }
        },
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
  let imports : Map[String, @wasmoon_jit.ImportFunctionResolution] = Map([
    ("f0", HostImportFunctionAddr(0)),
    ("f1", DirectImportFunction(123L)),
    ("f2", HostImportFunctionAddr(1)),
  ])
  let resolve = fn(i : @artifact.ImportIdentity) {
    if i.module_name == "env" {
      imports.get(i.function_name).unwrap_or(UnsupportedImportFunction)
    } else {
      UnsupportedImportFunction
    }
  }
  let size = transaction_test_import_size()
  let before = executable_mapping_count()
  let denied = @runtime.ResourceBudget::new(code_bytes=2L * size - 1L)
  try
    stage_artifact_imports(
      artifact.imports,
      @wasmoon_jit.host_native_target(),
      [FuncType([], []), FuncType([], []), FuncType([], [])],
      resolve,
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
    artifact.imports,
    @wasmoon_jit.host_native_target(),
    [FuncType([], []), FuncType([], []), FuncType([], [])],
    resolve,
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
