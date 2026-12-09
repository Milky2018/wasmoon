///|
fn append_bytes(dst : Array[Byte], src : Array[Byte]) -> Unit {
  dst.append(src)
}

///|
fn leb_u32(n : Int32) -> Array[Byte] {
  let mut value = n
  let bytes : Array[Byte] = []
  while true {
    let mut byte = value & 0x7f
    value = value >> 7
    if value != 0 {
      byte = byte | 0x80
    }
    bytes.push(byte.to_byte())
    if value == 0 {
      break
    }
  }
  bytes
}

///|
fn build_component(sections : Array[(Int32, Array[Byte])]) -> Bytes {
  let bytes : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x0d', b'\x00', b'\x01', b'\x00',
  ]
  for (id, payload) in sections {
    bytes.push(id.to_byte())
    append_bytes(bytes, leb_u32(payload.length()))
    append_bytes(bytes, payload)
  }
  Bytes::from_array(bytes)
}

///|
fn encode_name(name_bytes : Array[Byte]) -> Array[Byte] {
  let out : Array[Byte] = [b'\x00']
  append_bytes(out, leb_u32(name_bytes.length()))
  append_bytes(out, name_bytes)
  out
}

///|
fn vec_payload(entries : Array[Array[Byte]]) -> Array[Byte] {
  let payload : Array[Byte] = []
  append_bytes(payload, leb_u32(entries.length()))
  for entry in entries {
    append_bytes(payload, entry)
  }
  payload
}

///|
fn import_entry_func(name_bytes : Array[Byte], type_idx : Int32) -> Array[Byte] {
  let entry : Array[Byte] = []
  append_bytes(entry, encode_name(name_bytes))
  entry.push(b'\x01')
  append_bytes(entry, leb_u32(type_idx))
  entry
}

///|
fn export_entry_func(name_bytes : Array[Byte], func_idx : Int32) -> Array[Byte] {
  let entry : Array[Byte] = []
  append_bytes(entry, encode_name(name_bytes))
  entry.push(b'\x01')
  append_bytes(entry, leb_u32(func_idx))
  entry.push(b'\x00')
  entry
}

///|
fn export_entry_core_func(
  name_bytes : Array[Byte],
  func_idx : Int32,
) -> Array[Byte] {
  let entry : Array[Byte] = []
  append_bytes(entry, encode_name(name_bytes))
  entry.push(b'\x00')
  entry.push(b'\x00')
  append_bytes(entry, leb_u32(func_idx))
  entry.push(b'\x00')
  entry
}

///|
fn alias_core_export_func(
  core_inst_idx : Int32,
  name_bytes : Array[Byte],
) -> Array[Byte] {
  let entry : Array[Byte] = []
  entry.push(b'\x00')
  entry.push(b'\x00')
  entry.push(b'\x01')
  append_bytes(entry, leb_u32(core_inst_idx))
  append_bytes(entry, leb_u32(name_bytes.length()))
  append_bytes(entry, name_bytes)
  entry
}

///|
fn core_instance_instantiate(module_idx : Int32) -> Array[Byte] {
  let entry : Array[Byte] = []
  entry.push(b'\x00')
  append_bytes(entry, leb_u32(module_idx))
  entry.push(b'\x00')
  entry
}

///|
fn canon_lift_entry(core_func_idx : Int32, type_idx : Int32) -> Array[Byte] {
  let entry : Array[Byte] = []
  entry.push(b'\x00')
  entry.push(b'\x00')
  append_bytes(entry, leb_u32(core_func_idx))
  entry.push(b'\x00')
  append_bytes(entry, leb_u32(type_idx))
  entry
}

///|
fn canon_lower_entry(func_idx : Int32) -> Array[Byte] {
  let entry : Array[Byte] = []
  entry.push(b'\x01')
  entry.push(b'\x00')
  append_bytes(entry, leb_u32(func_idx))
  entry.push(b'\x00')
  entry
}

///|
/// Parse and validate a WAT component, returning instantiation evidence.
fn validated_wat(wat : String) -> @component_model.ValidatedComponent raise {
  @component_model.validate_component_for_instantiation_with_config(
    @component_types.parse_component(@component_text.parse_component_wat(wat)),
    ComponentValidationConfig(false),
  )
}

///|
/// The canonical provider fixture: exports "f" returning 7 as u32.
fn validated_provider() -> @component_model.ValidatedComponent raise {
  validated_wat(
    (
      #|(component
      #|  (core module $m (func (export "f") (result i32) (i32.const 7)))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "f") (result u32) (canon lift (core func $i "f"))))
      #|
    ),
  )
}

///|
/// Classify a lifecycle operation's outcome into the stable buckets the
/// lifecycle regressions assert on.
fn[T] lifecycle_outcome(
  run : () -> T raise @runtime_impl.ComponentRuntimeError,
) -> String {
  try run() catch {
    Cancelled => "cancelled"
    ReentrantInstantiation => "reentrant"
    _ => "failed"
  } noraise {
    _ => "completed"
  }
}

///|
test "component runtime: host import canonical roundtrip" {
  let type_payload : Array[Byte] = [0x01, 0x40, 0x01, 0x00, 0x7a, 0x00, 0x7a]
  let import_payload = vec_payload([import_entry_func([], 0)])
  let canon_payload = vec_payload([canon_lower_entry(0), canon_lift_entry(0, 0)])
  let export_payload = vec_payload([export_entry_func([], 1)])
  let bytes = build_component([
    (7, type_payload),
    (10, import_payload),
    (8, canon_payload),
    (11, export_payload),
  ])
  let component = @component_types.parse_component(bytes) catch {
    e => return fail("parse component failed: \{e}")
  }
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let func_type : @component_types.FuncType = {
    is_async: false,
    params: [{ label: "", ty: Prim(S32), }],
    result: Some(Prim(S32)),
  }
  let host = fn(
    args : Array[@runtime_impl.ComponentValue],
  ) -> Array[@runtime_impl.ComponentValue] raise @runtime_impl.ComponentRuntimeError {
    match args {
      [S32(n)] => [S32(n + 1)]
      _ => raise HostCallError("unexpected args")
    }
  }
  linker.add_func("", func_type, host)
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  let instance = linker.instantiate("host_import", validated)
  let results = instance.call_exported_func("", [S32(41)])
  debug_inspect(results, content="[S32(42)]")
}

///|
test "component runtime: canon lift core func" {
  let wat = "(module (func (export \"inc\") (param i32) (result i32) local.get 0 i32.const 1 i32.add))"
  let mod_ = @wat.parse(wat) catch {
    e => return fail("parse wat failed: \{e}")
  }
  let wasm_bytes : Array[Byte] = @encoder.encode(mod_).map(v => v.to_byte())
  let core_instance_payload = vec_payload([core_instance_instantiate(0)])
  let name_inc : Array[Byte] = [b'i', b'n', b'c']
  let alias_payload = vec_payload([alias_core_export_func(0, name_inc)])
  let type_payload : Array[Byte] = [0x01, 0x40, 0x01, 0x00, 0x7a, 0x00, 0x7a]
  let canon_payload = vec_payload([canon_lift_entry(0, 0)])
  let export_payload = vec_payload([export_entry_func(name_inc, 0)])
  let bytes = build_component([
    (1, wasm_bytes),
    (2, core_instance_payload),
    (6, alias_payload),
    (7, type_payload),
    (8, canon_payload),
    (11, export_payload),
  ])
  let component = @component_types.parse_component(bytes) catch {
    e => return fail("parse component failed: \{e}")
  }
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  let instance = linker.instantiate("canon_lift", validated)
  let results = instance.call_exported_func("inc", [S32(41)])
  debug_inspect(results, content="[S32(42)]")
}

///|
test "component runtime: core trap names are isolated per Linker" {
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (core module $m (func (export "f") (result i32) unreachable))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "f") (result u32) (canon lift (core func $i "f"))))
      #|
    ),
  )
  let validated = @component_model.validate_component_for_instantiation_with_config(
    @component_types.parse_component(bytes),
    ComponentValidationConfig(false),
  )
  let first_linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let first = first_linker.instantiate("first", validated)
  let second_linker = @runtime_impl.ComponentLinker::ComponentLinker()
  second_linker.instantiate("second", validated) |> ignore
  let message = try first.call_exported_func("f", []) catch {
    error => error.to_string()
  } noraise {
    _ => "did not trap"
  }
  debug_inspect(message.contains("core=first::coreinst0"), content="true")
  first_linker.close()
  second_linker.close()
}

///|
test "component runtime: core execution crosses the configured engine seam" {
  let wat = "(module (func (export \"inc\") (param i32) (result i32) local.get 0 i32.const 1 i32.add))"
  let mod_ = @wat.parse(wat) catch {
    e => return fail("parse wat failed: \{e}")
  }
  let wasm_bytes : Array[Byte] = @encoder.encode(mod_).map(v => v.to_byte())
  let core_instance_payload = vec_payload([core_instance_instantiate(0)])
  let name_inc : Array[Byte] = [b'i', b'n', b'c']
  let alias_payload = vec_payload([alias_core_export_func(0, name_inc)])
  let type_payload : Array[Byte] = [0x01, 0x40, 0x01, 0x00, 0x7a, 0x00, 0x7a]
  let canon_payload = vec_payload([canon_lift_entry(0, 0)])
  let export_payload = vec_payload([export_entry_func(name_inc, 0)])
  let bytes = build_component([
    (1, wasm_bytes),
    (2, core_instance_payload),
    (6, alias_payload),
    (7, type_payload),
    (8, canon_payload),
    (11, export_payload),
  ])
  let component = @component_types.parse_component(bytes) catch {
    e => return fail("parse component failed: \{e}")
  }
  let registrations : Array[(Int32, Int32)] = []
  let calls : Array[
    (Int32, Int32, Array[@types.Value], @runtime_impl.CoreExecutionRequest),
  ] = []
  let closes = Ref(0)
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(_store, module_, instance) {
      registrations.push((module_.codes.length(), instance.store_index()))
    },
    fn(
      store,
      instance,
      func_idx,
      args,
      request,
    ) raise @runtime_impl.ComponentRuntimeError {
      calls.push((instance.store_index(), func_idx, args.copy(), request))
      let results = @executor.call_func_by_index(
        store, instance, func_idx, args,
      ) catch {
        e => raise CanonCallError(e.to_string())
      }
      Returned(results)
    },
    close=fn() { closes.val = closes.val + 1 },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  let instance = linker.instantiate("engine_seam", validated)
  let results = instance.call_exported_func("inc", [S32(41)])
  linker.close()
  linker.close()
  debug_inspect(
    (registrations, calls, results, closes.val),
    content=(
      #|(
      #|  [(1, 0)],
      #|  [
      #|    (
      #|      0,
      #|      0,
      #|      [I32(41)],
      #|      {
      #|        style: RunToCompletion,
      #|        backend: PreferNative,
      #|        suspension: RunToReturn,
      #|      },
      #|    ),
      #|  ],
      #|  [S32(42)],
      #|  1,
      #|)
    ),
  )
}

///|
test "component runtime: core call style is independent from backend policy" {
  debug_inspect(
    [
      @runtime_impl.CoreExecutionRequest::CoreExecutionRequest(
        RunToCompletion,
        PreferNative,
        RunToReturn,
      ),
      CoreExecutionRequest(CallbackStep, PreferNative, Resumable),
      CoreExecutionRequest(Stackful, PreferNative, Resumable),
      CoreExecutionRequest(RunToCompletion, InterpreterOnly, RunToReturn),
    ],
    content=(
      #|[
      #|  {
      #|    style: RunToCompletion,
      #|    backend: PreferNative,
      #|    suspension: RunToReturn,
      #|  },
      #|  { style: CallbackStep, backend: PreferNative, suspension: Resumable },
      #|  { style: Stackful, backend: PreferNative, suspension: Resumable },
      #|  {
      #|    style: RunToCompletion,
      #|    backend: InterpreterOnly,
      #|    suspension: RunToReturn,
      #|  },
      #|]
    ),
  )
}

///|
test "executor continuation resumes after the suspended instruction" {
  let source =
    #|(module
    #|  (import "host" "suspend" (func $suspend))
    #|  (global $count (mut i32) (i32.const 0))
    #|  (func (export "run") (result i32)
    #|    global.get $count
    #|    i32.const 1
    #|    i32.add
    #|    global.set $count
    #|    call $suspend
    #|    global.get $count
    #|    i32.const 1
    #|    i32.add
    #|    global.set $count
    #|    global.get $count))
  let module_ = @wat.parse(source) catch {
    error => return fail("parse wat failed: \{error}")
  }
  let linker = @runtime.Linker::Linker()
  let attempts = [0]
  linker.add_host_func("host", "suspend", fn(
    _args,
  ) raise @runtime.RuntimeError {
    attempts[0] = attempts[0] + 1
    if attempts[0] == 1 {
      raise Unreachable
    }
    []
  })
  let instance = @executor.instantiate_with_linker(
    linker, "continuation", module_,
  )
  let initial = @executor.call_func_by_index_resumable(
    linker.get_store(),
    instance,
    1,
    [],
    fn(_error) { if attempts[0] == 1 { Some(7L) } else { None } },
  )
  guard initial is Suspended(HostCall(7L), continuation) else {
    return fail("expected suspended interpreter invocation")
  }
  let resumed = continuation.continue_execution()
  debug_inspect((attempts, resumed), content="([2], Returned([I32(2)]))")
}

///|
test "executor continuation preserves nested calls and control frames" {
  let source =
    #|(module
    #|  (import "host" "suspend" (func $suspend))
    #|  (global $count (mut i32) (i32.const 0))
    #|  (func $nested (result i32)
    #|    global.get $count
    #|    i32.const 1
    #|    i32.add
    #|    global.set $count
    #|    block (result i32)
    #|      call $suspend
    #|      global.get $count
    #|      i32.const 10
    #|      i32.add
    #|    end)
    #|  (func (export "run") (result i32)
    #|    call $nested
    #|    i32.const 2
    #|    i32.mul))
  let module_ = @wat.parse(source) catch {
    error => return fail("parse wat failed: \{error}")
  }
  let linker = @runtime.Linker::Linker()
  let attempts = [0]
  linker.add_host_func("host", "suspend", fn(
    _args,
  ) raise @runtime.RuntimeError {
    attempts[0] = attempts[0] + 1
    if attempts[0] == 1 {
      raise Unreachable
    }
    []
  })
  let instance = @executor.instantiate_with_linker(
    linker, "nested_continuation", module_,
  )
  let initial = @executor.call_func_by_index_resumable(
    linker.get_store(),
    instance,
    2,
    [],
    fn(_error) { if attempts[0] == 1 { Some(11L) } else { None } },
  )
  guard initial is Suspended(HostCall(11L), continuation) else {
    return fail("expected nested interpreter invocation to suspend")
  }
  let resumed = continuation.continue_execution()
  debug_inspect((attempts, resumed), content="([2], Returned([I32(22)]))")
}

///|
test "executor continuation resumes repeated loop suspensions" {
  let source =
    #|(module
    #|  (import "host" "suspend" (func $suspend))
    #|  (global $count (mut i32) (i32.const 0))
    #|  (func (export "run") (result i32)
    #|    loop
    #|      call $suspend
    #|      global.get $count
    #|      i32.const 1
    #|      i32.add
    #|      global.set $count
    #|      global.get $count
    #|      i32.const 3
    #|      i32.lt_s
    #|      br_if 0
    #|    end
    #|    global.get $count))
  let module_ = @wat.parse(source) catch {
    error => return fail("parse wat failed: \{error}")
  }
  let linker = @runtime.Linker::Linker()
  let attempts = [0]
  linker.add_host_func("host", "suspend", fn(
    _args,
  ) raise @runtime.RuntimeError {
    attempts[0] = attempts[0] + 1
    if attempts[0] % 2 == 1 {
      raise Unreachable
    }
    []
  })
  let instance = @executor.instantiate_with_linker(
    linker, "loop_continuation", module_,
  )
  let mut outcome = @executor.call_func_by_index_resumable(
    linker.get_store(),
    instance,
    1,
    [],
    fn(_error) { if attempts[0] % 2 == 1 { Some(13L) } else { None } },
  )
  let suspensions = [0]
  while outcome is Suspended(_, _) {
    match outcome {
      Suspended(HostCall(13L), continuation) => {
        suspensions[0] = suspensions[0] + 1
        outcome = continuation.continue_execution()
      }
      _ => return fail("unexpected continuation token")
    }
  }
  debug_inspect(
    (attempts, suspensions, outcome),
    content="([6], [3], Returned([I32(3)]))",
  )
}

///|
test "ordinary interpreter loops remain iterative" {
  let source =
    #|(module
    #|  (func (export "run") (param i32) (result i32)
    #|    loop
    #|      local.get 0
    #|      i32.const 1
    #|      i32.sub
    #|      local.tee 0
    #|      br_if 0
    #|    end
    #|    local.get 0))
  let module_ = @wat.parse(source) catch {
    error => return fail("parse wat failed: \{error}")
  }
  let linker = @runtime.Linker::Linker()
  let instance = @executor.instantiate_with_linker(
    linker, "iterative_loop", module_,
  )
  let result = @executor.call_func_by_index(linker.get_store(), instance, 0, [
    I32(100000),
  ])
  debug_inspect(result, content="[I32(0)]")
}

///|
test "component runtime: canon lower to core func" {
  let name_inc : Array[Byte] = [b'i', b'n', b'c']
  let name_core : Array[Byte] = [b'c', b'o', b'r', b'e']
  let type_payload : Array[Byte] = [0x01, 0x40, 0x01, 0x00, 0x7a, 0x00, 0x7a]
  let import_payload = vec_payload([import_entry_func(name_inc, 0)])
  let canon_payload = vec_payload([canon_lower_entry(0)])
  // Directly exporting a core func (0x00 0x00) from a component export section
  // is rejected by Component Model validation.
  let export_payload = vec_payload([export_entry_core_func(name_core, 0)])
  let invalid_bytes = build_component([
    (7, type_payload),
    (10, import_payload),
    (8, canon_payload),
    (11, export_payload),
  ])
  let invalid_component = @component_types.parse_component(invalid_bytes) catch {
    e => return fail("parse invalid component failed: \{e}")
  }
  try
    @component_model.validate_component_with_config(
      invalid_component,
      ComponentValidationConfig(false),
    )
  catch {
    SectionParseError(11, _) => ()
    e => return fail("expected SectionParseError(11, _), got \{e}")
  } noraise {
    _ => return fail("expected core func component export to fail validation")
  }

  let bytes = build_component([
    (7, type_payload),
    (10, import_payload),
    (8, canon_payload),
  ])
  let component = @component_types.parse_component(bytes) catch {
    e => return fail("parse component failed: \{e}")
  }
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let func_type : @component_types.FuncType = {
    is_async: false,
    params: [{ label: "", ty: Prim(S32), }],
    result: Some(Prim(S32)),
  }
  let host = fn(
    args : Array[@runtime_impl.ComponentValue],
  ) -> Array[@runtime_impl.ComponentValue] raise @runtime_impl.ComponentRuntimeError {
    match args {
      [S32(n)] => [S32(n + 1)]
      _ => raise HostCallError("unexpected args")
    }
  }
  linker.add_func("inc", func_type, host)
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  let instance = linker.instantiate("canon_lower", validated)
  if instance.core_funcs.length() != 1 {
    return fail("missing lowered core func")
  }
  let core_func = instance.core_funcs[0]
  let store = linker.get_store()
  let results = @executor.call_func_by_index(
    store,
    core_func.instance,
    core_func.func_idx,
    [I32(41)],
  ) catch {
    e => return fail("call core func failed: \{e}")
  }
  debug_inspect(results, content="[I32(42)]")
}

///|
/// Regression test for ISS-372.
///
/// A component that defines a nested component stores a closure whose
/// `outer_stack` contains the enclosing instance itself — required for
/// `alias outer` resolution, and a deliberate reference cycle that reference
/// counting can never reclaim. Terminal linker close must break the graph,
/// or every such instance survives close along with its imports and their
/// per-function type-space copies. LeakSanitizer measured 45KB retained per
/// instantiation before the release was added.
test "linker close releases nested-component instance graphs" {
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (component $inner
      #|    (core module $m (func (export "f") (result i32) (i32.const 7)))
      #|    (core instance $i (instantiate $m))
      #|    (func (export "f") (result u32) (canon lift (core func $i "f"))))
      #|  (instance $one (instantiate $inner))
      #|  (alias export $one "f" (func $f))
      #|  (export "f" (func $f)))
      #|
    ),
  )
  let component = @component_types.parse_component(bytes)
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let instance = linker.instantiate("nested", validated)
  // The self-cycle exists while the linker is open: the instance's nested
  // component closures carry the instance itself in their outer stacks.
  debug_inspect(instance.components.length() > 0, content="true")
  linker.close()
  // Terminal close breaks the graph so reference counting can reclaim it.
  debug_inspect(
    (
      instance.components.length(),
      instance.instances.length(),
      instance.funcs.length(),
      instance.exports.length(),
    ),
    content="(0, 0, 0, 0)",
  )
}

///|
/// Regression test for the ISS-357 boundary gaps: validation evidence holds
/// an isolated snapshot rebuilt from the component's sections, so mutating
/// the raw component after validation cannot change what the runtime
/// instantiates.
test "component runtime: evidence survives raw component mutation" {
  // This test needs the raw parsed component and its bytes, so it does not
  // use `validated_provider`.
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (core module $m (func (export "f") (result i32) (i32.const 7)))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "f") (result u32) (canon lift (core func $i "f"))))
      #|
    ),
  )
  let component = @component_types.parse_component(bytes)
  let validated = @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
  // Erase every mutable view reachable through the caller's raw reference.
  component.binary.sections.clear()
  component.sections.clear()
  component.core_modules.clear()
  component.core_instances.clear()
  component.core_types.clear()
  component.types.clear()
  component.imports.clear()
  component.exports.clear()
  component.instances.clear()
  component.aliases.clear()
  component.canons.clear()
  component.components.clear()
  // The evidence exposes only immutable bytes, so it has no mutation path
  // that can change what a later instantiation reads.
  inspect(validated.component_bytes() == bytes, content="true")
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let instance = linker.instantiate("mutated", validated)
  let results = instance.call_exported_func("f", [])
  debug_inspect(results, content="[U32(7)]")
  linker.close()
}

///|
test "component runtime: rollback hook callback close rolls back once" {
  let validated = validated_wat("(component)")
  let linker_slot : Ref[@runtime_impl.ComponentLinker?] = Ref(None)
  let rollback_hooks = Ref(0)
  let rollbacks = Ref(0)
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(_store, _module, _instance) { () },
    fn(_store, _instance, _func_idx, _args, _request) { Returned([]) },
    register_rollback=fn(registrar) {
      rollback_hooks.val = rollback_hooks.val + 1
      if linker_slot.val is Some(linker) {
        linker.close()
      }
      registrar.on_rollback(fn() { rollbacks.val = rollbacks.val + 1 })
    },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  linker_slot.val = Some(linker)
  let outcome = lifecycle_outcome(() => {
    linker.instantiate("closing-at-rollback-hook", validated)
  })
  debug_inspect(outcome, content="\"cancelled\"")
  debug_inspect(rollback_hooks.val, content="1")
  debug_inspect(rollbacks.val, content="1")
  debug_inspect(
    linker.get_component("closing-at-rollback-hook") is None,
    content="true",
  )
}

///|
/// Lifecycle regression: an engine registration callback that closes its own
/// linker must not let the instantiation commit. Registration now holds a
/// lifecycle lease like invoke, so the close defers until the registration
/// returns, the registration refuses to commit into a closing engine, and
/// the instantiation surfaces `Cancelled` instead of registering an instance
/// graph that nothing would ever release.
test "component runtime: close during engine registration cancels instantiation" {
  let validated = validated_provider()
  let linker_slot : Ref[@runtime_impl.ComponentLinker?] = Ref(None)
  let registrations = Ref(0)
  let rollbacks = Ref(0)
  let reentry = Ref("not attempted")
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(_store, _module, _instance) {
      registrations.val = registrations.val + 1
      if linker_slot.val is Some(linker) {
        linker.close()
        reentry.val = lifecycle_outcome(() => {
          linker.instantiate("closing-reentrant", validated)
        })
      }
    },
    fn(
      _store,
      _instance,
      _func_idx,
      _args,
      _request,
    ) raise @runtime_impl.ComponentRuntimeError {
      raise HostCallError("invoke must not run in this test")
    },
    register_rollback=fn(registrar) {
      registrar.on_rollback(fn() { rollbacks.val = rollbacks.val + 1 })
    },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  linker_slot.val = Some(linker)
  let outcome = lifecycle_outcome(() => linker.instantiate("closing", validated))
  debug_inspect(outcome, content="\"cancelled\"")
  debug_inspect(registrations.val, content="1")
  debug_inspect(rollbacks.val, content="1")
  debug_inspect(reentry.val, content="\"cancelled\"")
  // The aborted instantiation must not resurrect state in the closed linker.
  debug_inspect(linker.get_component("closing") is None, content="true")
  debug_inspect(
    linker.get_component("closing-reentrant") is None,
    content="true",
  )
  // The linker is terminally closed: later instantiations are refused at
  // entry, before any section runs.
  let after_close = lifecycle_outcome(() => {
    linker.instantiate("after-close", validated)
  })
  debug_inspect(after_close, content="\"cancelled\"")
  debug_inspect(registrations.val, content="1")
}

///|
test "component runtime: same-Linker reentrant instantiation is rejected" {
  let validated = validated_provider()
  let linker_slot : Ref[@runtime_impl.ComponentLinker?] = Ref(None)
  let did_reenter = Ref(false)
  let reentry = Ref("not attempted")
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(_store, _module, _instance) raise @runtime_impl.ComponentRuntimeError {
      if !did_reenter.val {
        did_reenter.val = true
        if linker_slot.val is Some(linker) {
          reentry.val = lifecycle_outcome(() => {
            linker.instantiate("reentrant-inner", validated)
          })
        }
        raise NativeCompilationFailed("injected outer registration failure")
      }
    },
    fn(_store, _instance, _func_idx, _args, _request) { Returned([]) },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  linker_slot.val = Some(linker)
  try linker.instantiate("outer", validated) catch {
    NativeCompilationFailed(_) => ()
    error => fail("unexpected outer error: \{error}")
  } noraise {
    _ => fail("expected outer instantiation to fail")
  }
  debug_inspect(reentry.val, content="\"reentrant\"")
  debug_inspect(linker.get_component("reentrant-inner") is None, content="true")
  linker.close()
}

///|
test "component runtime: shared-Store reentry rolls back as one transaction" {
  let did_reenter = Ref(false)
  let nested_linker_slot : Ref[@runtime.Linker?] = Ref(None)
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(store, _module, _instance) raise @runtime_impl.ComponentRuntimeError {
      if !did_reenter.val {
        did_reenter.val = true
        let nested_linker = @runtime.Linker::with_store(store)
        nested_linker_slot.val = Some(nested_linker)
        try
          @executor.instantiate_with_linker(
            nested_linker,
            "reentrant-inner",
            @wat.parse(
              "(module (func (export \"f\") (result i32) (i32.const 7)))",
            ),
          )
        catch {
          error => raise HostCallError(error.to_string())
        } noraise {
          _ => ()
        }
      }
    },
    fn(_store, _instance, _func_idx, _args, _request) { Returned([]) },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  let failing = core_registration_then_start_trap()
  let outcome = lifecycle_outcome(() => linker.instantiate("outer", failing))
  debug_inspect(outcome, content="\"failed\"")
  guard nested_linker_slot.val is Some(nested_linker) else {
    return fail("expected engine registration callback to reenter")
  }
  debug_inspect(
    nested_linker.get_module("reentrant-inner") is None,
    content="true",
  )
  linker.close()
}

///|
/// Lifecycle regression: a closed linker refuses instantiation at entry even
/// for a component with no core sections, which previously committed an
/// instance graph into the closed linker.
test "component runtime: closed linker refuses instantiation at entry" {
  let validated = validated_wat("(component)")
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  linker.close()
  let outcome = lifecycle_outcome(() => linker.instantiate("late", validated))
  debug_inspect(outcome, content="\"cancelled\"")
  debug_inspect(linker.get_component("late") is None, content="true")
  // The import table is equally terminal: `finish_close` released it, so
  // an extern added afterwards would be retained until the linker dies.
  let add_outcome = lifecycle_outcome(() => {
    linker.add_import("late-value", Value(U32(1)))
  })
  debug_inspect(add_outcome, content="\"cancelled\"")
  debug_inspect(linker.get_import("late-value") is None, content="true")
  // The host runtime slot is terminal too: `finish_close` dropped it, and a
  // runtime installed afterwards would never be released.
  let runtime_outcome = lifecycle_outcome(() => linker.host_runtime_state())
  debug_inspect(runtime_outcome, content="\"cancelled\"")
}

///|
/// Ownership regression: closing a linker must not destroy instances it
/// merely borrowed. `finish_close` used to release the graphs of imported
/// instances recursively, so importing linker A's instance into linker B
/// and closing B emptied the instance's exports — later calls through A
/// failed with `UnknownExport`. Close now releases only the instances this
/// linker's own instantiations registered; imports are dropped by clearing
/// the import table, never by touching their state.
test "component runtime: close releases only owned instances" {
  let validated = validated_provider()
  let linker_a = @runtime_impl.ComponentLinker::ComponentLinker()
  let provider = linker_a.instantiate("provider", validated)
  let linker_b = @runtime_impl.ComponentLinker::ComponentLinker()
  linker_b.add_instance("a", provider)
  linker_b.close()
  // Linker A still owns the instance; its exports must be intact.
  debug_inspect(provider.call_exported_func("f", []), content="[U32(7)]")
  linker_a.close()
  // A's own close is the owning boundary and does release the graph.
  debug_inspect(provider.exports.length(), content="0")
}

///|
#derive(Eq)
priv struct CoreStoreAllocationBaseline {
  funcs : Int32
  func_types : Int32
  func_type_indices : Int32
  func_owners : Int32
  tables : Int32
  jit_tables : Int32
  mems : Int32
  globals : Int32
  tags : Int32
  tag_type_indices : Int32
  tag_owners : Int32
  exns : Int32
  wrapped_externs : Int32
  instances : Int32
  interpreter_heap_slots : Int32
  interpreter_heap_live : Int32
  native_heap_size : Int64
  native_heap_objects : Int32
}

///|
fn core_store_allocation_baseline(
  store : @runtime.Store,
) -> CoreStoreAllocationBaseline {
  let (native_heap_size, _, native_heap_objects, _, _) = store.get_gc_stats()
  {
    funcs: store.counts().funcs,
    func_types: store.counts().func_types,
    func_type_indices: store.counts().func_type_indices,
    func_owners: store.counts().func_owners,
    tables: store.counts().tables,
    jit_tables: store.counts().jit_tables,
    mems: store.counts().mems,
    globals: store.counts().globals,
    tags: store.counts().tags,
    tag_type_indices: store.counts().tag_type_indices,
    tag_owners: store.counts().tag_owners,
    exns: store.counts().exns,
    wrapped_externs: store.counts().wrapped_externs,
    instances: store.counts().instances,
    interpreter_heap_slots: store.counts().heap_slots,
    interpreter_heap_live: store.counts().heap_live,
    native_heap_size,
    native_heap_objects,
  }
}

///|
fn assert_escaped_gc_ref_is_not_reused(
  store : @runtime.Store,
  escaped_idx : Int32,
) -> Unit raise {
  let before_reuse = try store.struct_get(escaped_idx, 0) catch {
    UndefinedElement => "undefined element"
    error => "unexpected error: \{error}"
  } noraise {
    value => "\{value}"
  }
  let next_idx = store.alloc_struct(0, [I64(9L)])
  let after_reuse = try store.struct_get(escaped_idx, 0) catch {
    error => "unexpected error: \{error}"
  } noraise {
    value => "\{value}"
  }
  debug_inspect(
    (before_reuse, escaped_idx, next_idx, after_reuse),
    content="(\"I64(7)\", 0, 1, \"I64(7)\")",
  )
}

///|
fn assert_start_trap_preserves_escaped_gc_ref(
  store : @runtime.Store,
) -> Unit raise {
  let global = @runtime.GlobalInstance::GlobalInstance(
    { value_type: AnyRef, mutable: true, },
    Null,
  )
  let global_addr = store.alloc_global(global)
  let imports = @runtime.Imports::Imports(store)
  imports.add_global("host", "escaped", global_addr)
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $box (struct (field i64)))
      #|  (import "host" "escaped" (global $escaped (mut anyref)))
      #|  (func $start
      #|    (global.set $escaped (struct.new $box (i64.const 7)))
      #|    unreachable)
      #|  (start $start))
      #|
    ),
  )
  let linker = @runtime.Linker::with_store(store)
  let transaction = @runtime.InstantiationTransaction()
  linker.register_rollback(transaction.registrar())
  try @executor.instantiate_module_with_imports(store, module_, imports) catch {
    _ => ()
  } noraise {
    _ => fail("expected start to trap")
  }
  transaction.rollback()
  let escaped_idx = match global.get() {
    StructRef(idx) => idx
    value => return fail("expected escaped struct reference, got \{value}")
  }
  assert_escaped_gc_ref_is_not_reused(store, escaped_idx)
  linker.close()
}

///|
test "component runtime: interpreter rollback preserves escaped GC refs" {
  assert_start_trap_preserves_escaped_gc_ref(Store())
}

///|
test "component runtime: native heap rollback preserves escaped GC refs" {
  assert_start_trap_preserves_escaped_gc_ref(@runtime.Store::with_c_heap())
}

///|
fn assert_start_trap_preserves_table_escaped_gc_ref(
  store : @runtime.Store,
) -> Unit raise {
  let table = @runtime.Table::Table(AnyRef, 1, None)
  let table_addr = store.alloc_table(table)
  let imports = @runtime.Imports::Imports(store)
  imports.add_table("host", "escaped", table_addr)
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $box (struct (field i64)))
      #|  (import "host" "escaped" (table $escaped 1 anyref))
      #|  (func $start
      #|    (table.set $escaped
      #|      (i32.const 0)
      #|      (struct.new $box (i64.const 7)))
      #|    unreachable)
      #|  (start $start))
      #|
    ),
  )
  let linker = @runtime.Linker::with_store(store)
  let transaction = @runtime.InstantiationTransaction()
  linker.register_rollback(transaction.registrar())
  try @executor.instantiate_module_with_imports(store, module_, imports) catch {
    _ => ()
  } noraise {
    _ => fail("expected start to trap")
  }
  transaction.rollback()
  let escaped_idx = match table.get(0) {
    StructRef(idx) => idx
    value => return fail("expected escaped struct reference, got \{value}")
  }
  assert_escaped_gc_ref_is_not_reused(store, escaped_idx)
  linker.close()
}

///|
test "component runtime: interpreter rollback preserves table-escaped GC refs" {
  assert_start_trap_preserves_table_escaped_gc_ref(Store())
}

///|
test "component runtime: native heap rollback preserves table-escaped GC refs" {
  assert_start_trap_preserves_table_escaped_gc_ref(
    @runtime.Store::with_c_heap(),
  )
}

///|
fn core_registration_then_start_trap() -> @component_model.ValidatedComponent raise {
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (core module $ok
      #|    (table 1 funcref)
      #|    (memory 1)
      #|    (global i32 (i32.const 1))
      #|    (func (export "f") (result i32) (i32.const 1)))
      #|  (core instance $registered (instantiate $ok))
      #|  (core module $boom
      #|    (type $box (struct))
      #|    (func $start (drop (struct.new $box)) unreachable)
      #|    (start $start))
      #|  (core instance $trapped (instantiate $boom)))
      #|
    ),
  )
  let component = @component_types.parse_component(bytes)
  @component_model.validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig(false),
  )
}

///|
fn assert_failed_core_registration_returns_to_baseline(
  engine : @runtime_impl.CoreExecutionEngine,
) -> Unit raise {
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  let store = linker.get_store()
  let wasi_linker = @runtime.Linker::with_store(store)
  let wasi_ctx = @wasi.WasiContextBuilder::WasiContextBuilder()
    .args(["wasmoon", "argument"])
    .build()
  @wasi.register_wasi(wasi_linker, wasi_ctx)
  let old_instance = @executor.instantiate_with_linker(
    wasi_linker,
    "old",
    @wat.parse(
      (
        #|(module
        #|  (import "wasi_snapshot_preview1" "args_sizes_get"
        #|    (func $args_sizes_get (param i32 i32) (result i32)))
        #|  (memory (export "memory") 1)
        #|  (func (export "probe") (result i32)
        #|    (i32.store (i32.const 0) (i32.const -1))
        #|    (i32.store (i32.const 4) (i32.const -1))
        #|    (drop (call $args_sizes_get (i32.const 0) (i32.const 4)))
        #|    (i32.load (i32.const 0))))
        #|
      ),
    ),
  )
  debug_inspect(
    @executor.call_exported_func(store, old_instance, "probe", []),
    content="[I32(2)]",
  )
  let baseline = core_store_allocation_baseline(store)
  let failing = core_registration_then_start_trap()
  for name in ["first", "second"] {
    try linker.instantiate(name, failing) catch {
      _ => ()
    } noraise {
      _ => fail("expected core start to trap")
    }
    inspect(core_store_allocation_baseline(store) == baseline, content="true")
    debug_inspect(
      @executor.call_exported_func(store, old_instance, "probe", []),
      content="[I32(2)]",
    )
  }
  linker.close()
  wasi_linker.close()
}

///|
test "component runtime: interpreter rolls back core registration on start trap" {
  assert_failed_core_registration_returns_to_baseline(
    @runtime_impl.interpreter_core_execution_engine(),
  )
}

///|
test "component runtime: native JIT rolls back core registration on start trap" {
  assert_failed_core_registration_returns_to_baseline(
    @component_native.open_native_component_session(opt_level=0),
  )
}

///|
test "component runtime: engine registration errors roll back core state" {
  let rollbacks = Ref(0)
  let engine = @runtime_impl.CoreExecutionEngine(
    fn(_store, _module, _instance) raise @runtime_impl.ComponentRuntimeError {
      raise NativeCompilationFailed("injected registration failure")
    },
    fn(_store, _instance, _func_idx, _args, _request) { Returned([]) },
    register_rollback=fn(registrar) {
      registrar.on_rollback(fn() { rollbacks.val = rollbacks.val + 1 })
    },
  )
  let linker = @runtime_impl.ComponentLinker::with_core_execution_engine(engine)
  let baseline = core_store_allocation_baseline(linker.get_store())
  let failing = core_registration_then_start_trap()
  let outcome = lifecycle_outcome(() => {
    linker.instantiate("engine-error", failing)
  })
  debug_inspect(outcome, content="\"failed\"")
  inspect(
    core_store_allocation_baseline(linker.get_store()) == baseline,
    content="true",
  )
  debug_inspect(rollbacks.val, content="1")
  linker.close()
}

///|
/// Lifecycle regression: an instantiation that fails on an open linker must
/// not corrupt anything it had resolved. The abort path releases only the
/// frame's own build state — breaking its `alias outer` cycles — while the
/// imported instance and the linker itself stay fully usable.
test "component runtime: failed instantiation leaves open linker intact" {
  let inner_validated = validated_provider()
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  let provider = linker.instantiate("provider", inner_validated)
  linker.add_instance("a", provider)
  // The importing component processes a nested component definition (which
  // creates the `alias outer` cycle the abort path must break) before a core
  // module whose start function traps at runtime.
  let failing_bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (import "a" (instance $a (export "f" (func (result u32)))))
      #|  (component $inner
      #|    (core module $m (func (export "g") (result i32) (i32.const 1)))
      #|    (core instance $i (instantiate $m))
      #|    (func (export "g") (result u32) (canon lift (core func $i "g"))))
      #|  (instance $one (instantiate $inner))
      #|  (core module $boom (func $s unreachable) (start $s))
      #|  (core instance $cb (instantiate $boom)))
      #|
    ),
  )
  let failing = @component_types.parse_component(failing_bytes)
  let failing_validated = @component_model.validate_component_for_instantiation_with_config(
    failing,
    ComponentValidationConfig(false),
  )
  // Route root instantiations through a shared host runtime so the frame
  // resource tables of the failing attempts land in one observable map.
  let runtime = linker.host_runtime_state()
  let tables_before = runtime.async_state().resource_tables.length()
  let core_before = core_store_allocation_baseline(linker.get_store())
  let outcome = lifecycle_outcome(() => {
    linker.instantiate("failing", failing_validated)
  })
  debug_inspect(outcome, content="\"failed\"")
  debug_inspect(linker.get_component("failing") is None, content="true")
  // Registration is transactional: the nested component instance that
  // completed before the trap is rolled back with the root, not left
  // observable in the linker.
  debug_inspect(
    linker.get_component("failing::component0") is None,
    content="true",
  )
  inspect(
    core_store_allocation_baseline(linker.get_store()) == core_before,
    content="true",
  )
  // A second failure must not accumulate resource tables in the shared
  // async state: every aborted frame withdraws its table.
  lifecycle_outcome(() => linker.instantiate("failing-again", failing_validated))
  |> ignore
  inspect(
    core_store_allocation_baseline(linker.get_store()) == core_before,
    content="true",
  )
  debug_inspect(
    runtime.async_state().resource_tables.length() == tables_before,
    content="true",
  )
  // The imported instance the failed frame had resolved is untouched.
  debug_inspect(provider.call_exported_func("f", []), content="[U32(7)]")
  // The linker remains fully usable for later instantiations.
  let again = linker.instantiate("again", inner_validated)
  debug_inspect(again.call_exported_func("f", []), content="[U32(7)]")
  linker.close()
}

///|
/// Regression test for the ISS-357 boundary gaps: a component import enters
/// the linker only as validation evidence. The signature change is the
/// guarantee (a raw component no longer type-checks), and the registered
/// import holds the evidence snapshot, which "evidence survives raw component
/// mutation" above proves is unreachable from the caller's raw reference.
test "component runtime: component import registration requires evidence" {
  let inner_validated = validated_provider()
  let linker = @runtime_impl.ComponentLinker::ComponentLinker()
  linker.add_component("inner", inner_validated)
  debug_inspect(
    linker.get_import("inner") is Some(Component(_)),
    content="true",
  )
  linker.close()
}

///|
test "Core engine entry rejects foreign Store instances and native session reuse" {
  let module_ = @wat.parse("(module (func (export \"f\")))")
  let (a, ai) = @executor.instantiate_module(module_)
  defer a.close()
  let (b, bi) = @executor.instantiate_module(module_)
  defer b.close()
  let request = @runtime_impl.CoreExecutionRequest::CoreExecutionRequest(
    RunToCompletion,
    PreferNative,
    RunToReturn,
  )
  for
    engine in [
      @runtime_impl.interpreter_core_execution_engine(),
      @component_native.open_native_component_session(opt_level=0),
    ] {
    defer engine.close()
    let foreign = try {
      engine.invoke(b, ai, 0, [], request) |> ignore
      false
    } catch {
      CoreModuleInstantiateError(message) =>
        message == "instance belongs to another store"
      _ => false
    }
    assert_true(foreign)
  }
  let native = @component_native.open_native_component_session(opt_level=0)
  defer native.close()
  native.register_instance(a, module_, ai)
  native.register_instance(a, module_, ai)
  native.invoke(a, ai, 0, [], request) |> ignore
  let other = try {
    native.register_instance(b, module_, bi)
    false
  } catch {
    CoreModuleInstantiateError(message) =>
      message == "instance belongs to another store"
    _ => false
  }
  assert_true(other)
  native.close()
  let closed = try {
    native.invoke(a, ai, 0, [], request) |> ignore
    false
  } catch {
    CoreModuleInstantiateError(message) => message == "store is closed"
    _ => false
  }
  assert_true(closed)
}

///|
fn assert_gc_canon_17_params_and_heap_values(
  make_engine : () -> @runtime_impl.CoreExecutionEngine,
) -> Unit raise {
  let validated_17 = validated_wat(
    (
      #|(component
      #|  (core module $m
      #|    (func (export "last17")
      #|      (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
      #|      (result i32)
      #|      local.get 16))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "f")
      #|    (param "a0" u32) (param "a1" u32) (param "a2" u32) (param "a3" u32)
      #|    (param "a4" u32) (param "a5" u32) (param "a6" u32) (param "a7" u32)
      #|    (param "a8" u32) (param "a9" u32) (param "a10" u32) (param "a11" u32)
      #|    (param "a12" u32) (param "a13" u32) (param "a14" u32) (param "a15" u32)
      #|    (param "a16" u32)
      #|    (result u32)
      #|    (canon lift (core func $i "last17") gc)))
    ),
  )
  let args_17 : Array[@runtime_impl.ComponentValue] = [
    for i in 0..<17 => U32(i)
  ]
  let engine1 = make_engine()
  let linker1 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine1,
  )
  let inst1 = linker1.instantiate("gc_lift_17", validated_17)
  debug_inspect(inst1.call_exported_func("f", args_17), content="[U32(16)]")
  linker1.close()
  engine1.close()

  // End-to-end GC `canon lower ... gc (core-type $ct)` + `canon lift ... gc`
  // roundtrip across two components with 17 u32 parameters and no memory.
  let validated_composed_17 = validated_wat(
    (
      #|(component
      #|  (component $callee
      #|    (core module $m
      #|      (func (export "sum17")
      #|        (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
      #|        (result i32)
      #|        (i32.add (local.get 0) (local.get 16))))
      #|    (core instance $i (instantiate $m))
      #|    (func (export "sum")
      #|      (param "a0" u32) (param "a1" u32) (param "a2" u32) (param "a3" u32)
      #|      (param "a4" u32) (param "a5" u32) (param "a6" u32) (param "a7" u32)
      #|      (param "a8" u32) (param "a9" u32) (param "a10" u32) (param "a11" u32)
      #|      (param "a12" u32) (param "a13" u32) (param "a14" u32) (param "a15" u32)
      #|      (param "a16" u32)
      #|      (result u32)
      #|      (canon lift (core func $i "sum17") gc)))
      #|  (instance $c (instantiate $callee))
      #|  (alias export $c "sum" (func $sum))
      #|  (core type $ct (func
      #|    (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
      #|    (result i32)))
      #|  (core func $lowered (canon lower (func $sum) gc (core-type $ct)))
      #|  (core module $caller
      #|    (import "env" "sum" (func $sum
      #|      (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
      #|      (result i32)))
      #|    (func (export "call")
      #|      (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
      #|      (result i32)
      #|      (call $sum
      #|        (local.get 0) (local.get 1) (local.get 2) (local.get 3)
      #|        (local.get 4) (local.get 5) (local.get 6) (local.get 7)
      #|        (local.get 8) (local.get 9) (local.get 10) (local.get 11)
      #|        (local.get 12) (local.get 13) (local.get 14) (local.get 15)
      #|        (local.get 16))))
      #|  (core instance $env (export "sum" (func $lowered)))
      #|  (core instance $ci (instantiate $caller (with "env" (instance $env))))
      #|  (func (export "run")
      #|    (param "a0" u32) (param "a1" u32) (param "a2" u32) (param "a3" u32)
      #|    (param "a4" u32) (param "a5" u32) (param "a6" u32) (param "a7" u32)
      #|    (param "a8" u32) (param "a9" u32) (param "a10" u32) (param "a11" u32)
      #|    (param "a12" u32) (param "a13" u32) (param "a14" u32) (param "a15" u32)
      #|    (param "a16" u32)
      #|    (result u32)
      #|    (canon lift (core func $ci "call") gc)))
    ),
  )
  let args_shifted : Array[@runtime_impl.ComponentValue] = [
    for i in 0..<17 => U32(i + 10)
  ]
  let engine2 = make_engine()
  let linker2 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine2,
  )
  let inst2 = linker2.instantiate("gc_lower_lift_17", validated_composed_17)
  debug_inspect(
    inst2.call_exported_func("run", args_shifted),
    content="[U32(36)]",
  )
  linker2.close()
  engine2.close()

  // End-to-end GC string + packed record roundtrip without linear memory.
  let validated_gc_heap = validated_wat(
    (
      #|(component
      #|  (type $item0 (record (field "tag" u8) (field "label" string)))
      #|  (core module $m
      #|    (type $str (array (mut i8)))
      #|    (type $item (struct (field i8) (field (ref $str))))
      #|    (func (export "bump") (param (ref $item)) (result (ref $item))
      #|      (struct.new $item
      #|        (i32.add (struct.get_u $item 0 (local.get 0)) (i32.const 1))
      #|        (struct.get $item 1 (local.get 0)))))
      #|  (core instance $i (instantiate $m))
      #|  (export $item "item" (type $item0))
      #|  (func (export "bump") (param "x" $item) (result $item)
      #|    (canon lift (core func $i "bump") gc)))
    ),
  )
  let engine3 = make_engine()
  let linker3 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine3,
  )
  let inst3 = linker3.instantiate("gc_heap", validated_gc_heap)
  debug_inspect(
    inst3.call_exported_func("bump", [Tuple([U8(41), String("gc-ok")])]),
    content="[([U8(42), String(\"gc-ok\")])]",
  )
  linker3.close()
  engine3.close()

  // End-to-end GC string + list<u16> `canon lower ... gc (core-type $ct)`
  // across composed components without linear memory.
  let validated_gc_lower_heap = validated_wat(
    (
      #|(component
      #|  (component $callee
      #|    (type $u16s (list u16))
      #|    (core module $m
      #|      (type $str (array i8))
      #|      (type $nums (array i16))
      #|      (func (export "measure") (param (ref $str) (ref $nums)) (result i32)
      #|        (i32.add
      #|          (array.len (local.get 0))
      #|          (array.get_u $nums (local.get 1) (i32.const 0)))))
      #|    (core instance $i (instantiate $m))
      #|    (func (export "measure") (param "s" string) (param "xs" $u16s) (result u32)
      #|      (canon lift (core func $i "measure") gc)))
      #|  (instance $c (instantiate $callee))
      #|  (alias export $c "measure" (func $measure))
      #|  (core type $str (array i8))
      #|  (core type $nums (array i16))
      #|  (core type $ft (func (param (ref $str) (ref $nums)) (result i32)))
      #|  (core func $lowered (canon lower (func $measure) gc (core-type $ft)))
      #|  (core module $caller
      #|    (type $dummy (func))
      #|    (type $str (array i8))
      #|    (type $nums (array i16))
      #|    (import "env" "measure" (func $measure (param (ref $str) (ref $nums)) (result i32)))
      #|    (func (export "call") (param (ref $str) (ref $nums)) (result i32)
      #|      (call $measure (local.get 0) (local.get 1))))
      #|  (core instance $env (export "measure" (func $lowered)))
      #|  (core instance $ci (instantiate $caller (with "env" (instance $env))))
      #|  (type $u16s (list u16))
      #|  (func (export "run") (param "s" string) (param "xs" $u16s) (result u32)
      #|    (canon lift (core func $ci "call") gc)))
    ),
  )
  let engine4 = make_engine()
  let linker4 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine4,
  )
  let inst4 = linker4.instantiate("gc_lower_heap", validated_gc_lower_heap)
  debug_inspect(
    inst4.call_exported_func("run", [String("hello"), List([U16(100)])]),
    content="[U32(105)]",
  )
  linker4.close()
  engine4.close()
}

///|
test "component runtime: interpreter executes GC canonical ABI lifts and lowers without linear memory" {
  assert_gc_canon_17_params_and_heap_values(() => {
    @runtime_impl.interpreter_core_execution_engine()
  })
}

///|
test "component runtime: native JIT executes GC canonical ABI lifts and lowers without linear memory" {
  assert_gc_canon_17_params_and_heap_values(() => {
    @component_native.open_native_component_session(opt_level=0)
  })
}

///|
fn assert_gc_adversarial_regressions(
  make_engine : () -> @runtime_impl.CoreExecutionEngine,
) -> Unit raise {
  // 1. Packed GC `i8` fields/arrays mask writes to 8 bits on both interpreter
  //    and native JIT: `256` stored in `(field i8)` / `(array i8)` reads back
  //    as `0` (`Bool(false)`), while scalar `i32` `256` lifts as `Bool(true)`.
  let validated_packed_bool = validated_wat(
    (
      #|(component
      #|  (type $flag_rec0 (record (field "flag" bool)))
      #|  (type $bools (list bool))
      #|  (core module $m
      #|    (type $rec (struct (field i8)))
      #|    (type $arr (array i8))
      #|    (func (export "mk_rec") (result (ref $rec))
      #|      (struct.new $rec (i32.const 256)))
      #|    (func (export "mk_list") (result (ref $arr))
      #|      (array.new_fixed $arr 2 (i32.const 256) (i32.const 257)))
      #|    (func (export "mk_scalar") (result i32)
      #|      (i32.const 256)))
      #|  (core instance $i (instantiate $m))
      #|  (export $flag_rec "flag-rec" (type $flag_rec0))
      #|  (func (export "get-rec") (result $flag_rec)
      #|    (canon lift (core func $i "mk_rec") gc))
      #|  (func (export "get-list") (result $bools)
      #|    (canon lift (core func $i "mk_list") gc))
      #|  (func (export "get-scalar") (result bool)
      #|    (canon lift (core func $i "mk_scalar") gc)))
    ),
  )
  let engine1 = make_engine()
  let linker1 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine1,
  )
  let inst1 = linker1.instantiate("packed_bool", validated_packed_bool)
  debug_inspect(
    inst1.call_exported_func("get-rec", []),
    content="[([Bool(false)])]",
  )
  debug_inspect(
    inst1.call_exported_func("get-list", []),
    content="[List([Bool(false), Bool(true)])]",
  )
  debug_inspect(
    inst1.call_exported_func("get-scalar", []),
    content="[Bool(true)]",
  )
  linker1.close()
  engine1.close()

  // 2. GC `string-encoding=utf16` (`(array i16)`) lift & lower round-trip
  //    with non-BMP surrogate pairs, plus lone-surrogate trap verification.
  let validated_utf16 = validated_wat(
    (
      #|(component
      #|  (component $callee
      #|    (core module $m
      #|      (type $s16 (array (mut i16)))
      #|      (func (export "echo") (param (ref $s16)) (result (ref $s16))
      #|        (local.get 0))
      #|      (func (export "bad") (result (ref $s16))
      #|        (array.new_fixed $s16 1 (i32.const 0xD800))))
      #|    (core instance $i (instantiate $m))
      #|    (func (export "echo") (param "s" string) (result string)
      #|      (canon lift (core func $i "echo") gc string-encoding=utf16))
      #|    (func (export "bad") (result string)
      #|      (canon lift (core func $i "bad") gc string-encoding=utf16)))
      #|  (instance $c (instantiate $callee))
      #|  (alias export $c "echo" (func $echo))
      #|  (alias export $c "bad" (func $bad))
      #|  (core type $s16 (array i16))
      #|  (core type $ft (func (param (ref $s16)) (result (ref $s16))))
      #|  (core func $lowered_echo
      #|    (canon lower (func $echo) gc string-encoding=utf16 (core-type $ft)))
      #|  (core module $caller
      #|    (type $s16 (array i16))
      #|    (import "env" "echo" (func $echo (param (ref $s16)) (result (ref $s16))))
      #|    (func (export "run") (param (ref $s16)) (result (ref $s16))
      #|      (call $echo (local.get 0))))
      #|  (core instance $env (export "echo" (func $lowered_echo)))
      #|  (core instance $ci (instantiate $caller (with "env" (instance $env))))
      #|  (func (export "run") (param "s" string) (result string)
      #|    (canon lift (core func $ci "run") gc string-encoding=utf16))
      #|  (export "bad" (func $bad)))
    ),
  )
  let engine2 = make_engine()
  let linker2 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine2,
  )
  let inst2 = linker2.instantiate("gc_utf16", validated_utf16)
  debug_inspect(
    inst2.call_exported_func("run", [String("Hi 😀!")]),
    content="[String(\"Hi 😀!\")]",
  )
  let trapped_bad_utf16 = try {
    ignore(inst2.call_exported_func("bad", []))
    false
  } catch {
    _ => true
  }
  assert_true(trapped_bad_utf16)
  linker2.close()
  engine2.close()

  // 3. GC `borrow<R>` with negative guest `rep` (`-7`) across a GC middle
  //    component (`externref` handles): verifies positive handle isolation
  //    (no collision with negative `Store.wrapped_externs` keys), cleanup on
  //    return, and trapping if `own<R>` is consumed while borrowed.
  let validated_gc_borrow = validated_wat(
    (
      #|(component
      #|  (component $def
      #|    (type $r0 (resource (rep i32)))
      #|    (export $r "r" (type $r0))
      #|    (core func $new (canon resource.new $r0))
      #|    (core func $rep (canon resource.rep $r0))
      #|    (core func $drop (canon resource.drop $r0))
      #|    (core module $m
      #|      (import "c" "new" (func $new (param i32) (result i32)))
      #|      (import "c" "rep" (func $rep (param i32) (result i32)))
      #|      (import "c" "drop" (func $drop (param i32)))
      #|      (func (export "make") (result i32)
      #|        (call $new (i32.const -7)))
      #|      (func (export "peek") (param i32) (result i32)
      #|        (local.get 0))
      #|      (func (export "consume") (param i32) (result i32)
      #|        (local $v i32)
      #|        (local.set $v (call $rep (local.get 0)))
      #|        (call $drop (local.get 0))
      #|        (local.get $v)))
      #|    (core instance $ci (export "new" (func $new)) (export "rep" (func $rep)) (export "drop" (func $drop)))
      #|    (core instance $mi (instantiate $m (with "c" (instance $ci))))
      #|    (type $own_r (own $r))
      #|    (type $bor_r (borrow $r))
      #|    (func (export "make") (result $own_r) (canon lift (core func $mi "make")))
      #|    (func (export "peek") (param "h" $bor_r) (result s32) (canon lift (core func $mi "peek")))
      #|    (func (export "consume") (param "h" $own_r) (result s32) (canon lift (core func $mi "consume"))))
      #|  (instance $d (instantiate $def))
      #|  (alias export $d "r" (type $r))
      #|  (alias export $d "make" (func $make))
      #|  (alias export $d "peek" (func $peek))
      #|  (alias export $d "consume" (func $consume))
      #|  (core type $ft_make (func (result externref)))
      #|  (core type $ft_peek (func (param externref) (result i32)))
      #|  (core type $ft_consume (func (param externref) (result i32)))
      #|  (core func $mk_gc (canon lower (func $make) gc (core-type $ft_make)))
      #|  (core func $pk_gc (canon lower (func $peek) gc (core-type $ft_peek)))
      #|  (core func $cs_gc (canon lower (func $consume) gc (core-type $ft_consume)))
      #|  (core module $gc_user
      #|    (import "env" "make" (func $make (result externref)))
      #|    (import "env" "peek" (func $peek (param externref) (result i32)))
      #|    (import "env" "consume" (func $consume (param externref) (result i32)))
      #|    (global $stash (mut externref) (ref.null noextern))
      #|    (func (export "roundtrip") (result i32)
      #|      (local $h externref)
      #|      (local $p i32)
      #|      (local.set $h (call $make))
      #|      (local.set $p (call $peek (local.get $h)))
      #|      (i32.add (local.get $p) (call $consume (local.get $h))))
      #|    (func (export "prep_steal") (result externref)
      #|      (local $h externref)
      #|      (local.set $h (call $make))
      #|      (global.set $stash (local.get $h))
      #|      (local.get $h))
      #|    (func (export "steal_while_borrowed") (param externref) (result i32)
      #|      (call $consume (global.get $stash))))
      #|  (core instance $env
      #|    (export "make" (func $mk_gc))
      #|    (export "peek" (func $pk_gc))
      #|    (export "consume" (func $cs_gc)))
      #|  (core instance $gu (instantiate $gc_user (with "env" (instance $env))))
      #|  (type $bor_r (borrow $r))
      #|  (func $steal_lifted (param "b" $bor_r) (result s32)
      #|    (canon lift (core func $gu "steal_while_borrowed") gc))
      #|  (core func $steal_lowered (canon lower (func $steal_lifted) gc (core-type $ft_peek)))
      #|  (alias core export $gu "prep_steal" (core func $prep_fn))
      #|  (core module $stealer
      #|    (import "u" "prep" (func $prep (result externref)))
      #|    (import "u" "steal" (func $steal (param externref) (result i32)))
      #|    (func (export "bad") (result i32)
      #|      (call $steal (call $prep))))
      #|  (core instance $su (export "prep" (func $prep_fn)) (export "steal" (func $steal_lowered)))
      #|  (core instance $si (instantiate $stealer (with "u" (instance $su))))
      #|  (func (export "roundtrip") (result s32)
      #|    (canon lift (core func $gu "roundtrip") gc))
      #|  (func (export "bad") (result s32)
      #|    (canon lift (core func $si "bad") gc)))
    ),
  )
  let engine3 = make_engine()
  let linker3 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine3,
  )
  let inst3 = linker3.instantiate("gc_borrow_neg_rep", validated_gc_borrow)
  debug_inspect(inst3.call_exported_func("roundtrip", []), content="[S32(-14)]")
  let trapped_steal = try {
    ignore(inst3.call_exported_func("bad", []))
    false
  } catch {
    _ => true
  }
  assert_true(trapped_steal)
  linker3.close()
  engine3.close()

  // 4. Multi-type `(core rec ...)` outer-aliased into a child component for
  //    `canon lower ... gc (core-type $cf_in)` preserves rec-group structure at
  //    runtime instantiation.
  let validated_outer_rec = validated_wat(
    (
      #|(component
      #|  (core rec
      #|    (type $rec_struct (struct (field i32)))
      #|    (type $cf (func (param (ref $rec_struct)) (result i32))))
      #|  (type $r0 (record (field "x" u32)))
      #|  (export $r "r" (type $r0))
      #|  (component $callee
      #|    (import "r" (type $ri (eq $r)))
      #|    (core module $m
      #|      (rec
      #|        (type $rec_struct (struct (field i32)))
      #|        (type $cf (func (param (ref $rec_struct)) (result i32))))
      #|      (func (export "get_x") (type $cf) (param (ref $rec_struct)) (result i32)
      #|        (struct.get $rec_struct 0 (local.get 0))))
      #|    (core instance $mi (instantiate $m))
      #|    (func (export "get-x") (param "v" $ri) (result u32)
      #|      (canon lift (core func $mi "get_x") gc)))
      #|  (instance $c (instantiate $callee (with "r" (type $r))))
      #|  (alias export $c "get-x" (func $get_x))
      #|  (component $caller_comp
      #|    (alias outer 1 $r (type $r_in))
      #|    (import "r" (type $r_imp (eq $r_in)))
      #|    (alias outer 1 $cf (core type $cf_in))
      #|    (import "get-x" (func $gx (param "v" $r_imp) (result u32)))
      #|    (core func $lowered (canon lower (func $gx) gc (core-type $cf_in)))
      #|    (core module $cm
      #|      (rec
      #|        (type $rec_struct (struct (field i32)))
      #|        (type $cf (func (param (ref $rec_struct)) (result i32))))
      #|      (import "env" "gx" (func $gx (type $cf)))
      #|      (func (export "run") (param i32) (result i32)
      #|        (call $gx (struct.new $rec_struct (local.get 0)))))
      #|    (core instance $env (export "gx" (func $lowered)))
      #|    (core instance $ci (instantiate $cm (with "env" (instance $env))))
      #|    (func (export "run") (param "n" u32) (result u32)
      #|      (canon lift (core func $ci "run") gc)))
      #|  (instance $cc (instantiate $caller_comp (with "r" (type $r)) (with "get-x" (func $get_x))))
      #|  (alias export $cc "run" (func $run))
      #|  (export "run" (func $run)))
    ),
  )
  let engine4 = make_engine()
  let linker4 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine4,
  )
  let inst4 = linker4.instantiate("gc_outer_rec", validated_outer_rec)
  debug_inspect(inst4.call_exported_func("run", [U32(99)]), content="[U32(99)]")
  linker4.close()
  engine4.close()

  // 5. GC `option`, `result`, and `variant` parameter & result conversions:
  //    (a) Minimal final `(struct)` base when the core function ignores its
  //        `option<u32>` argument and returns `7`.
  let validated_opt_ignore = validated_wat(
    (
      #|(component
      #|  (type $opt (option u32))
      #|  (core module $m
      #|    (type $opt_s (struct))
      #|    (func (export "ignore_opt") (param (ref $opt_s)) (result i32)
      #|      (i32.const 7)))
      #|  (core instance $mi (instantiate $m))
      #|  (func (export "ignore-opt") (param "x" $opt) (result u32)
      #|    (canon lift (core func $mi "ignore_opt") gc)))
    ),
  )
  let engine5 = make_engine()
  let linker5 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine5,
  )
  let inst5 = linker5.instantiate("gc_opt_ignore", validated_opt_ignore)
  debug_inspect(
    inst5.call_exported_func("ignore-opt", [Variant(0, None)]),
    content="[U32(7)]",
  )
  debug_inspect(
    inst5.call_exported_func("ignore-opt", [Variant(1, Some(U32(42)))]),
    content="[U32(7)]",
  )
  linker5.close()
  engine5.close()

  //    (b) End-to-end parameter and result conversion for `option<u32>`,
  //        `result<string, u8>`, and a 3-case `variant` (with two identically
  //        shaped `u32` cases discriminated by rec-group order) across both
  //        `canon lift ... gc` and `canon lower ... gc (core-type ...)`, plus
  //        trap verification when returning an unspecialized base `(struct)`.
  let validated_gc_sums = validated_wat(
    (
      #|(component
      #|  (type $var0 (variant (case "empty") (case "first" u32) (case "second" u32)))
      #|  (export $var "var" (type $var0))
      #|  (component $callee
      #|    (alias outer 1 $var (type $v_outer))
      #|    (import "var" (type $var (eq $v_outer)))
      #|    (type $opt (option u32))
      #|    (type $res (result string (error u8)))
      #|    (core module $m
      #|      (type $str (array i8))
      #|      (type $opt_base (sub (struct)))
      #|      (rec
      #|        (type $opt_none (sub final $opt_base (struct)))
      #|        (type $opt_some (sub final $opt_base (struct (field i32)))))
      #|      (type $res_base (sub (struct)))
      #|      (rec
      #|        (type $res_ok (sub final $res_base (struct (field (ref $str)))))
      #|        (type $res_err (sub final $res_base (struct (field i8)))))
      #|      (type $var_base (sub (struct)))
      #|      (rec
      #|        (type $var_empty (sub final $var_base (struct)))
      #|        (type $var_first (sub final $var_base (struct (field i32))))
      #|        (type $var_second (sub final $var_base (struct (field i32)))))
      #|      (func (export "step_opt") (param (ref $opt_base)) (result (ref $opt_base))
      #|        (local $n i32)
      #|        (if (result (ref $opt_base)) (ref.test (ref $opt_some) (local.get 0))
      #|          (then
      #|            (local.set $n (struct.get $opt_some 0 (ref.cast (ref $opt_some) (local.get 0))))
      #|            (if (result (ref $opt_base)) (i32.eqz (local.get $n))
      #|              (then (struct.new $opt_none))
      #|              (else (struct.new $opt_some (i32.add (local.get $n) (i32.const 10))))))
      #|          (else (struct.new $opt_some (i32.const 10)))))
      #|      (func (export "step_res") (param (ref $res_base)) (result (ref $res_base))
      #|        (local $s (ref $str))
      #|        (if (result (ref $res_base)) (ref.test (ref $res_ok) (local.get 0))
      #|          (then
      #|            (local.set $s (struct.get $res_ok 0 (ref.cast (ref $res_ok) (local.get 0))))
      #|            (if (result (ref $res_base)) (i32.eqz (array.len (local.get $s)))
      #|              (then (struct.new $res_err (i32.const 9)))
      #|              (else (struct.new $res_ok (local.get $s)))))
      #|          (else
      #|            (struct.new $res_err
      #|              (i32.add
      #|                (struct.get_u $res_err 0 (ref.cast (ref $res_err) (local.get 0)))
      #|                (i32.const 1))))))
      #|      (func (export "step_var") (param (ref $var_base)) (result (ref $var_base))
      #|        (if (result (ref $var_base)) (ref.test (ref $var_first) (local.get 0))
      #|          (then
      #|            (struct.new $var_second
      #|              (i32.add
      #|                (struct.get $var_first 0 (ref.cast (ref $var_first) (local.get 0)))
      #|                (i32.const 100))))
      #|          (else
      #|            (if (result (ref $var_base)) (ref.test (ref $var_second) (local.get 0))
      #|              (then (struct.new $var_empty))
      #|              (else (struct.new $var_first (i32.const 5)))))))
      #|      (func (export "bad_opt") (result (ref $opt_base))
      #|        (struct.new $opt_base)))
      #|    (core instance $mi (instantiate $m))
      #|    (func (export "step-opt") (param "x" $opt) (result $opt)
      #|      (canon lift (core func $mi "step_opt") gc))
      #|    (func (export "step-res") (param "x" $res) (result $res)
      #|      (canon lift (core func $mi "step_res") gc))
      #|    (func (export "step-var") (param "x" $var) (result $var)
      #|      (canon lift (core func $mi "step_var") gc))
      #|    (func (export "bad-opt") (result $opt)
      #|      (canon lift (core func $mi "bad_opt") gc)))
      #|  (instance $c (instantiate $callee (with "var" (type $var))))
      #|  (alias export $c "step-opt" (func $step_opt))
      #|  (alias export $c "step-res" (func $step_res))
      #|  (alias export $c "step-var" (func $step_var))
      #|  (alias export $c "bad-opt" (func $bad_opt))
      #|  (core type $opt_b (sub (struct)))
      #|  (core type $res_b (sub (struct)))
      #|  (core type $var_b (sub (struct)))
      #|  (core type $ft_opt (func (param (ref $opt_b)) (result (ref $opt_b))))
      #|  (core type $ft_res (func (param (ref $res_b)) (result (ref $res_b))))
      #|  (core type $ft_var (func (param (ref $var_b)) (result (ref $var_b))))
      #|  (core func $low_opt (canon lower (func $step_opt) gc (core-type $ft_opt)))
      #|  (core func $low_res (canon lower (func $step_res) gc (core-type $ft_res)))
      #|  (core func $low_var (canon lower (func $step_var) gc (core-type $ft_var)))
      #|  (core module $caller
      #|    (type $str (array i8))
      #|    (type $opt_b (sub (struct)))
      #|    (rec
      #|      (type $opt_none (sub final $opt_b (struct)))
      #|      (type $opt_some (sub final $opt_b (struct (field i32)))))
      #|    (type $res_b (sub (struct)))
      #|    (rec
      #|      (type $res_ok (sub final $res_b (struct (field (ref $str)))))
      #|      (type $res_err (sub final $res_b (struct (field i8)))))
      #|    (type $var_b (sub (struct)))
      #|    (rec
      #|      (type $var_empty (sub final $var_b (struct)))
      #|      (type $var_first (sub final $var_b (struct (field i32))))
      #|      (type $var_second (sub final $var_b (struct (field i32)))))
      #|    (import "env" "opt" (func $opt (param (ref $opt_b)) (result (ref $opt_b))))
      #|    (import "env" "res" (func $res (param (ref $res_b)) (result (ref $res_b))))
      #|    (import "env" "var" (func $var (param (ref $var_b)) (result (ref $var_b))))
      #|    (func (export "call_opt") (param (ref $opt_b)) (result (ref $opt_b))
      #|      (call $opt (local.get 0)))
      #|    (func (export "call_res") (param (ref $res_b)) (result (ref $res_b))
      #|      (call $res (local.get 0)))
      #|    (func (export "call_var") (param (ref $var_b)) (result (ref $var_b))
      #|      (call $var (local.get 0))))
      #|  (core instance $env
      #|    (export "opt" (func $low_opt))
      #|    (export "res" (func $low_res))
      #|    (export "var" (func $low_var)))
      #|  (core instance $ci (instantiate $caller (with "env" (instance $env))))
      #|  (type $opt (option u32))
      #|  (type $res (result string (error u8)))
      #|  (func (export "run-opt") (param "x" $opt) (result $opt)
      #|    (canon lift (core func $ci "call_opt") gc))
      #|  (func (export "run-res") (param "x" $res) (result $res)
      #|    (canon lift (core func $ci "call_res") gc))
      #|  (func (export "run-var") (param "x" $var) (result $var)
      #|    (canon lift (core func $ci "call_var") gc))
      #|  (export "bad-opt" (func $bad_opt)))
    ),
  )
  let engine6 = make_engine()
  let linker6 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine6,
  )
  let inst6 = linker6.instantiate("gc_sums", validated_gc_sums)
  debug_inspect(
    inst6.call_exported_func("run-opt", [Variant(0, None)]),
    content="[Variant(1, Some(U32(10)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-opt", [Variant(1, Some(U32(32)))]),
    content="[Variant(1, Some(U32(42)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-opt", [Variant(1, Some(U32(0)))]),
    content="[Variant(0, None)]",
  )
  debug_inspect(
    inst6.call_exported_func("run-res", [Variant(0, Some(String("ok!")))]),
    content="[Variant(0, Some(String(\"ok!\")))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-res", [Variant(0, Some(String("")))]),
    content="[Variant(1, Some(U8(9)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-res", [Variant(1, Some(U8(9)))]),
    content="[Variant(1, Some(U8(10)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-var", [Variant(0, None)]),
    content="[Variant(1, Some(U32(5)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-var", [Variant(1, Some(U32(5)))]),
    content="[Variant(2, Some(U32(105)))]",
  )
  debug_inspect(
    inst6.call_exported_func("run-var", [Variant(2, Some(U32(105)))]),
    content="[Variant(0, None)]",
  )
  let trapped_bad_base = try {
    ignore(inst6.call_exported_func("bad-opt", []))
    false
  } catch {
    _ => true
  }
  assert_true(trapped_bad_base)
  linker6.close()
  engine6.close()

  // 5(c). Nested GC sums (`option<result<u32, u8>>`) with non-final case structs
  // and mutable fields, plus multiple `(sub (struct))` bases in one module.
  let validated_gc_nested_sums = validated_wat(
    (
      #|(component
      #|  (type $inner_res (result u32 (error u8)))
      #|  (type $outer_opt (option $inner_res))
      #|  (core module $m
      #|    (type $decoy_base (sub (struct)))
      #|    (rec
      #|      (type $decoy_none (sub $decoy_base (struct)))
      #|      (type $decoy_some (sub $decoy_base (struct (field i32)))))
      #|    (type $res_base (sub (struct)))
      #|    (rec
      #|      (type $res_ok (sub $res_base (struct (field (mut i32)))))
      #|      (type $res_err (sub $res_base (struct (field (mut i8))))))
      #|    (type $opt_base (sub (struct)))
      #|    (rec
      #|      (type $opt_none (sub $opt_base (struct)))
      #|      (type $opt_some (sub $opt_base (struct (field (mut (ref $res_base)))))))
      #|    (func (export "flip") (param (ref $opt_base)) (result (ref $opt_base))
      #|      (local $r (ref $res_base))
      #|      (if (result (ref $opt_base)) (ref.test (ref $opt_some) (local.get 0))
      #|        (then
      #|          (local.set $r (struct.get $opt_some 0 (ref.cast (ref $opt_some) (local.get 0))))
      #|          (if (result (ref $opt_base)) (ref.test (ref $res_ok) (local.get $r))
      #|            (then
      #|              (struct.new $opt_some
      #|                (struct.new $res_err
      #|                  (struct.get $res_ok 0 (ref.cast (ref $res_ok) (local.get $r))))))
      #|            (else
      #|              (struct.new $opt_some
      #|                (struct.new $res_ok
      #|                  (struct.get_u $res_err 0 (ref.cast (ref $res_err) (local.get $r))))))))
      #|        (else
      #|          (struct.new $opt_some (struct.new $res_ok (i32.const 99)))))))
      #|  (core instance $mi (instantiate $m))
      #|  (func (export "flip") (param "x" $outer_opt) (result $outer_opt)
      #|    (canon lift (core func $mi "flip") gc)))
    ),
  )
  let engine7 = make_engine()
  let linker7 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine7,
  )
  let inst7 = linker7.instantiate("gc_nested_sums", validated_gc_nested_sums)
  debug_inspect(
    inst7.call_exported_func("flip", [Variant(0, None)]),
    content="[Variant(1, Some(Variant(0, Some(U32(99)))))]",
  )
  debug_inspect(
    inst7.call_exported_func("flip", [
      Variant(1, Some(Variant(0, Some(U32(7))))),
    ]),
    content="[Variant(1, Some(Variant(1, Some(U8(7)))))]",
  )
  debug_inspect(
    inst7.call_exported_func("flip", [
      Variant(1, Some(Variant(1, Some(U8(200))))),
    ]),
    content="[Variant(1, Some(Variant(0, Some(U32(200)))))]",
  )
  linker7.close()
  engine7.close()

  // 5(d). Complete recursion-group matching: an earlier rec group containing
  // `(none, some(i32), array i32)` must not match a 2-case `option<u32>`; the
  // runtime must pick the complete 2-member `(none, some(i32))` group.
  let validated_gc_complete_rec = validated_wat(
    (
      #|(component
      #|  (type $opt (option u32))
      #|  (core module $m
      #|    (type $opt_base (sub (struct)))
      #|    (rec
      #|      (type $g1_none (sub final $opt_base (struct)))
      #|      (type $g1_some (sub final $opt_base (struct (field i32))))
      #|      (type $g1_arr (array i32)))
      #|    (rec
      #|      (type $g2_none (sub final $opt_base (struct)))
      #|      (type $g2_some (sub final $opt_base (struct (field i32)))))
      #|    (func (export "test_second_group") (param (ref $opt_base)) (result i32)
      #|      (if (result i32) (ref.test (ref $g2_some) (local.get 0))
      #|        (then
      #|          (i32.add
      #|            (i32.const 100)
      #|            (struct.get $g2_some 0 (ref.cast (ref $g2_some) (local.get 0)))))
      #|        (else (i32.const 0))))
      #|    (func (export "bad_first_group") (result (ref $opt_base))
      #|      (struct.new $g1_some (i32.const 9))))
      #|  (core instance $mi (instantiate $m))
      #|  (func (export "test-second-group") (param "x" $opt) (result u32)
      #|    (canon lift (core func $mi "test_second_group") gc))
      #|  (func (export "bad-first-group") (result $opt)
      #|    (canon lift (core func $mi "bad_first_group") gc)))
    ),
  )
  let engine8 = make_engine()
  let linker8 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine8,
  )
  let inst8 = linker8.instantiate("gc_complete_rec", validated_gc_complete_rec)
  debug_inspect(
    inst8.call_exported_func("test-second-group", [Variant(1, Some(U32(9)))]),
    content="[U32(109)]",
  )
  debug_inspect(
    inst8.call_exported_func("test-second-group", [Variant(0, None)]),
    content="[U32(0)]",
  )
  let trapped_wrong_rec_group = try {
    ignore(inst8.call_exported_func("bad-first-group", []))
    false
  } catch {
    _ => true
  }
  assert_true(trapped_wrong_rec_group)
  linker8.close()
  engine8.close()

  // 5(e). Repeated `some("ok")` calls against a final empty base struct (and
  // against a non-final empty base struct without local subtypes) must not
  // keep registering new Store type-carrier instances.
  let validated_gc_opt_str_ignore = validated_wat(
    (
      #|(component
      #|  (type $opt_s (option string))
      #|  (type $opt_ec (option error-context))
      #|  (core module $m
      #|    (type $final_base (struct))
      #|    (type $open_base (sub (struct)))
      #|    (func (export "ignore_final") (param (ref $final_base)) (result i32)
      #|      (i32.const 7))
      #|    (func (export "ignore_errctx") (param (ref $final_base)) (result i32)
      #|      (i32.const 7))
      #|    (func (export "ignore_open") (param (ref $open_base)) (result i32)
      #|      (i32.const 8)))
      #|  (core instance $mi (instantiate $m))
      #|  (func (export "ignore-final") (param "x" $opt_s) (result u32)
      #|    (canon lift (core func $mi "ignore_final") gc))
      #|  (func (export "ignore-errctx") (param "x" $opt_ec) (result u32)
      #|    (canon lift (core func $mi "ignore_errctx") gc))
      #|  (func (export "ignore-open") (param "x" $opt_s) (result u32)
      #|    (canon lift (core func $mi "ignore_open") gc)))
    ),
  )
  let engine9 = make_engine()
  let linker9 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine9,
  )
  let inst9 = linker9.instantiate(
    "gc_opt_str_ignore", validated_gc_opt_str_ignore,
  )
  let count_initial = linker9.get_store().instance_count()
  debug_inspect(
    inst9.call_exported_func("ignore-final", [Variant(1, Some(String("ok")))]),
    content="[U32(7)]",
  )
  assert_eq(linker9.get_store().instance_count(), count_initial)
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  debug_inspect(
    inst9.call_exported_func("ignore-errctx", [
      Variant(1, Some(ErrorContext("message"))),
    ]),
    content="[U32(7)]",
  )
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  debug_inspect(
    inst9.call_exported_func("ignore-errctx", [
      Variant(1, Some(ErrorContext("message"))),
    ]),
    content="[U32(7)]",
  )
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  assert_eq(linker9.get_store().instance_count(), count_initial)
  debug_inspect(
    inst9.call_exported_func("ignore-final", [Variant(1, Some(String("ok")))]),
    content="[U32(7)]",
  )
  assert_eq(linker9.get_store().instance_count(), count_initial)
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  debug_inspect(
    inst9.call_exported_func("ignore-errctx", [
      Variant(1, Some(ErrorContext("message"))),
    ]),
    content="[U32(7)]",
  )
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  debug_inspect(
    inst9.call_exported_func("ignore-errctx", [
      Variant(1, Some(ErrorContext("message"))),
    ]),
    content="[U32(7)]",
  )
  assert_eq(inst9.resource_table.error_contexts.length(), 0)
  assert_eq(linker9.get_store().instance_count(), count_initial)
  debug_inspect(
    inst9.call_exported_func("ignore-open", [Variant(1, Some(String("ok")))]),
    content="[U32(8)]",
  )
  let count_after_first_open = linker9.get_store().instance_count()
  debug_inspect(
    inst9.call_exported_func("ignore-open", [Variant(1, Some(String("again")))]),
    content="[U32(8)]",
  )
  assert_eq(linker9.get_store().instance_count(), count_after_first_open)
  linker9.close()
  engine9.close()

  // 5(f). `canon lower ... async gc (core-type $ft)` honors the explicit GC
  // core signature (no trailing `retptr` parameter) end to end.
  let validated_gc_async_lower = validated_wat(
    (
      #|(component
      #|  (import "fetch" (func $fetch async (result u32)))
      #|  (import "decorate" (func $decorate async (param "s" string) (result string)))
      #|  (core type $str (array i8))
      #|  (core type $ft_fetch (func (result i32)))
      #|  (core type $ft_dec (func (param (ref $str)) (result (ref $str))))
      #|  (core type $ft_tr (func (param i32)))
      #|  (core func $low_fetch (canon lower (func $fetch) async gc (core-type $ft_fetch)))
      #|  (core func $low_dec (canon lower (func $decorate) async gc (core-type $ft_dec)))
      #|  (core func $task_ret (canon task.return (result u32) gc (core-type $ft_tr)))
      #|  (core module $m
      #|    (type $str (array i8))
      #|    (import "env" "fetch" (func $fetch (result i32)))
      #|    (import "env" "decorate" (func $decorate (param (ref $str)) (result (ref $str))))
      #|    (import "env" "task_ret" (func $task_ret (param i32)))
      #|    (func (export "cb") (param i32 i32 i32) (result i32)
      #|      (i32.const 0))
      #|    (func (export "call_cb") (result i32)
      #|      (call $task_ret (i32.const 7))
      #|      (i32.const 0))
      #|    (func (export "call_fetch") (result i32)
      #|      (i32.add (call $fetch) (i32.const 5)))
      #|    (func (export "call_decorate") (param (ref $str)) (result (ref $str))
      #|      (call $decorate (local.get 0))))
      #|  (core instance $env
      #|    (export "fetch" (func $low_fetch))
      #|    (export "decorate" (func $low_dec))
      #|    (export "task_ret" (func $task_ret)))
      #|  (core instance $mi (instantiate $m (with "env" (instance $env))))
      #|  (func (export "run-cb") async (result u32)
      #|    (canon lift (core func $mi "call_cb") async (callback (func $mi "cb")) gc))
      #|  (func (export "run-fetch") async (result u32)
      #|    (canon lift (core func $mi "call_fetch") async gc))
      #|  (func (export "run-decorate") async (param "s" string) (result string)
      #|    (canon lift (core func $mi "call_decorate") async gc)))
    ),
  )
  let engine10 = make_engine()
  let linker10 = @runtime_impl.ComponentLinker::with_core_execution_engine(
    engine10,
  )
  linker10.add_func(
    "fetch",
    { is_async: true, params: [], result: Some(Prim(U32)), },
    fn(_args) { [U32(37)] },
  )
  linker10.add_func(
    "decorate",
    {
      is_async: true,
      params: [{ label: "s", ty: Prim(String), }],
      result: Some(Prim(String)),
    },
    fn(args) raise @runtime_impl.ComponentRuntimeError {
      match args {
        [String(s)] => [String("[" + s + "]")]
        _ => raise HostCallError("unexpected args")
      }
    },
  )
  let inst10 = linker10.instantiate("gc_async_lower", validated_gc_async_lower)
  debug_inspect(inst10.call_exported_func("run-cb", []), content="[U32(7)]")
  debug_inspect(inst10.call_exported_func("run-fetch", []), content="[U32(42)]")
  debug_inspect(
    inst10.call_exported_func("run-decorate", [String("gc")]),
    content="[String(\"[gc]\")]",
  )
  linker10.close()
  engine10.close()
}

///|
test "component runtime: interpreter passes GC adversarial regressions" {
  assert_gc_adversarial_regressions(() => {
    @runtime_impl.interpreter_core_execution_engine()
  })
}

///|
test "component runtime: native JIT passes GC adversarial regressions" {
  assert_gc_adversarial_regressions(() => {
    @component_native.open_native_component_session(opt_level=0)
  })
}
