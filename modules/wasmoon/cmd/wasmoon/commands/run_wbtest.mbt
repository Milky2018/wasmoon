///|
using @compiler {
  type CompileProgress,
  compile_module,
  compile_module_to_jit,
  compile_validated_module_to_jit,
}

///|
using @wasmoon_jit {
  type ValidatedJITInput,
  jit_artifact_compatibility,
  verify_compiled_jit_artifact,
}

///|
fn minimal_i32_const_module_bytes() -> Bytes {
  Bytes::from_array([
    // Magic + version
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    // Type section: (func) -> i32
     0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f,
    // Function section: one local function of type 0
     0x03, 0x02, 0x01, 0x00,
    // Export section: (export "run" (func 0))
     0x07, 0x07, 0x01, 0x03, 0x72, 0x75, 0x6e, 0x00, 0x00,
    // Code section: i32.const 42; end
     0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b,
  ])
}

///|
test "run validation seam rejects invalid decoded module" {
  let invalid = @types.Module::simple([], [], [LocalGet(0)], "invalid_local")
  let error = try {
    validate_module_for_execution(invalid) |> ignore
    None
  } catch {
    err => Some(Show::to_string(err))
  }
  guard error is Some(message) else {
    fail("invalid module unexpectedly passed run validation")
  }
  inspect(
    message.contains("validation error: invalid local index: 0"),
    content="true",
  )
  inspect(message.contains("in function: func[0]"), content="true")
  inspect(message.contains("instruction: LocalGet(0)"), content="true")

  let valid = @parser.parse_module(minimal_i32_const_module_bytes())
  let evidence = validate_module_for_execution(valid)
  valid.codes.clear()
  let (from_evidence, _) = @wasmoon_jit.compile_validated_module_to_jit(
    evidence,
    debug=false,
    dump_on_trap=false,
  )
  inspect(from_evidence.functions.length(), content="1")
  let caller_mutable = @parser.parse_module(minimal_i32_const_module_bytes())
  let (from_mutable, _) = compile_module_to_jit(
    caller_mutable,
    debug=false,
    dump_on_trap=false,
    on_progress=fn(_) {
      caller_mutable.codes.clear()
      None
    },
  )
  assert_eq(@artifact.encode(from_evidence), @artifact.encode(from_mutable))
  let raw_rejected = try {
    let _ = compile_module_to_jit(invalid, debug=false, dump_on_trap=false)
    false
  } catch {
    ValidationFailed(_) => true
    _ => false
  }
  inspect(raw_rejected, content="true")
}

///|
test "compile api: emits stage progress and returns artifact" {
  let events : Array[CompileProgress] = []
  let artifact = compile_module(minimal_i32_const_module_bytes(), on_progress=fn(
    event,
  ) {
    events.push(event)
    None
  })
  inspect(artifact.functions.length(), content="1")
  inspect(events.length() > 0, content="true")
  inspect(events[0].stage.to_string(), content="parse")
  let last = events[events.length() - 1]
  inspect(last.stage.to_string(), content="done")
  inspect(last.compiled_funcs, content="1")
}

///|
test "compile api: records cancellation safepoints" {
  let compiled = compile_module(
    minimal_i32_const_module_bytes(),
    enable_cancellation=true,
  )
  debug_inspect(
    compiled.manifest.policy,
    content=(
      #|{
      #|  code_model: Small,
      #|  call_binding: DirectBody,
      #|  nan_canonicalization: false,
      #|  cancellation_safepoints: true,
      #|  debug_info: false,
      #|}
    ),
  )
}

///|
test "compile api: parse failure emits failed stage" {
  let events : Array[CompileProgress] = []
  let message = try
    compile_module(Bytes::from_array([0x00, 0x01, 0x02]), on_progress=fn(
      event,
    ) {
      events.push(event)
      None
    })
  catch {
    ParseFailed(message) => message
    err => raise err
  } noraise {
    _ => fail("expected a parse error")
  }
  assert_eq(events.last().unwrap().message, Some(message))
  inspect(events.length() >= 2, content="true")
  let last = events[events.length() - 1]
  inspect(last.stage.to_string(), content="failed")
}

///|
test "run JIT cache version tracks the artifact format" {
  inspect(@wasmoon_jit.jit_cache_version(), content="v16")
}

///|
test "run JIT cache encodes the codegen revision as a path-safe component" {
  inspect(
    @wasmoon_jit.cache_revision_file_tag("direct-vcode-1"),
    content="006400690072006500630074002d00760063006f00640065002d0031",
  )
}

///|
test "run JIT cache uses platform user cache directories" {
  debug_inspect(
    [
      resolve_run_jit_cache_location(
        Some(MacOS),
        Map([("HOME", "/Users/test")]),
      ),
      resolve_run_jit_cache_location(
        Some(LinuxGnu),
        Map([("XDG_CACHE_HOME", "/var/cache/test")]),
      ),
      resolve_run_jit_cache_location(
        Some(LinuxMusl),
        Map([("HOME", "/home/test")]),
      ),
      resolve_run_jit_cache_location(
        Some(WindowsMsvc),
        Map([("LOCALAPPDATA", "C:/Users/test/AppData/Local")]),
      ),
    ].map(fn(location) {
      match location {
        Some(location) => Some((location.directory, location.parent))
        None => None
      }
    }),
    content=(
      #|[
      #|  Some(
      #|    (
      #|      "/Users/test/Library/Caches/wasmoon",
      #|      Some("/Users/test/Library/Caches"),
      #|    ),
      #|  ),
      #|  Some(("/var/cache/test/wasmoon", Some("/var/cache/test"))),
      #|  Some(("/home/test/.cache/wasmoon", Some("/home/test/.cache"))),
      #|  Some(
      #|    (
      #|      "C:/Users/test/AppData/Local/wasmoon/cache",
      #|      Some("C:/Users/test/AppData/Local/wasmoon"),
      #|    ),
      #|  ),
      #|]
    ),
  )
}

///|
test "run JIT cache override is authoritative and missing user dirs disable cache" {
  debug_inspect(
    [
      resolve_run_jit_cache_location(
        None,
        Map([("WASMOON_JIT_CACHE_DIR", "/explicit/cache")]),
      ),
      resolve_run_jit_cache_location(Some(LinuxGnu), Map([])),
      resolve_run_jit_cache_location(Some(WindowsMsvc), Map([])),
      resolve_run_jit_cache_location(None, Map([])),
    ].map(fn(location) {
      match location {
        Some(location) => Some((location.directory, location.parent))
        None => None
      }
    }),
    content=(
      #|[Some(("/explicit/cache", None)), None, None, None]
    ),
  )
}

///|
fn cache_test_file(label : String) -> String {
  @test_fs.temp_dir() +
  "/wasmoon-\{@wasmoon_jit.jit_cache_version()}-cache-\{label}.cwasm"
}

///|
async fn write_cache_test_bytes(path : String, bytes : Bytes) -> Unit {
  @fs.remove(path) catch {
    _ => ()
  }
  @fs.write_binary(path, bytes) catch {
    message => abort("failed to write cache fixture: \{message}")
  }
}

///|
async test "run JIT cache accepts an exactly compatible artifact" {
  let artifact = compile_module(minimal_i32_const_module_bytes())
  let deterministic_manifest = {
    ..artifact.manifest,
    target: {
      ..artifact.manifest.target,
      architecture: AArch64,
      operating_system_abi: MacOS,
    },
  }
  let filename = @wasmoon_jit.jit_cache_file("", deterministic_manifest)
  inspect(filename.length() <= 255, content="true")
  let long_revision = {
    ..deterministic_manifest,
    codegen_revision: "../".repeat(200),
  }
  let long_path = @wasmoon_jit.jit_cache_file("", long_revision)
  inspect(long_path.length() <= 255, content="true")
  inspect(long_path != filename, content="true")
  inspect(long_path.contains(".."), content="false")
  let different_policy = {
    ..deterministic_manifest,
    policy: { ..deterministic_manifest.policy, debug_info: true, },
  }
  inspect(
    @wasmoon_jit.jit_cache_file("", different_policy) != filename,
    content="true",
  )
  let path = @wasmoon_jit.jit_cache_file(@test_fs.temp_dir(), artifact.manifest)
  inspect(@wasmoon_jit.save_jit_cache(path, artifact) is Ok(_), content="true")
  guard @wasmoon_jit.load_jit_cache(
      path,
      jit_artifact_compatibility(artifact.manifest),
    )
    is Some(loaded) else {
    fail("compatible cache entry was rejected")
  }
  debug_inspect(
    loaded.artifact().manifest.policy,
    content=(
      #|{
      #|  code_model: Small,
      #|  call_binding: DirectBody,
      #|  nan_canonicalization: false,
      #|  cancellation_safepoints: false,
      #|  debug_info: false,
      #|}
    ),
  )
  @fs.remove(path)
}

///|
async test "run JIT cache removes corrupt and old entries" {
  let artifact = compile_module(minimal_i32_const_module_bytes())
  let compatibility = jit_artifact_compatibility(artifact.manifest)
  let previous = @artifact.encode(artifact).to_array()
  previous[4] = b'\x0f'
  let outcomes : Array[(String, Bool, Bool)] = []
  for
    fixture in [
      ("empty", b""),
      ("corrupt", Bytes::from_array([b'n', b'o', b'p', b'e'])),
      ("old", Bytes::from_array(previous)),
    ] {
    let (label, bytes) = fixture
    let path = cache_test_file(label)
    write_cache_test_bytes(path, bytes)
    let rejected = @wasmoon_jit.load_jit_cache(path, compatibility) is None
    outcomes.push((label, rejected, @fs.exists(path)))
  }
  debug_inspect(
    outcomes,
    content=(
      #|[
      #|  ("empty", true, false),
      #|  ("corrupt", true, false),
      #|  ("old", true, false),
      #|]
    ),
  )
}

///|
async test "run JIT cache removes incompatible and oversized entries" {
  let artifact = compile_module(minimal_i32_const_module_bytes())
  let other_policy = compile_module(
    minimal_i32_const_module_bytes(),
    enable_cancellation=true,
  )
  let bytes = @artifact.encode(artifact)
  let incompatible_path = cache_test_file("incompatible")
  write_cache_test_bytes(incompatible_path, bytes)
  let incompatible = @wasmoon_jit.load_jit_cache(
    incompatible_path,
    jit_artifact_compatibility(other_policy.manifest),
  )
  let oversized_path = cache_test_file("oversized")
  write_cache_test_bytes(oversized_path, bytes)
  let limits = {
    ..@artifact.DecodeLimits::default(),
    max_artifact_bytes: bytes.length() - 1,
  }
  let compatibility = jit_artifact_compatibility(artifact.manifest)
  try
    @wasmoon_jit.load_artifact_file(oversized_path, compatibility, limits~)
  catch {
    DecodeFailed(cause=ArtifactTooLarge(size~, limit~)) => {
      assert_eq(size, bytes.length().to_int64())
      assert_eq(limit, limits.max_artifact_bytes)
    }
    error => fail("\{Repr(error)}")
  } noraise {
    _ => fail("expected a file size error")
  }
  assert_true(@fs.exists(oversized_path))
  let oversized = @wasmoon_jit.load_jit_cache(
    oversized_path,
    compatibility,
    limits~,
  )
  debug_inspect(
    [
      ("incompatible", incompatible is None, @fs.exists(incompatible_path)),
      ("oversized", oversized is None, @fs.exists(oversized_path)),
    ],
    content=(
      #|[("incompatible", true, false), ("oversized", true, false)]
    ),
  )
}

///|
async test "run JIT cache rejects an artifact from the previous codegen revision" {
  let current = compile_module(minimal_i32_const_module_bytes())
  let previous : @artifact.Artifact = {
    ..current,
    manifest: { ..current.manifest, codegen_revision: "direct-vcode-82", },
  }
  let path = cache_test_file("previous-codegen")
  inspect(@wasmoon_jit.save_jit_cache(path, previous) is Ok(_), content="true")
  let loaded = @wasmoon_jit.load_jit_cache(
    path,
    jit_artifact_compatibility(current.manifest),
  )
  debug_inspect(
    (
      current.manifest.codegen_revision != previous.manifest.codegen_revision,
      loaded is None,
      @fs.exists(path),
    ),
    content=(
      #|(true, true, false)
    ),
  )
}

///|
test "compile metrics bypass the run JIT cache" {
  inspect(
    should_use_run_jit_cache(dump_on_trap=false, perf_metrics_enabled=false),
    content="true",
  )
  inspect(
    should_use_run_jit_cache(dump_on_trap=true, perf_metrics_enabled=false),
    content="false",
  )
  inspect(
    should_use_run_jit_cache(dump_on_trap=false, perf_metrics_enabled=true),
    content="false",
  )
  inspect(
    should_use_run_jit_cache(dump_on_trap=true, perf_metrics_enabled=true),
    content="false",
  )
}

///|
async test "NaN policy survives serialization and separates JIT cache entries" {
  let ordinary = compile_module(minimal_i32_const_module_bytes())
  let canonical = compile_module(
    minimal_i32_const_module_bytes(),
    nan_canonicalization=true,
  )
  let bytes = @artifact.encode(canonical)
  inspect(
    @artifact.decode(bytes).manifest.policy.nan_canonicalization,
    content="true",
  )
  inspect(ordinary.manifest.policy.nan_canonicalization, content="false")
  inspect(
    @wasmoon_jit.jit_cache_file("/tmp/cache", ordinary.manifest) !=
    @wasmoon_jit.jit_cache_file("/tmp/cache", canonical.manifest),
    content="true",
  )
  let path = cache_test_file("nan-policy")
  write_cache_test_bytes(path, bytes)
  let rejected = @wasmoon_jit.load_jit_cache(
      path,
      jit_artifact_compatibility(ordinary.manifest),
    )
    is None
  inspect(rejected, content="true")
  inspect(@fs.exists(path), content="false")
}

///|
test "CLI JIT signatures follow function indices with mixed imports" {
  let code = @core_wat.parse(
    (
      #|(module
      #| (import "env" "memory" (memory 1))
      #| (import "env" "convert" (func (param i32) (result i64)))
      #| (func (result f32) f32.const 1))
    ),
  )
  assert_eq(@core_jit.build_func_signatures(code), [
    FuncType([I32], [I64]),
    FuncType([], [F32]),
  ])
}

///|
test "CLI JIT table binding preserves authoritative GC and function entries" {
  let code = @core_wat.parse(
    (
      #|(module
      #| (type $a (array (mut i32)))
      #| (func $f)
      #| (table 1 (ref $a) (array.new_fixed $a 1 (i32.const 42)))
      #| (table 1 funcref (ref.func $f)))
    ),
  )
  let store = @runtime.Store()
  defer store.close()
  store.enable_c_heap()
  let instance = @executor.instantiate_module_with_imports(
    store,
    code,
    Imports(store),
  )
  let (artifact, _) = compile_module_to_jit(
    code,
    debug=false,
    dump_on_trap=false,
  )
  let module_ = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    @core_jit.build_func_signatures(code),
  )
  defer module_.close()
  let table = store.get_table(instance.table_addrs[0])
  let expected = table.get(0)
  guard expected is ArrayRef(_) else { fail("expected array initializer") }
  let native = store.get_jit_table(instance.table_addrs[0]).unwrap()
  let revision = native.raw_ptr().revision()
  for _ in 0..<2 {
    @core_jit.bind_instance_tables(instance, store, module_)
    assert_eq(table.get(0), expected)
    assert_eq(native.raw_ptr().revision(), revision)
    assert_eq(
      store.get_table(instance.table_addrs[1]).get(0),
      FuncRef(instance.func_addrs[0]),
    )
  }
}

///|
test "JIT names prefer function metadata then exports then indices" {
  let module_ = @types.Module::simple([], [], [Nop], "exported")
  assert_eq(@compiler.build_jit_function_names(module_), ["exported"])
  module_.func_names.set(0, "叶😀")
  assert_eq(@compiler.build_jit_function_names(module_), ["叶😀"])
  module_.func_names.set(0, "")
  assert_eq(@compiler.build_jit_function_names(module_), ["exported"])
  let unnamed = @core_wat.parse("(module (func (export \"\")))")
  assert_eq(@compiler.build_jit_function_names(unnamed), ["func_0"])
  module_.func_names.clear()
  module_.exports.clear()
  assert_eq(@compiler.build_jit_function_names(module_), ["func_0"])
}

///|
test "CLI JIT atomic add artifacts track the host CPU requirement" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #|  (memory 1 1 shared)
      #|  (func (export "add") (param i32) (result i32)
      #|    i32.const 0
      #|    local.get 0
      #|    i32.atomic.rmw.add))
    ),
  )
  let (artifact, _) = compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
  )
  let load_only = @core_wat.parse(
    (
      #|(module
      #|  (memory 1 1 shared)
      #|  (func (export "load") (result i32)
      #|    i32.const 0
      #|    i32.atomic.load16_u))
    ),
  )
  let (load_artifact, _) = compile_module_to_jit(
    load_only,
    debug=false,
    dump_on_trap=false,
  )
  assert_true(load_artifact.manifest.required_cpu_features.is_empty())
  let expected = @wasmoon_jit.wasm_host_cpu_requirements(module_)
  let manifest = artifact.manifest
  assert_true(manifest.required_cpu_features == expected)
  let loaded = verify_compiled_jit_artifact(artifact)
  assert_true(loaded.artifact().manifest.required_cpu_features == expected)
  if !expected.is_empty() {
    let baseline = { ..manifest, required_cpu_features: [], }
    assert_true(
      @wasmoon_jit.jit_cache_file("", manifest) !=
      @wasmoon_jit.jit_cache_file("", baseline),
    )
    let incompatible = try {
      let _ = @wasmoon_jit.verify_artifact(artifact, {
        ..jit_artifact_compatibility(manifest),
        available_cpu_features: [],
      })
      false
    } catch {
      Incompatible(cause=MissingCpuFeature(name="aarch64-lse")) => true
      error => raise error
    }
    inspect(incompatible, content="true")
  }
}

///|
test "CLI JIT x64 bit-manipulation artifacts track optional host CPU requirements" {
  let module_ = @core_wat.parse(
    (
      #|(module
      #|  (func (export "bits") (param i32) (result i32)
      #|    local.get 0
      #|    i32.popcnt))
    ),
  )
  let (artifact, _) = compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
  )
  let expected = @wasmoon_jit.wasm_host_cpu_requirements(module_)
  let manifest = artifact.manifest
  assert_true(manifest.required_cpu_features == expected)
  let loaded = verify_compiled_jit_artifact(artifact)
  assert_true(loaded.artifact().manifest.required_cpu_features == expected)
  if expected.any(feature => feature.name == "x64-popcnt") {
    let incompatible = try {
      let _ = @wasmoon_jit.verify_artifact(artifact, {
        ..jit_artifact_compatibility(manifest),
        available_cpu_features: [],
      })
      false
    } catch {
      Incompatible(cause=MissingCpuFeature(name="x64-popcnt")) => true
      error => raise error
    }
    inspect(incompatible, content="true")
  }
}

///|
test "validated JIT input keeps original bytes and owns its module" {
  let bytes = minimal_i32_const_module_bytes()
  let accepted = ValidatedJITInput::parse(bytes)
  accepted.validated_module().snapshot().codes.clear()
  for formbt in [false, true] {
    let original = compile_module(bytes, enable_cancellation=true, formbt~)
    let compiled = accepted.compile(enable_cancellation=true, formbt~)
    assert_eq(@artifact.encode(compiled), @artifact.encode(original))
  }
}

///|
async test "mapped module retains local calls across file replacement and repeated installs" {
  let root = @fs.tmpdir(prefix="wasmoon-mapped-")
  defer @fs.remove(root, recursive=true)
  let path = root + "/module.cwasm"
  let m = @core_wat.parse(
    (
      #|(module
      #| (func $entry (result i32) call $forward i32.const 1 i32.add)
      #| (func $answer (result i32) i32.const 41)
      #| (func $forward (result i32) return_call $answer))
    ),
  )
  let a = compile_module(@encoder.encode_bytes(m))
  assert_true(a.functions.all(f => f.relocations.is_empty()))
  assert_true(@wasmoon_jit.save_jit_cache(path, a) is Ok(_))
  let loaded = @wasmoon_jit.load_jit_cache(
    path,
    jit_artifact_compatibility(a.manifest),
  ).unwrap()
  let verified = loaded.verified()
  assert_true(verified.file is Some(_))
  assert_true(verified.metadata.functions.all(f => f.code.is_empty()))
  assert_true(verified.code_objects.is_empty())
  verified.layout.offsets.clear()
  verified.metadata.functions[0].identity.signature.results.clear()
  assert_eq(loaded.artifact(), a)
  assert_eq(loaded.code_objects()[0].code(), a.functions[0].code)
  let other = compile_module(minimal_i32_const_module_bytes())
  assert_true(@wasmoon_jit.save_jit_cache(path, other) is Ok(_))
  try
    @wasmoon_jit.load_artifact_file(
      path,
      jit_artifact_compatibility(a.manifest),
    )
  catch {
    Incompatible(..) => ()
    e => fail("\{Repr(e)}")
  } noraise {
    _ => fail("accepted the replacement with the original module identity")
  }
  assert_true(@fs.exists(path))
  let signatures = @core_jit.build_func_signatures(m)
  let first = @jit.JITModule::load_artifact(loaded, signatures)
  defer first.close()
  let second = @jit.JITModule::load_artifact(loaded, signatures)
  defer second.close()
  assert_not_eq(first.get_func_ptr(0), second.get_func_ptr(0))
  for instance in [first, second] {
    assert_eq(instance.call_with_context(instance.get_func(0).unwrap(), []), [
      42L,
    ])
  }
}

///|
async test "validated JIT cache rebinds imports and rebuilds rejected entries" {
  let root = @fs.tmpdir(prefix="wasmoon-embed-")
  defer @fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"
  let source =
    #|(module (import "env" "value" (func $value (result i32)))
    #|  (func (export "run") (result i32) call $value))
  let bytes = @encoder.encode_bytes(@core_wat.parse(source))
  let input = ValidatedJITInput::parse(bytes)
  let provider = @core_wat.parse(
    "(module (func (result i32) i32.const 41) (func (result i32) i32.const 42))",
  )
  let host = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(
      compile_module(@encoder.encode_bytes(provider)),
    ),
    @core_jit.build_func_signatures(provider),
  )
  defer host.close()
  fn resolve_env_value(
    provider_index : Int32,
  ) -> (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution {
    fn(i) {
      if i.module_name == "env" && i.function_name == "value" {
        DirectImportFunction(host.get_func_ptr(provider_index))
      } else {
        UnsupportedImportFunction
      }
    }
  }
  async fn run(
    input : ValidatedJITInput,
    provider_index : Int32,
    formbt : Bool,
  ) -> (Bool, Array[Int64]) {
    let mut compiled = false
    let loaded = input.load_or_compile(cache_dir~, formbt~, on_progress=fn(_) {
      compiled = true
      None
    })
    let code = input.validated_module().snapshot()
    let instance = @jit.JITModule::load_with_import_resolver(
      loaded,
      @core_jit.build_func_signatures(code),
      resolve_env_value(provider_index),
    )
    defer instance.close()
    (compiled, instance.call_with_context(instance.get_func(1).unwrap(), []))
  }
  debug_inspect(run(input, 0, false), content="(true, [41])")
  guard @fs.readdir(cache_dir) is [name] else {
    fail("expected one cache entry")
  }
  debug_inspect(run(input, 1, false), content="(false, [42])")
  // The same file-backed image must dispatch through each instance's imports.
  let mapped = input.load_or_compile(cache_dir~, formbt=false)
  assert_true(mapped.verified().file is Some(_))
  let signatures = @core_jit.build_func_signatures(
    input.validated_module().snapshot(),
  )
  let budget = @runtime.ResourceBudget::new()
  fn bind(index : Int32) -> @jit.JITModule raise {
    @jit.JITModule::load_with_import_resolver(
      mapped,
      signatures,
      resolve_env_value(index),
      resource_budget=Some(budget),
    )
  }
  let first = bind(0)
  defer first.close()
  let second = bind(1)
  defer second.close()
  assert_eq(first.call_with_context(first.get_func(1).unwrap(), []), [41L])
  first.close()
  assert_eq(second.call_with_context(second.get_func(1).unwrap(), []), [42L])
  second.close()
  assert_eq(budget.used(CodeBytes), 0L)
  debug_inspect(run(input, 0, true), content="(true, [41])")
  debug_inspect(run(input, 1, true), content="(false, [42])")
  let changed = @core_wat.parse(
    source.replace_all(old="call $value", new="call $value i32.const 1 i32.add"),
  )
  let changed_input = ValidatedJITInput::parse(@encoder.encode_bytes(changed))
  debug_inspect(run(changed_input, 1, false), content="(true, [43])")
  let path = cache_dir + "/" + name
  // A valid artifact for the wrong module must also be rejected.
  @fs.write_binary(path, @artifact.encode(changed_input.compile()))
  debug_inspect(run(input, 1, false), content="(true, [42])")
  @fs.write_binary(path, b"truncated")
  debug_inspect(run(input, 0, false), content="(true, [41])")
  debug_inspect(run(input, 1, false), content="(false, [42])")
}

///|
async test "validated JIT cache hits when prewarmed via either input.cache_file or artifact.manifest after folding" {
  let root = @fs.tmpdir(prefix="wasmoon-prewarm-")
  defer @fs.remove(root, recursive=true)
  let source =
    #|(module
    #|  (func (export "folded_popcnt") (result i32)
    #|    i32.const 7
    #|    i32.popcnt))
  let bytes = @encoder.encode_bytes(@core_wat.parse(source))
  let input = ValidatedJITInput::parse(bytes)
  let artifact = input.compile()
  // The optimizer constant-folds `i32.popcnt(7)` to `3`, so the emitted artifact requires no optional ISA features.
  assert_true(artifact.manifest.required_cpu_features.is_empty())

  // Prewarming via the explicit lookup key helper (`input.cache_file`) hits immediately.
  let dir_explicit = root + "/explicit"
  inspect(@wasmoon_jit.ensure_jit_cache_dir(dir_explicit), content="true")
  let explicit_key = input.cache_file(cache_dir=dir_explicit)
  inspect(
    @wasmoon_jit.save_jit_cache(explicit_key, artifact) is Ok(_),
    content="true",
  )
  let mut compiled_explicit = false
  let _ = input.load_or_compile(cache_dir=dir_explicit, on_progress=fn(_) {
    compiled_explicit = true
    None
  })
  inspect(compiled_explicit, content="false")

  // Prewarming directly via `jit_cache_file(dir, artifact.manifest)` also hits without recompiling.
  let dir_emitted = root + "/emitted"
  inspect(@wasmoon_jit.ensure_jit_cache_dir(dir_emitted), content="true")
  let emitted_key = @wasmoon_jit.jit_cache_file(dir_emitted, artifact.manifest)
  inspect(
    @wasmoon_jit.save_jit_cache(emitted_key, artifact) is Ok(_),
    content="true",
  )
  let mut compiled_emitted = false
  let _ = input.load_or_compile(cache_dir=dir_emitted, on_progress=fn(_) {
    compiled_emitted = true
    None
  })
  inspect(compiled_emitted, content="false")
}

///|
async test "validated JIT cache persists and reuses large scalar functions across modules" {
  let root = @fs.tmpdir(prefix="wasmoon-scalar-cache-")
  defer @fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"
  inspect(@wasmoon_jit.ensure_jit_cache_dir(cache_dir), content="true")
  // Scalar cache entries require baseline code. A constant rotate can use BMI2 on x64.
  let rounds = Array::makei(90, i => {
    "local.get 0 i64.const \{i + 1} i64.add local.get 0 i64.const 7 i64.shr_u i64.xor local.set 0"
  }).join(" ")
  let wat_a =
    $|(module
    $|  (func $mix (param i64) (result i64) \{rounds} local.get 0)
    $|  (func (export "run") (param i64) (result i64)
    $|    local.get 0 call $mix i64.const 1 i64.add))
  let wat_b =
    $|(module
    $|  (func $mix (param i64) (result i64) \{rounds} local.get 0)
    $|  (func (export "run") (param i64) (result i64)
    $|    local.get 0 call $mix i64.const 2 i64.add))
  let input_a = ValidatedJITInput::parse(
    @encoder.encode_bytes(@core_wat.parse(wat_a)),
  )
  let input_b = ValidatedJITInput::parse(
    @encoder.encode_bytes(@core_wat.parse(wat_b)),
  )
  inspect(
    input_a.cache_manifest().required_cpu_features.is_empty(),
    content="true",
  )
  let translated_a : Array[Int32] = []
  let loaded_a = input_a.load_or_compile(cache_dir~, on_progress=fn(event) {
    if event.stage is Translate && event.func_idx is Some(idx) {
      translated_a.push(idx)
    }
    None
  })
  debug_inspect(translated_a, content="[0, 1]")
  let entries_after_a = @fs.readdir(cache_dir)
  inspect(
    entries_after_a.any(name => name.has_suffix(".cwasm.func")),
    content="true",
  )
  let translated_b : Array[Int32] = []
  let loaded_b = input_b.load_or_compile(cache_dir~, on_progress=fn(event) {
    if event.stage is Translate && event.func_idx is Some(idx) {
      translated_b.push(idx)
    }
    None
  })
  // Function 0 ($mix) is reused from its .cwasm.func entry; only wrapper function 1 translates.
  debug_inspect(translated_b, content="[1]")
  let mod_a = @jit.JITModule::load_artifact(loaded_a, [
    FuncType([I64], [I64]),
    FuncType([I64], [I64]),
  ])
  defer mod_a.close()
  let mod_b = @jit.JITModule::load_artifact(loaded_b, [
    FuncType([I64], [I64]),
    FuncType([I64], [I64]),
  ])
  defer mod_b.close()
  let out_a = mod_a.call_with_context(mod_a.get_func(1).unwrap(), [42L])
  let out_b = mod_b.call_with_context(mod_b.get_func(1).unwrap(), [42L])
  inspect(out_b[0] - out_a[0], content="1")
}

///|
async test "validated JIT cache finishes multiple batches of scalar writes before returning" {
  let cache_dir = @fs.tmpdir(prefix="wasmoon-scalar-batches-")
  defer @fs.remove(cache_dir, recursive=true)
  let functions = Array::makei(12, index => {
    let rounds = Array::makei(36, i => {
      "local.get 0 i64.const \{index + i + 1} i64.add local.get 0 i64.const 7 i64.shr_u i64.xor local.set 0"
    }).join(" ")
    "(func (export \"mix\{index}\") (param i64) (result i64) \{rounds} local.get 0)"
  }).join(" ")
  let input = ValidatedJITInput::parse(
    @encoder.encode_bytes(@core_wat.parse("(module \{functions})")),
  )
  input.load_or_compile(cache_dir~) |> ignore
  let entries = @fs.readdir(cache_dir)
  inspect(
    entries.filter(name => name.has_suffix(".cwasm.func")).length(),
    content="12",
  )
  let mut compiled = false
  input.load_or_compile(cache_dir~, on_progress=fn(_) {
    compiled = true
    None
  })
  |> ignore
  assert_false(compiled)
}

///|
test "validated JIT input rejects a parsed but invalid binary" {
  let module_ = @types.Module::simple([], [], [LocalGet(0)], "invalid_local")
  let bytes = @encoder.encode_bytes(module_)
  @parser.parse_module(bytes) |> ignore
  try ValidatedJITInput::parse(bytes) catch {
    _ => ()
  } noraise {
    _ => fail("expected semantic validation to reject the binary")
  }
}

///|
test "formbt expands loop checks and preserves the failing call's source" {
  let wat =
    #|(module
    #| (func $guard (param $i i32) (param $lo i32) (param $hi i32)
    #|   local.get $i local.get $hi i32.le_s if
    #|     local.get $i local.get $lo i32.ge_s if else unreachable end
    #|   else unreachable end)
    #| (func (export "scan") (param $n i32) (param $hi i32) (local $i i32)
    #|   block $done loop $next local.get $i local.get $n i32.ge_u br_if $done
    #|     local.get $i i32.const 0 i32.add i32.const 0 local.get $hi call $guard
    #|     local.get $i i32.const 1 i32.add i32.const 0 local.get $hi call $guard
    #|     local.get $i i32.const 2 i32.add i32.const 0 local.get $hi call $guard
    #|     local.get $i i32.const 3 i32.add i32.const 0 local.get $hi call $guard
    #|     local.get $i i32.const 1 i32.add local.set $i br $next end end))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let baseline = PrelinkTrace({})
  let default = compile_module(bytes, diagnostics=baseline.observer())
  let trace = PrelinkTrace({})
  let tuned = compile_module(bytes, diagnostics=trace.observer(), formbt=true)
  assert_not_eq(
    default.manifest.module_identity,
    tuned.manifest.module_identity,
  )
  let traces = []
  for
    (artifact, trace, expected_calls) in [
      (default, baseline, 2),
      (tuned, trace, 0),
    ] {
    let calls = trace.function(artifact, 1).relocations.filter(r => {
      r.target is Code(symbol) && symbol.name == "wasm.func.0"
    })
    assert_eq(calls.length(), expected_calls)
    let module_ = @jit.JITModule::load_artifact(
      verify_compiled_jit_artifact(@artifact.decode(@artifact.encode(artifact))),
      [FuncType([I32, I32, I32], []), FuncType([I32, I32], [])],
    )
    defer module_.close()
    let scan = module_.get_func(1).unwrap()
    assert_eq(module_.call_with_context(scan, [1L, 3L]), [])
    try module_.call_with_context(scan, [1L, 2L]) catch {
      JITTrap(_, _) => ()
      error => fail(error.to_string())
    } noraise {
      _ => fail("fourth range check returned")
    }
    let frames = module_.get_last_trap_report().unwrap().wasm_frames
    guard frames
      is [
        { func_idx: 0, wasm_offset: Some(leaf), .. },
        { func_idx: 1, wasm_offset: Some(site), .. },
        ..,
      ] else {
      fail("missing range-check trap frames")
    }
    assert_eq(bytes[leaf.to_int()], b'\x00')
    assert_eq(bytes[site.to_int()], b'\x10')
    traces.push((leaf, site))
  }
  assert_eq(traces[0], traces[1])
}

///|
test "formbt inlines array length and range checks in a fragmented loop" {
  let wat =
    #|(module (memory 1)
    #| (func $array_length (param i32) (result i32)
    #|   local.get 0 i32.const 4 i32.sub i32.load)
    #| (func $check_range (param $i i32) (param $lo i32) (param $hi i32)
    #|   local.get $i local.get $hi i32.ge_s if unreachable end
    #|   local.get $i local.get $lo i32.lt_s if unreachable end)
    #| (func (export "scan") (param $a i32) (param $n i32) (local $i i32) (local $v i32)
    #|   block $done loop $loop
    #|     local.get $i local.get $n i32.ge_s br_if $done
    #|     block block
    #|       local.get $i i32.const 0 i32.lt_s
    #|       if (result i32) i32.const 1 else
    #|         local.get $i local.get $a call $array_length i32.ge_s
    #|       end
    #|       if unreachable end
    #|     end end
    #|     local.get $i i32.const 0 local.get $n call $check_range
    #|     local.get $a local.get $i i32.const 4 i32.mul i32.add i32.load local.tee $v
    #|     if local.get $v local.get $v i32.load i32.const 1 i32.add i32.store end
    #|     local.get $i i32.const 1 i32.add local.set $i br $loop
    #|   end end))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let trace = PrelinkTrace({})
  let artifact = compile_module(
    bytes,
    diagnostics=trace.observer(),
    formbt=true,
  )
  let calls = trace.function(artifact, 2).relocations
  for name in ["wasm.func.0", "wasm.func.1"] {
    assert_false(
      calls.any(r => r.target is Code(symbol) && symbol.name == name),
    )
  }
}

///|
test "formbt spends only the remaining inline budget on wider loops" {
  let guard_body =
    #|(param $i i32) (param $lo i32) (param $hi i32)
    #|local.get $i local.get $hi i32.le_s if
    #|  local.get $i local.get $lo i32.ge_s if else unreachable end
    #|else unreachable end
  let load_body = "(param i32) (result i32) local.get 0 i32.const 4 i32.sub i32.load"
  for
    (body, count, args, use_result) in [
      (guard_body, 12, "local.get $n i32.const 0 local.get $x", ""),
      (load_body, 32, "local.get $x", "local.set $x"),
      ("\{load_body} i32.const 1 i32.add", 32, "local.get $x", "local.set $x"),
    ] {
    let early = Array::make(count, "\{args} call $early \{use_result}").join(
      " ",
    )
    let wat =
      $|(module (memory 1)
      $|  (func $early \{body}) (func $late \{body})
      $|  (func (export "run") (param $n i32) (param $x i32) (result i32)
      $|    block $done loop $wide
      $|      local.get $n i32.eqz br_if $done
      $|      local.get $x i32.const 1 i32.and if
      $|        i32.const 1 local.set $x else i32.const 3 local.set $x end
      $|      local.get $x i32.const 2 i32.and if
      $|        i32.const 2 local.set $x else i32.const 4 local.set $x end
      $|      local.get $x i32.eqz br_if $done
      $|      \{early}
      $|      local.get $n i32.const 1 i32.sub local.set $n br $wide end end
      $|    loop $small
      $|      \{args} call $late \{use_result}
      $|      local.get $x br_if $small end
      $|    local.get $x))
    let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
    for formbt in [false, true] {
      let trace = PrelinkTrace({})
      let artifact = compile_module(
        bytes,
        diagnostics=trace.observer(),
        formbt~,
      )
      let calls = trace.function(artifact, 2).relocations
      let early_calls = calls.filter(r => {
        r.target is Code(symbol) && symbol.name == "wasm.func.0"
      })
      if formbt {
        assert_true(early_calls.length() > 0 && early_calls.length() < count)
      } else {
        assert_eq(early_calls.length(), count)
      }
      assert_false(
        calls.any(r => r.target is Code(symbol) && symbol.name == "wasm.func.1"),
      )
    }
  }
}

///|
test "AArch64 cancellation polls save only volatile registers live across each call" {
  let wat =
    #|(module (memory 1)
    #|  (func (param i32) (result i32)
    #|    local.get 0 i32.const 4 i32.sub i32.load align=1)
    #|  (func (param i32 i32 i32) (result i32)
    #|    local.get 0 local.get 1 i32.add local.get 2 i32.xor)
    #|  (func (result i32) i32.const 42))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let a = compile_module(bytes, enable_cancellation=true)
  guard a.manifest.target.architecture is AArch64 else { return }
  // Little-endian stores immediately before BL and loads immediately after it.
  // Length needs x0/x1, arithmetic needs x1/x2/x3, the constant needs none.
  for
    (index, push, pop, depth) in [
      (0, b"\xe0\x07\xbf\xa9", b"\xe0\x07\xc1\xa8", 32),
      (
        1, b"\xe1\x0b\xbf\xa9\xe3\x0f\x1f\xf8", b"\xe3\x07\x41\xf8\xe1\x0b\xc1\xa8",
        48,
      ),
      (2, b"", b"", 16),
    ] {
    let leaf = a.functions[index]
    guard leaf.relocations is [call] && leaf.safepoints is [point] else {
      fail("expected one poll call and safepoint")
    }
    assert_true(
      call.target is External({ name: "wasmoon.runtime.cancel_poll", }),
    )
    assert_eq(call.offset, point.offset)
    assert_eq(leaf.frame_size, depth)
    let code = Bytes::from_array(leaf.code)
    assert_eq(code[call.offset - push.length():call.offset], push[:])
    assert_eq(code[call.offset + 4:call.offset + 4 + pop.length()], pop[:])
  }
}

///|
test "stripped array_length preserves a yielded argument and the faulting load's caller" {
  let wat =
    #|(module (memory 1)
    #|  (func (param i32) (result i32)
    #|    local.get 0 i32.const 4 i32.sub i32.load align=1)
    #|  (func (export "caller") (param i32) (result i32)
    #|    i32.const 13 i32.const 42 i32.store align=1
    #|    local.get 0 call 0))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let artifact = compile_module(bytes, enable_cancellation=true, formbt=true)
  let module_ = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    [FuncType([I32], [I32]), FuncType([I32], [I32])],
  )
  defer module_.close()
  assert_false(module_.alloc_guarded_memory(1, Some(1)).is_null())
  assert_true(module_.set_cooperative_scheduling(true, quantum=1))
  let caller = module_.get_func(1).unwrap()
  let mut outcome = module_.start_continuation_call(caller, [17L])
  let mut yields = 0
  while outcome is JITSuspended(CooperativeYield, continuation) {
    errdefer continuation.cancel()
    yields += 1
    outcome = continuation.continue_execution()
  }
  assert_eq(yields, 2)
  guard outcome is JITReturned(result) else {
    fail("expected the loaded value")
  }
  assert_eq(result, [42L])
  assert_true(module_.set_cooperative_scheduling(false))
  try module_.call_with_context(caller, [2L]) catch {
    JITTrap(_, msg) => assert_true(msg.contains("out of bounds memory access"))
    error => fail(error.to_string())
  } noraise {
    _ => fail("wrapped address did not trap")
  }
  guard module_.get_last_trap_report().unwrap().wasm_frames
    is [
      { func_idx: 0, wasm_offset: Some(load), .. },
      { func_idx: 1, wasm_offset: Some(call), .. },
      ..,
    ] else {
    fail("missing array_length or its caller")
  }
  assert_eq(bytes[load.to_int()], b'\x28')
  assert_eq(bytes[call.to_int()], b'\x10')
}

///|
test "slow polls preserve floating-point and full vector arguments across a yield" {
  // Cross the eight-register argument boundary and consume every high lane.
  let params = Array::make(9, "v128").join(" ")
  let adds = Array::makei(9, i => "local.get \{i} i64x2.extract_lane 1 i64.add").join(
    " ",
  )
  let args = Array::makei(9, i => "v128.const i64x2 123 \{i}").join(" ")
  let wat =
    $|(module
    $|  (func (param \{params} f64) (result i64)
    $|    local.get 9 i64.trunc_f64_s \{adds})
    $|  (func (export "run") (result i64) \{args} f64.const 6 call 0))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let artifact = compile_module(bytes, enable_cancellation=true)
  let m = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    [
      FuncType((Array::make(9, @types.ValueType::V128) + [F64])[:], [I64]),
      FuncType([], [I64]),
    ],
  )
  defer m.close()
  assert_true(m.set_cooperative_scheduling(true, quantum=1))
  let mut event = m.start_continuation_call(m.get_func(1).unwrap(), [])
  let mut yields = 0
  while event is JITSuspended(CooperativeYield, continuation) {
    errdefer continuation.cancel()
    yields += 1
    event = continuation.continue_execution()
  }
  assert_eq(yields, 2)
  assert_true(event is JITReturned([42L]))
}

///|
test "slow loop polls preserve a loop-carried value after its input dies" {
  let wat =
    #|(module
    #| (func (export "run") (param i32 i32) (result i32) (local i32)
    #|   local.get 1 i32.const 3 i32.mul local.set 2
    #|   loop
    #|     local.get 2 local.get 0 i32.add local.set 2
    #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|   end local.get 2))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let artifact = compile_module(bytes, enable_cancellation=true)
  let m = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    [FuncType([I32, I32], [I32])],
  )
  defer m.close()
  let ticks = Ref(0)
  let result = m.call_with_context_controlled(
    m.get_func(0).unwrap(),
    [5L, 9L],
    cancel=Some(() => {
      ticks.val += 1
      false
    }),
  )
  assert_true(ticks.val >= 5)
  assert_true(result is Completed([42L]))
}

///|
test "JIT compilation raises the validation diagnostic for decoded modules" {
  let invalid = @types.Module::simple([], [], [LocalGet(0)], "invalid_local")
  let events = []
  try
    compile_module_to_jit(invalid, debug=false, dump_on_trap=false, on_progress=fn(
      event,
    ) {
      events.push(event)
      None
    })
  catch {
    ValidationFailed(message) => {
      assert_true(message.contains("invalid local index"))
      guard events is [{ stage: Failed, message: Some(diagnostic), .. }] else {
        fail("expected one failure event")
      }
      assert_eq(diagnostic, message)
    }
    err => raise err
  } noraise {
    _ => fail("expected validation failure")
  }
}

///|
test "empty compile selection compiles every function and reports the same total" {
  let module_ = @core_wat.parse("(module (func) (func))")
  for (mask, count) in [([false, false], 2), ([true], 2), ([false, true], 1)] {
    let events = []
    let (artifact, _) = compile_module_to_jit(
      module_,
      debug=false,
      dump_on_trap=false,
      local_compile_mask=Some(mask),
      on_progress=fn(event) {
        events.push(event)
        None
      },
    )
    assert_eq(artifact.functions.length(), count)
    let done = events.last().unwrap()
    assert_true(done.stage is Done)
    assert_eq((done.total_funcs, done.compiled_funcs), (count, count))
  }
}

///|
fn skeleton_test_run_options(
  engine~ : Engine = Eager,
  formbt~ : Bool = false,
  invoke~ : String? = None,
  preloads~ : Array[String] = [],
  wasi_options~ : Array[String] = ["cli=n"],
  features~ : @validator.WasmFeatures = WasmFeatures(),
) -> RunOptions {
  {
    invoke,
    func_args: [],
    wasm_args: [],
    preloads,
    dirs: [],
    readonly_dirs: [],
    envs: [],
    wasi_options,
    debug: false,
    dump_on_trap: false,
    engine,
    enable_dwarf: false,
    explore_output: None,
    features,
    nan_canonicalization: false,
    formbt,
  }
}

///|
async test "CLI warm skeleton load skips Section-10 decoding, isolates compile_roots and formbt, and shares Eager/Tiered cache" {
  let root = @fs.tmpdir(prefix="wasmoon-cli-skeleton-cache-")
  defer (@fs.remove(root, recursive=true) catch { _ => () })
  let cache_dir = root + "/cache"
  let wasm_path = root + "/app.wasm"
  let mod_ = @core_wat.parse(
    (
      #|(module
      #|  (memory 1 4)
      #|  (table 1 funcref)
      #|  (func $helper (param i32) (result i32)
      #|    local.get 0
      #|    i32.const 10
      #|    i32.add)
      #|  (func (export "fast_path") (param i32) (result i32)
      #|    local.get 0
      #|    call $helper)
      #|  (func (export "alt_path") (param i32) (result i32)
      #|    local.get 0
      #|    i32.const 99
      #|    i32.add))
    ),
  )
  mod_.func_names.set(0, "helper_debug_name")
  let bytes = @encoder.encode_bytes(mod_)
  @fs.write_binary(wasm_path, bytes)
  let eager_opts = skeleton_test_run_options(engine=Eager)
  let formbt_opts = skeleton_test_run_options(engine=Eager, formbt=true)
  let tiered_opts = skeleton_test_run_options(engine=Tiered)

  // 1. Cold load misses `.cwasm` and falls back to full Section-10 decoding.
  let cold = load_run_module_input(
    wasm_path,
    eager_opts,
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(cold.cached_loaded is None, content="true")
  inspect(cold.cache_probed, content="true")
  inspect(cold.module_.codes.length(), content="3")

  // Populate the `.cwasm` cache entry for `fast_path` (only 2 of 3 functions reachable).
  inspect(@wasmoon_jit.ensure_jit_cache_dir(cache_dir), content="true")
  let entry_fast = find_exported_func_idx(cold.module_, "fast_path").unwrap()
  let compiled = @wasmoon_jit.load_or_compile_validated_jit(
    cold.validated,
    source_module=Some(bytes),
    instruction_sources=cold.sources,
    cache_dir=Some(cache_dir),
    actual_memory_max=Some(4),
    compile_roots=Some([entry_fast]),
    closed_table=use_closed_table(cold.module_, closed_store=true),
    skip_lookup=true,
  )
  inspect(compiled.cache_hit, content="false")
  inspect(compiled.write_result is Some(Ok(_)), content="true")
  inspect(compiled.loaded.verified().metadata.functions.length(), content="2")

  // 2. Warm Eager load hits the skeleton cache without decoding Section-10 bodies.
  let warm = load_run_module_input(
    wasm_path,
    eager_opts,
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(warm.cached_loaded is Some(_), content="true")
  inspect(warm.module_.codes.length(), content="0")
  inspect(warm.validated.declaration_snapshot().codes.length(), content="0")
  inspect(warm.sources.length(), content="0")
  inspect(warm.validated.jit_function_name(0), content="helper_debug_name")
  inspect(warm.validated.jit_function_name(entry_fast), content="fast_path")

  // Execute the warm-loaded artifact end-to-end against a fresh Store.
  let store = @runtime.Store()
  defer store.close()
  let instance = @executor.instantiate_validated_module_with_imports_unstarted(
    store,
    warm.validated,
    Imports(store),
  )
  let ctx = bind_loaded_artifact(
    warm.module_,
    instance,
    store,
    warm.cached_loaded.unwrap(),
    validated=Some(warm.validated),
  )
  defer ctx.close()
  inspect(
    ctx.call_core_func(store, instance, entry_fast, [I32(32)]) == [I32(42)],
    content="true",
  )

  // 3. Different `--invoke` root (`alt_path`) must miss the `fast_path` partial artifact.
  let alt_miss = load_run_module_input(
    wasm_path,
    eager_opts,
    preload=false,
    func_name="alt_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(alt_miss.cached_loaded is None, content="true")
  inspect(alt_miss.module_.codes.length(), content="3")

  // 4. `--formbt` must isolate its own `.cwasm` entry and hit skeleton fast path once populated.
  let formbt_miss = load_run_module_input(
    wasm_path,
    formbt_opts,
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(formbt_miss.cached_loaded is None, content="true")
  let compiled_formbt = @wasmoon_jit.load_or_compile_validated_jit(
    formbt_miss.validated,
    source_module=Some(bytes),
    instruction_sources=formbt_miss.sources,
    cache_dir=Some(cache_dir),
    actual_memory_max=Some(4),
    compile_roots=Some([entry_fast]),
    formbt=true,
    closed_table=use_closed_table(formbt_miss.module_, closed_store=true),
    skip_lookup=true,
  )
  inspect(compiled_formbt.write_result is Some(Ok(_)), content="true")
  let formbt_warm = load_run_module_input(
    wasm_path,
    formbt_opts,
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(formbt_warm.cached_loaded is Some(_), content="true")
  inspect(formbt_warm.module_.codes.length(), content="0")

  // 5. `--engine tiered` (with and without `--formbt`) reuses the matching
  //    prewarmed complete `.cwasm` image without decoding Section 10.
  let tiered_warm = load_run_module_input(
    wasm_path,
    tiered_opts,
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(tiered_warm.cached_loaded is Some(_), content="true")
  inspect(tiered_warm.module_.codes.length(), content="0")
  let tiered_formbt_warm = load_run_module_input(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, formbt=true),
    preload=false,
    func_name="fast_path",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(tiered_formbt_warm.cached_loaded is Some(_), content="true")
  inspect(tiered_formbt_warm.module_.codes.length(), content="0")

  // 6. Invalid Section-10 body still fails cold validation cleanly.
  let bad_path = root + "/bad_body.wasm"
  let bad_body_bytes = b"\x00asm\x01\x00\x00\x00\x01\x05\x01\x60\x00\x01\x7f\x03\x02\x01\x00\x07\x07\x01\x03bad\x00\x00\x0a\x06\x01\x04\x00\x42\x07\x0b"
  @fs.write_binary(bad_path, bad_body_bytes)
  let bad_rejected = try {
    load_run_module_input(
      bad_path,
      eager_opts,
      preload=false,
      func_name="bad",
      closed_store=true,
      run_metrics=None,
      cache_dir_override=Some(cache_dir),
    )
    |> ignore
    false
  } catch {
    ValidateFailed(_) => true
    _ => false
  }
  inspect(bad_rejected, content="true")
}

///|
async test "CLI warm cache covers --preload skeleton hits and preserves rewritten .cwasm hits on aliased mutable globals across Eager and Tiered" {
  let root = @fs.tmpdir(prefix="wasmoon-cli-preload-alias-cache-")
  defer (@fs.remove(root, recursive=true) catch { _ => () })
  let cache_dir = root + "/cache"
  let lib_path = root + "/lib.wasm"
  let main_path = root + "/main.wasm"

  // Preload module exports a single mutable global under two distinct export names
  // ("g1" and "g2") plus an exported helper function.
  let lib_bytes = @encoder.encode_bytes(
    @core_wat.parse(
      (
        #|(module
        #|  (global $shared (mut i32) (i32.const 10))
        #|  (export "g1" (global $shared))
        #|  (export "g2" (global $shared))
        #|  (func (export "bump")
        #|    global.get $shared
        #|    i32.const 5
        #|    i32.add
        #|    global.set $shared))
      ),
    ),
  )
  // Main module imports both "g1" and "g2" as mutable globals (aliasing the same
  // Store global address -> `has_aliased_mutable_globals_or_tags == true`) and
  // verifies write-through visibility across both imported indices + preload call.
  let main_bytes = @encoder.encode_bytes(
    @core_wat.parse(
      (
        #|(module
        #|  (import "lib" "g1" (global $a (mut i32)))
        #|  (import "lib" "g2" (global $b (mut i32)))
        #|  (import "lib" "bump" (func $bump))
        #|  (func (export "check")
        #|    i32.const 37
        #|    global.set $a
        #|    call $bump
        #|    global.get $b
        #|    i32.const 42
        #|    i32.ne
        #|    if
        #|      unreachable
        #|    end))
      ),
    ),
  )
  @fs.write_binary(lib_path, lib_bytes)
  @fs.write_binary(main_path, main_bytes)
  let preload_spec = "lib=\{lib_path}"

  // 1. Cold Eager run compiles both preload (unrewritten) and main (rewritten).
  let cold_hits : Array[(Bool, Bool)] = []
  let cold_status = run_with_options_in_cache(
    main_path,
    skeleton_test_run_options(engine=Eager, invoke=Some("check"), preloads=[
      preload_spec,
    ]),
    cache_dir_override=Some(cache_dir),
    on_cache_hit=Some((is_preload, hit) => cold_hits.push((is_preload, hit))),
  )
  inspect(cold_status, content="0")
  debug_inspect(cold_hits, content="[(true, false), (false, false)]")

  // Verify the preload module itself hits the zero-Section-10 skeleton fast path!
  let warm_preload = load_run_module_input(
    lib_path,
    skeleton_test_run_options(engine=Eager, invoke=Some("check"), preloads=[
      preload_spec,
    ]),
    preload=true,
    func_name="check",
    closed_store=false,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(warm_preload.cached_loaded is Some(_), content="true")
  inspect(warm_preload.module_.codes.length(), content="0")

  // 2. Warm Eager run hits skeleton cache on preload AND hits the rewritten `.cwasm` on main.
  let warm_eager_hits : Array[(Bool, Bool)] = []
  let warm_eager_status = run_with_options_in_cache(
    main_path,
    skeleton_test_run_options(engine=Eager, invoke=Some("check"), preloads=[
      preload_spec,
    ]),
    cache_dir_override=Some(cache_dir),
    on_cache_hit=Some((is_preload, hit) => {
      warm_eager_hits.push((is_preload, hit))
    }),
  )
  inspect(warm_eager_status, content="0")
  debug_inspect(warm_eager_hits, content="[(true, true), (false, true)]")

  // 3. Warm Tiered run hits skeleton cache on preload AND resets `cache_probed` on
  //    aliased mutable globals so `bind_cached_jit` hits the rewritten `.cwasm` on main!
  let warm_tiered_hits : Array[(Bool, Bool)] = []
  let warm_tiered_status = run_with_options_in_cache(
    main_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("check"), preloads=[
      preload_spec,
    ]),
    cache_dir_override=Some(cache_dir),
    on_cache_hit=Some((is_preload, hit) => {
      warm_tiered_hits.push((is_preload, hit))
    }),
  )
  inspect(warm_tiered_status, content="0")
  debug_inspect(warm_tiered_hits, content="[(true, true), (false, true)]")
}

///|
async test "cold Nova/Tiered skeleton load avoids Section-10 AST materialization and bind_cached_jit hits compile_roots .cwasm lazily" {
  let cache_dir = @fs.tmpdir(prefix="wasmoon-lazy-cwasm-")
  defer (@fs.remove(cache_dir, recursive=true) catch { _ => () })
  @fs.write_binary(cache_dir + "/v16-unrelated.cwasm", b"not-for-this-module")

  let wat =
    #|(module
    #|  (func $unused (result i32) i32.const 99)
    #|  (func $helper (result i32) i32.const 21)
    #|  (func (export "run") (result i32)
    #|    call $helper
    #|    call $helper
    #|    i32.add))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let wasm_path = cache_dir + "/lazy_cold.wasm"
  @fs.write_binary(wasm_path, bytes)

  let cold_nova = load_run_module_input(
    wasm_path,
    skeleton_test_run_options(engine=Nova, invoke=Some("run")),
    preload=false,
    func_name="run",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  assert_true(cold_nova.validated.has_lazy_bodies())
  assert_true(cold_nova.validated.function_effects() is None)

  let cold_tiered = load_run_module_input(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("run")),
    preload=false,
    func_name="run",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(cold_tiered.cached_loaded is None, content="true")
  inspect(cold_tiered.module_.codes.length(), content="0")
  inspect(cold_tiered.validated.has_lazy_bodies(), content="true")
  assert_true(cold_tiered.validated.function_effects() is Some(_))

  let evidence = cold_tiered.validated
  let decl_mod = cold_tiered.module_
  let store = @runtime.Store()
  defer store.close()
  let instance = @executor.instantiate_validated_module_with_imports_unstarted(
    store,
    evidence,
    Imports(store),
  )
  let missed = bind_cached_jit(
    decl_mod,
    evidence,
    instance,
    store,
    Some(bytes),
    cache_dir,
    closed_store=true,
    entry=Some(2),
  )
  inspect(missed is None, content="true")
  inspect(evidence.has_lazy_bodies(), content="true")

  // Populate the complete `compile_roots` .cwasm image and verify lazy
  // `bind_cached_jit` hits without materializing unused bodies or func_names.
  let eager_validated = validate_module_for_execution(
    @parser.parse_module(bytes),
  )
  let _ = @wasmoon_jit.load_or_compile_validated_jit(
    eager_validated,
    source_module=Some(bytes),
    instruction_sources=[],
    cache_dir=Some(cache_dir),
    compile_roots=Some([2]),
    closed_table=false,
  )
  let hit = bind_cached_jit(
    decl_mod,
    evidence,
    instance,
    store,
    Some(bytes),
    cache_dir,
    closed_store=true,
    entry=Some(2),
  )
  guard hit is Some(ctx) else { fail("expected complete .cwasm cache hit") }
  defer ctx.close()
  inspect(evidence.has_lazy_bodies(), content="true")
  inspect(decl_mod.func_names.is_empty(), content="true")
  inspect(ctx.jit_module.get_func(1).unwrap().name, content="helper")
  inspect(
    ctx.call_core_func(store, instance, 2, []) == [I32(42)],
    content="true",
  )
}

///|
async test "warm .cwasm.tiered persisted ModuleCacheSummary skips Section-10 scan, enforces body feature flags, and preserves summary across incremental promotions" {
  let cache_dir = @fs.tmpdir(prefix="wasmoon-tiered-summary-")
  defer (@fs.remove(cache_dir, recursive=true) catch { _ => () })

  // `$work1` uses sign-extension (`i32.extend8_s`) inside a loop (preventing leaf inlining)
  // and is called multiple times by `hot1` so it promotes at `osr_ordinal == 0` into `.cwasm.tiered`
  // on Run 1. `$work2` stays cold on Run 1 and promotes on Run 2.
  let wat =
    #|(module
    #|  (func $work1 (param $n i32) (result i32)
    #|    (local $i i32)
    #|    (local $acc i32)
    #|    (loop $L
    #|      local.get $i
    #|      i32.extend8_s
    #|      local.get $acc
    #|      i32.add
    #|      local.set $acc
    #|      local.get $i
    #|      i32.const 1
    #|      i32.add
    #|      local.tee $i
    #|      local.get $n
    #|      i32.lt_s
    #|      br_if $L)
    #|    local.get $acc)
    #|  (func $work2 (param $n i32) (result i32)
    #|    (local $i i32)
    #|    (local $acc i32)
    #|    (loop $L
    #|      local.get $acc
    #|      i32.const 3
    #|      i32.add
    #|      local.set $acc
    #|      local.get $i
    #|      i32.const 1
    #|      i32.add
    #|      local.tee $i
    #|      local.get $n
    #|      i32.lt_s
    #|      br_if $L)
    #|    local.get $acc)
    #|  (func (export "quick")
    #|    nop)
    #|  (func (export "hot1")
    #|    i32.const 8
    #|    call $work1
    #|    drop
    #|    i32.const 8
    #|    call $work1
    #|    drop
    #|    i32.const 8
    #|    call $work1
    #|    drop)
    #|  (func (export "hot2")
    #|    i32.const 8
    #|    call $work2
    #|    drop
    #|    i32.const 8
    #|    call $work2
    #|    drop
    #|    i32.const 8
    #|    call $work2
    #|    drop))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let wasm_path = cache_dir + "/tiered_summary.wasm"
  @fs.write_binary(wasm_path, bytes)

  // 1. Cold tiered run promotes `hot1` / `$leaf1` and flushes `.cwasm.tiered` with ModuleCacheSummary.
  let cold_status = run_with_options_in_cache(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("hot1")),
    cache_dir_override=Some(cache_dir),
    tier_budget=@core_jit.TEST_TIERED_BUDGET,
  )
  inspect(cold_status, content="0")
  let entries = @fs.readdir(cache_dir)
  inspect(entries.any(name => name.has_suffix(".cwasm.tiered")), content="true")

  // 2. Warm `load_run_module_input` hits `.cwasm.tiered` summary without eager Section-10 scan.
  let warm = load_run_module_input(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("quick")),
    preload=false,
    func_name="quick",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(warm.tiered_cached is Some(_), content="true")
  inspect(warm.cached_loaded is None, content="true")
  inspect(warm.module_.codes.length(), content="0")
  inspect(warm.validated.has_lazy_bodies(), content="true")
  // `scan_prevalidated_bodies` returns false when constructed via `from_trusted_cache_skeleton`,
  // confirming Section-10 bodies were not eagerly scanned during warm load.
  inspect(
    warm.validated.scan_prevalidated_bodies((_, _) => true),
    content="false",
  )
  inspect(
    warm.validated.cached_compilation_summary() is Some((u, _)) && u > 0L,
    content="true",
  )

  // 3. Disabling body-only `sign-extension` rejects the warm cache shortcut and surfaces
  //    the exact contextual DisabledFeature error from `hot1`.
  let no_sign_ext = @validator.WasmFeatures::resolve(sign_extension=false)
  let rejected = try {
    ignore(
      load_run_module_input(
        wasm_path,
        {
          ..skeleton_test_run_options(engine=Tiered, invoke=Some("quick")),
          features: no_sign_ext,
        },
        preload=false,
        func_name="quick",
        closed_store=true,
        run_metrics=None,
        cache_dir_override=Some(cache_dir),
      ),
    )
    ""
  } catch {
    ValidateFailed(msg) => msg
    LoadFailed(msg) => msg
    ReportPathIsPreload => "preload"
  }
  inspect(rejected.contains("sign-extension"), content="true")
  inspect(rejected.contains("I32Extend8S"), content="true")

  // 4. Incremental promotion of `hot2` / `$leaf2` on a warm `.cwasm.tiered` run succeeds and preserves
  //    `ModuleCacheSummary` when rewriting `.cwasm.tiered`.
  let warm_promote_status = run_with_options_in_cache(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("hot2")),
    cache_dir_override=Some(cache_dir),
    tier_budget=@core_jit.TEST_TIERED_BUDGET,
  )
  inspect(warm_promote_status, content="0")
  let after_merge = load_run_module_input(
    wasm_path,
    skeleton_test_run_options(engine=Tiered, invoke=Some("quick")),
    preload=false,
    func_name="quick",
    closed_store=true,
    run_metrics=None,
    cache_dir_override=Some(cache_dir),
  )
  inspect(after_merge.tiered_cached is Some(_), content="true")
}
