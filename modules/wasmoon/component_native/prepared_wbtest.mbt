///|
fn prepared_test_component(
  source : String,
) -> @component_validator.ValidatedComponent raise {
  @component_validator.validate_component_for_instantiation_with_config(
    @component.parse_component(@component_text.parse_component_wat(source)),
    ComponentValidationConfig(false),
  )
}

///|
test "component validation follows the decoded binary, never a host definition" {
  let component = prepared_test_component("(component (core module (func)))")
  let bytes = @component.parse_component(component.component_bytes()).core_modules[0]
  let store = @runtime.Store()
  defer store.close()
  let original = @runtime_impl.CoreModuleDefinition::decode(store, bytes)
  assert_true(original.with_validation(component).validation() is Some(_))
  let replacement = @runtime_impl.CoreModuleDefinition::decode(
    store, b"\x00asm\x01\x00\x00\x00",
  )
  assert_true(replacement.with_validation(component).validation() is None)
  let host : @runtime_impl.CoreModuleDefinition = HostModule(original.syntax())
  assert_true(host.with_validation(component).validation() is None)
}

///|
test "prepared code avoids compilation across independent live Stores" {
  let component = prepared_test_component(
    (
      #|(component
      #| (core module $M
      #|  (global $g (mut i32) (i32.const 40))
      #|  (func $start i32.const 41 global.set $g) (start $start)
      #|  (func (export "next") (result i32)
      #|   global.get $g i32.const 1 i32.add global.set $g global.get $g))
      #| (core instance $m (instantiate $M))
      #| (func (export "next") (result u32) (canon lift (core func $m "next"))))
    ),
  )
  let code = prepare_native_component_code([component])
  let compilations = Ref(0)
  fn session() -> @runtime_impl.ComponentLinker raise {
    let (engine, _) = native_component_session_with_contexts(
      fn(_) { () },
      prepared_code=Some(code),
      on_compile=fn() { compilations.val += 1 },
    )
    @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  }
  let first = session()
  defer first.close()
  let second = session()
  defer second.close()
  let a = first.instantiate("a", component)
  let b = second.instantiate("b", component)
  assert_true(a.call_exported_func("next", []) is [U32(42)])
  assert_true(a.call_exported_func("next", []) is [U32(43)])
  first.close()
  assert_true(b.call_exported_func("next", []) is [U32(42)])
  let third = session()
  defer third.close()
  let c = third.instantiate("c", component)
  assert_true(c.call_exported_func("next", []) is [U32(42)])
  inspect(compilations.val, content="0")
}

///|
test "prepared code does not execute guest start or retain failed instances" {
  let component = prepared_test_component(
    (
      #|(component
      #| (core module $M (func $start unreachable) (start $start))
      #| (core instance $m (instantiate $M)))
    ),
  )
  let code = prepare_native_component_code([component])
  for _ in 0..<2 {
    let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
      code.open_session(),
    )
    defer linker.close()
    let before = linker.get_store().counts()
    try linker.instantiate("trapping", component) catch {
      _ => ()
    } noraise {
      _ => fail("expected guest start to trap only during instantiation")
    }
    debug_inspect(
      linker.get_store().counts(),
      content=before.to_repr().to_string(),
    )
  }
}

///|
test "prepared code rejects reuse when imported globals become aliases" {
  for aliased in [false, true] {
    let second = if aliased { "a" } else { "b" }
    let source =
      $|(component
      $| (core module $P
      $|  (global (export "a") (mut i32) (i32.const 7))
      $|  (global (export "b") (mut i32) (i32.const 9)))
      $| (core instance $p (instantiate $P))
      $| (core module $C
      $|  (import "env" "x" (global $x (mut i32)))
      $|  (import "env" "y" (global $y (mut i32)))
      $|  (func (export "run") (result i32)
      $|   i32.const 42 global.set $x global.get $y))
      $| (core instance $c (instantiate $C (with "env" (instance
      $|  (export "x" (global $p "a"))
      $|  (export "y" (global $p "\{second}"))))))
      $| (func (export "run") (result u32) (canon lift (core func $c "run"))))
    let component = prepared_test_component(source)
    let code = prepare_native_component_code([component])
    let size = code.artifacts.length()
    let compilations = Ref(0)
    let (engine, _) = native_component_session_with_contexts(
      fn(_) { () },
      prepared_code=Some(code),
      on_compile=fn() { compilations.val += 1 },
    )
    let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
      engine,
    )
    defer linker.close()
    let instance = linker.instantiate("root", component)
    assert_true(
      instance.call_exported_func("run", []) is [U32(value)] &&
      value == (if aliased { 42 } else { 9 }),
    )
    assert_eq(compilations.val, if aliased { 1 } else { 0 })
    assert_eq(code.artifacts.length(), size)
  }
}

///|
test "prepared code matches actual imported memory maximum before reuse" {
  for maximum in [2, 4] {
    let source =
      $|(component
      $| (core module $P (memory (export "memory") 1 \{maximum}))
      $| (core instance $p (instantiate $P))
      $| (core module $C
      $|  (import "" "memory" (memory 1 4))
      $|  (func (export "grow") (param i32) (result i32)
      $|   local.get 0 memory.grow))
      $| (core instance $c (instantiate $C (with "" (instance
      $|  (export "memory" (memory $p "memory"))))))
      $| (func (export "grow") (param "pages" u32) (result u32)
      $|  (canon lift (core func $c "grow"))))
    let component = prepared_test_component(source)
    let code = prepare_native_component_code([component])
    let compilations = Ref(0)
    let (engine, _) = native_component_session_with_contexts(
      fn(_) { () },
      prepared_code=Some(code),
      on_compile=fn() { compilations.val += 1 },
    )
    let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
      engine,
    )
    defer linker.close()
    let instance = linker.instantiate("root", component)
    assert_true(
      instance.call_exported_func("grow", [U32(2)]) is [U32(value)] &&
      value == (if maximum == 2 { -1 } else { 1 }),
    )
    assert_eq(compilations.val, if maximum == 2 { 1 } else { 0 })
  }
}

///|
test "prepared code retains installation quotas and failure rollback" {
  let component = prepared_test_component(
    (
      #|(component
      #| (core module $M (func (export "run")))
      #| (core instance $m (instantiate $M))
      #| (func (export "run") (canon lift (core func $m "run"))))
    ),
  )
  let code = prepare_native_component_code([component])
  let budget = @runtime.ResourceBudget::new(code_bytes=0L)
  let denied = @runtime_impl.ComponentLinker::with_core_execution_engine(
    code.open_session(),
    resource_budget=Some(budget),
  )
  defer denied.close()
  let before = denied.get_store().counts()
  for _ in 0..<2 {
    try denied.instantiate("denied", component) catch {
      ResourceLimitExceeded(CodeBytes) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("prepared code bypassed installation quota")
    }
    debug_inspect(
      denied.get_store().counts(),
      content=before.to_repr().to_string(),
    )
    assert_eq(budget.used(CodeBytes), 0L)
    assert_eq(budget.used(Instances), 0L)
  }
  denied.close()
  let healthy = @runtime_impl.ComponentLinker::with_core_execution_engine(
    code.open_session(),
  )
  defer healthy.close()
  let instance = healthy.instantiate("healthy", component)
  assert_true(instance.call_exported_func("run", []).is_empty())
}

///|
test "prepared code covers nested definitions with bounded immutable storage" {
  let component = prepared_test_component(
    (
      #|(component
      #| (component $Child
      #|  (core module $M (func (export "run") (result i32) i32.const 42))
      #|  (core instance $m (instantiate $M))
      #|  (func (export "run") (result u32) (canon lift (core func $m "run"))))
      #| (instance $a (instantiate $Child))
      #| (instance $b (instantiate $Child))
      #| (alias export $b "run" (func $run))
      #| (export "run" (func $run)))
    ),
  )
  let code = prepare_native_component_code([component, component])
  assert_eq(code.artifacts.length(), 1)
  let compilations = Ref(0)
  let (engine, _) = native_component_session_with_contexts(
    fn(_) { () },
    prepared_code=Some(code),
    on_compile=fn() { compilations.val += 1 },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  defer linker.close()
  let instance = linker.instantiate("root", component)
  assert_true(instance.call_exported_func("run", []) is [U32(42)])
  assert_eq(compilations.val, 0)
  assert_eq(code.artifacts.length(), 1)
}

///|
test "prepared code cannot override the session compilation policy" {
  let component = prepared_test_component(
    (
      #|(component
      #| (core module $M (func (export "run") (result i32) i32.const 42))
      #| (core instance $m (instantiate $M))
      #| (func (export "run") (result u32) (canon lift (core func $m "run"))))
    ),
  )
  let code = prepare_native_component_code([component])
  let compilations = Ref(0)
  let (engine, _) = native_component_session_with_contexts(
    fn(_) { () },
    formbt=true,
    prepared_code=Some(code),
    on_compile=fn() { compilations.val += 1 },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  defer linker.close()
  let instance = linker.instantiate("root", component)
  assert_true(instance.call_exported_func("run", []) is [U32(42)])
  assert_eq(compilations.val, 1)
  assert_eq(code.artifacts.length(), 1)
}

///|
test "component compilation reentry cannot replace the owned core module" {
  let module_ = @core_wat.parse(
    "(module (func (export \"run\") (result i32) i32.const 42))",
  )
  let replacement = @core_wat.parse(
    "(module (func (export \"run\") (result i32) i32.const 99))",
  )
  @validator.validate_module(module_)
  let (store, instance) = @executor.instantiate_module(module_)
  defer store.close()
  let changed = Ref(false)
  let context = load_component_jit_context(
    HostModule(module_),
    instance,
    store,
    @wasmoon_jit.host_native_target(),
    fn(_) { false },
    on_compile=fn() {
      module_.codes[0] = replacement.codes[0]
      changed.val = true
    },
  )
  defer context.close()
  assert_true(changed.val)
  assert_eq(module_.codes[0], replacement.codes[0])
  assert_eq(context.call_core_func(store, instance, 0, []), [I32(42)])
}

///|
test "component preparation applies the range-check profile" {
  let component = prepared_test_component(
    (
      #|(component (core module $M
      #| (func $guard (param $i i32) (param $lo i32) (param $hi i32)
      #|   local.get $i local.get $hi i32.le_s if
      #|     local.get $i local.get $lo i32.ge_s if else unreachable end
      #|   else unreachable end)
      #| (func (export "scan") (param $n i32) (param $hi i32) (local $i i32)
      #|   block $done loop $next local.get $i local.get $n i32.ge_u br_if $done
      #|     local.get $i i32.const 0 local.get $hi call $guard
      #|     local.get $i i32.const 1 i32.add local.set $i br $next end end))
      #| (core instance $m (instantiate $M)))
    ),
  )
  for formbt in [false, true] {
    let prepared = prepare_native_component_code([component], formbt~)
    guard prepared.artifacts.values().to_array() is [artifact] else {
      fail("expected one core module")
    }
    assert_eq(
      artifact.loaded.artifact().functions[1].sources.any(s => {
        s.source.inline_origin is Some(_)
      }),
      formbt,
    )
  }
}

///|
test "inlined component stores retain the original core instruction offsets" {
  let source =
    #|(module (memory 1)
    #| (func $set (param i32 i32)
    #|   local.get 0 i32.const 1 i32.store
    #|   local.get 1 i32.const 2 i32.store8)
    #| (func (export "run") (param i32 i32)
    #|   local.get 0 local.get 1 call $set))
  let plain = @encoder.encode_bytes(@core_wat.parse(source))
  // An empty custom section shifts both stores and the call in the second binary.
  let shifted = Bytes::from_array([..plain[:8], 0, 1, 0, ..plain[8:]])
  let bytes = @component.encode_component_sections([
    CoreModule(plain),
    CoreModule(shifted),
    CoreInstance([{ expr: Instantiate(0, []), }, { expr: Instantiate(1, []), }]),
  ])
  let component = @component_validator.validate_component_for_instantiation_with_config(
    @component.parse_component(bytes),
    ComponentValidationConfig(false),
  )
  let prepared = prepare_native_component_code([component], formbt=true)
  assert_eq(prepared.artifacts.length(), 2)
  for _, artifact in prepared.artifacts {
    assert_true(
      artifact.loaded.artifact().functions[1].sources.any(s => {
        s.source.inline_origin is Some(_)
      }),
    )
  }
  for code in [Some(prepared), None] {
    let compilations = Ref(0)
    let (engine, contexts) = native_component_session_with_contexts(
      fn(_) { () },
      formbt=true,
      prepared_code=code,
      on_compile=fn() { compilations.val += 1 },
    )
    let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
      engine,
    )
    defer linker.close()
    let instance = linker.instantiate("root", component)
    assert_eq(compilations.val, if code is Some(_) { 0 } else { 2 })
    for index, binary in [plain, shifted] {
      let core = instance.core_instances[index].funcs["run"].instance
      let jit = contexts[core.store_index()].core.jit_module
      let run = jit.get_func(1).unwrap()
      for (args, opcode) in [([65536L, 0L], b'\x36'), ([0L, 65536L], b'\x3a')] {
        try jit.call_with_context(run, args) catch {
          JITTrap(MemoryOutOfBounds, _) => ()
          error => raise error
        } noraise {
          _ => fail("expected the store to trap")
        }
        guard jit.get_last_trap_report().unwrap().wasm_frames
          is [
            { func_idx: 0, wasm_offset: Some(store), .. },
            { func_idx: 1, wasm_offset: Some(call), .. },
            ..,
          ] else {
          fail("missing store or call-site offset")
        }
        assert_eq(binary[store.to_int()], opcode)
        assert_eq(binary[call.to_int()], b'\x10')
      }
    }
  }
}

///|
test "an exported binary core module retains trap offsets across linkers" {
  let provider = prepared_test_component(
    (
      #|(component (core module $m (memory 1)
      #|   (func $set (param i32) local.get 0 i32.const 9 i32.store)
      #|   (func (export "run") (param i32) local.get 0 call $set))
      #| (export "m" (core module $m)))
    ),
  )
  let consumer = prepared_test_component(
    (
      #|(component (core type $t (module))
      #|  (import "m" (core module $m (type $t)))
      #|  (core instance $i (instantiate $m)))
    ),
  )
  let provider_linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
    open_native_component_session(formbt=true),
  )
  defer provider_linker.close()
  let exported = provider_linker
    .instantiate("provider", provider)
    .get_export("m")
    .unwrap()
  let (engine, contexts) = native_component_session_with_contexts(
    fn(_) { () },
    formbt=true,
  )
  let consumer_linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine,
  )
  defer consumer_linker.close()
  consumer_linker.add_import("m", exported)
  provider_linker.close()
  let instance = consumer_linker.instantiate("consumer", consumer)
  let core = instance.core_instances[0].funcs["run"].instance
  let jit = contexts[core.store_index()].core.jit_module
  try jit.call_with_context(jit.get_func(1).unwrap(), [65536L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    err => raise err
  } noraise {
    _ => fail("expected store trap")
  }
  let frames = jit.get_last_trap_report().unwrap().wasm_frames
  guard frames
    is [
      { func_idx: 0, wasm_offset: Some(store), .. },
      { func_idx: 1, wasm_offset: Some(call), .. },
      ..,
    ] else {
    fail("missing store or call-site offset")
  }
  let bytes = @component.parse_component(provider.component_bytes()).core_modules[0]
  assert_eq(bytes[store.to_int()], b'\x36')
  assert_eq(bytes[call.to_int()], b'\x10')
}

///|
test "a prepared Component applies the calling Store's NaN policy" {
  let component = prepared_test_component(
    (
      #|(component
      #| (core module $m (func (export "bits") (result i32)
      #|   f32.const nan:0x400001 f32.const 1 f32.add i32.reinterpret_f32))
      #| (core instance $i (instantiate $m))
      #| (func (export "bits") (result u32) (canon lift (core func $i "bits"))))
    ),
  )
  for policy in [false, true] {
    let prepared = prepare_native_component_code(
      [component],
      nan_canonicalization=policy,
    )
    let compiled = Ref(0)
    let (engine, _) = native_component_session_with_contexts(
      fn(_) { () },
      prepared_code=Some(prepared),
      on_compile=fn() { compiled.val += 1 },
    )
    let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(
      engine,
    )
    defer linker.close()
    let instance = linker.instantiate("root", component)
    let bits = instance.call_exported_func("bits", [])
    guard bits is [U32(value)] else { fail("expected NaN bits") }
    assert_eq(value.reinterpret_as_uint() & 0x7f80_0000U, 0x7f80_0000U)
    assert_eq(
      compiled.val,
      if policy == linker.get_store().nan_canonicalization {
        0
      } else {
        1
      },
    )
  }
}

///|
extern "c" fn fail_binding_allocation(attempt : Int32) -> Unit = "wasmoon_native_fail_allocation_for_tests"

///|
test "failed global binding publishes neither cells nor callable registrations" {
  let module_ = @core_wat.parse(
    (
      #|(module (global (mut i32) (i32.const 7)) (global (mut i32) (i32.const 9))
      #| (func (export "run") (result i32) global.get 1))
    ),
  )
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
  )
  let loaded = verify_component_artifact(artifact)
  let mut global_failures = 0
  for attempt in 1..<=12 {
    let (store, instance) = @executor.instantiate_module(module_)
    defer store.close()
    fn load() -> @jit.JITModule raise {
      @jit.JITModule::load_artifact(loaded, [FuncType([], [I32])])
    }
    let jm = load()
    let candidate = jm.get_func_ptr(0)
    fail_binding_allocation(attempt)
    let result = Ok(
      @core_jit.bind_owned_jit_module_context(module_, jm, instance, store, classify_suspension=fn(
        _,
      ) {
        false
      }),
    ) catch {
      error => Err(error)
    }
    fail_binding_allocation(0)
    match result {
      Ok((context, _)) => context.close()
      Err(error) => {
        if error is GlobalInit(OutOfMemory) {
          global_failures += 1
        }
        assert_true(store.jit_funcref_entries().is_empty())
        let published = Ref(false)
        store.bind_native_callable_view(fn(_, entries) {
          published.val = entries.any(entry => entry.0 == candidate)
        })
        assert_false(published.val)
        for address in instance.global_addrs {
          assert_true(store.get_global(address).native_binding() is None)
        }
        let (context, _) = @core_jit.bind_owned_jit_module_context(
          module_,
          load(),
          instance,
          store,
          classify_suspension=fn(_) { false },
        )
        defer context.close()
        assert_eq(context.call_core_func(store, instance, 0, []), [I32(9)])
      }
    }
  }
  assert_true(global_failures >= 2)
}

///|
test "same-name imports resolve the function assigned to each instance slot" {
  let provider = @core_wat.parse(
    "(module (func (param i32)) (func (param f64)))",
  )
  let (store, instance) = @executor.instantiate_module(provider)
  defer store.close()
  let resolve = @core_jit.jit_import_resolver(instance, store)
  for index, address in instance.func_addrs {
    let import_ = @wasmoon_jit.wasm_import_identity(
      index,
      "env",
      "f",
      store.get_func_type(address),
    )
    guard resolve(import_) is HostImportFunctionAddr(resolved) else {
      fail("expected a Store function")
    }
    assert_eq(resolved, address)
  }
}

///|
test "rollback and both close orders return bound JIT code reservations" {
  let module_ = @core_wat.parse("(module (func (result i32) i32.const 7))")
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
  )
  let loaded = verify_component_artifact(artifact)
  for store_first in [false, true] {
    let budget = @runtime.ResourceBudget::new()
    let (store, instance) = @executor.instantiate_module(module_)
    defer store.close()
    fn bind() -> @core_jit.JITModuleContext raise {
      let jm = @jit.JITModule::load_artifact(
        loaded,
        [FuncType([], [I32])],
        resource_budget=Some(budget),
      )
      @core_jit.bind_owned_jit_module_context(module_, jm, instance, store, classify_suspension=fn(
        _,
      ) {
        false
      }).0
    }
    let first = bind()
    let baseline = budget.used(CodeBytes)
    assert_true(baseline > 0L)
    let original = store.lookup_jit_funcref_ptr(instance.func_addrs[0])
    assert_true(original is Some(_))
    store.with_instantiation(fn() -> Unit raise {
      let second = bind()
      assert_true(budget.used(CodeBytes) > baseline)
      assert_not_eq(
        store.lookup_jit_funcref_ptr(instance.func_addrs[0]),
        original,
      )
      second.close()
      raise @runtime.RuntimeError::OutOfMemory
    }) catch {
      @runtime.RuntimeError::OutOfMemory => ()
      error => fail(error.to_string())
    }
    assert_eq(budget.used(CodeBytes), baseline)
    assert_eq(store.lookup_jit_funcref_ptr(instance.func_addrs[0]), original)
    let second = bind()
    if store_first {
      store.close()
    } else {
      first.close()
      assert_eq(second.call_core_func(store, instance, 0, []), [I32(7)])
      second.close()
      assert_true(store.jit_funcref_entries().is_empty())
    }
    assert_eq(budget.used(CodeBytes), 0L)
    assert_eq(first.jit_module.get_func_count(), 0)
    assert_eq(second.jit_module.get_func_count(), 0)
    first.close()
    second.close()
  }
}

///|
test "Core binding preserves code quota errors during continuation preparation" {
  let features = @validator.WasmFeatures(stack_switching=true)
  let m = @core_wat.parse(
    (
      #|(module (type $f (func)) (type $c (cont $f)) (func (export "run")))
    ),
  )
  @validator.validate_module(m, features~)
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    m,
    debug=false,
    dump_on_trap=false,
    features~,
  )
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    m,
    Imports(store),
  )
  let probe = @runtime.ResourceBudget::new()
  fn load(budget : @runtime.ResourceBudget) -> @jit.JITModule raise {
    @jit.JITModule::load_artifact(
      loaded,
      @core_jit.build_func_signatures(m),
      resource_budget=Some(budget),
    )
  }
  let healthy = load(probe)
  let used = probe.used(CodeBytes)
  healthy.close()
  assert_true(used > 0L)
  let budget = @runtime.ResourceBudget::new(code_bytes=used)
  let jm = load(budget)
  defer jm.close()
  try
    @core_jit.bind_owned_jit_module_context(m, jm, instance, store, classify_suspension=fn(
      _,
    ) {
      false
    })
  catch {
    SegmentInit(ResourceLimitExceeded(CodeBytes)) => ()
    error => raise error
  } noraise {
    _ => fail("expected continuation code quota denial")
  }
  assert_eq(budget.used(CodeBytes), 0L)
}
