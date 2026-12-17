///|
fn bind_cached_jit_instance(
  validated : @validator.ValidatedModule,
  loaded : @wasmoon_jit.LoadedArtifact,
  store : @runtime.Store,
  imports : @runtime.Imports,
) -> (@runtime.ModuleInstance, @core_jit.JITModuleContext) raise {
  let instance = @executor.instantiate_validated_module_with_imports(
    store, validated, imports,
  )
  let decls = validated.declaration_snapshot()
  let readonly_signatures = @core_jit.build_validated_readonly_func_signatures(
    validated,
  )
  let explicit_names = @wasmoon_jit.build_explicit_jit_function_names(decls)
  let mask = instance.callable_function_mask()
  let jm = @jit.JITModule::load_with_import_resolver(
    loaded,
    [],
    @core_jit.jit_import_resolver(instance, store),
    start=validated.start(),
    name_resolver=Some(fn(idx) {
      match explicit_names.get(idx) {
        Some(name) => Some(name)
        None => validated.jit_function_name_opt(idx)
      }
    }),
    readonly_signatures=Some(readonly_signatures),
    callable_mask=if mask.is_empty() { None } else { Some(mask) },
  )
  let (ctx, _) = @core_jit.bind_owned_jit_module_context(
    decls,
    jm,
    instance,
    store,
    classify_suspension=_ => false,
    require_fiber_stack=true,
    use_subtype_indirect_check=true,
  )
  (instance, ctx)
}

///|
test "parse_module_skeleton defers Section-10 decoding and still validates lazy bodies" {
  let valid_mod = @wat.parse(
    (
      #|(module
      #|  (func $helper (param i32) (result i32)
      #|    local.get 0
      #|    i32.const 10
      #|    i32.add)
      #|  (func (export "calc") (param i32) (result i32)
      #|    local.get 0
      #|    call $helper))
    ),
  )
  let valid_bytes = @encoder.encode_bytes(valid_mod)
  let skeleton = @parser.parse_module_skeleton(valid_bytes)
  inspect(skeleton.local_function_count(), content="2")
  let validated = @validator.ValidatedModule::from_trusted_cache_declarations(
    skeleton.declarations(),
    index => Some(skeleton.decode_function_body(index)) catch { _ => None },
    lookup_name=Some(index => skeleton.lookup_function_name(index)),
    decode_all_names=Some(() => skeleton.decode_all_function_names()),
  )
  // Declaration snapshot deliberately leaves Section-10 bodies empty until needed.
  inspect(validated.declaration_snapshot().codes.length(), content="0")
  let store = @runtime.Store()
  defer store.close()
  let instance = @executor.instantiate_validated_module_with_imports(
    store,
    validated,
    Imports(store),
  )
  let result = @executor.call_exported_func(store, instance, "calc", [I32(32)])
  inspect(result == [I32(42)], content="true")

  // Craft a binary with valid declarations `(func (export "bad") (result i32))`
  // whose Section-10 body pushes `i64.const 7` instead of `i32`.
  let bad_body_bytes = b"\x00asm\x01\x00\x00\x00\x01\x05\x01\x60\x00\x01\x7f\x03\x02\x01\x00\x07\x07\x01\x03bad\x00\x00\x0a\x06\x01\x04\x00\x42\x07\x0b"
  let bad_skeleton = @parser.parse_module_skeleton(bad_body_bytes)
  let lazy_bad = @validator.ValidatedModule::from_trusted_cache_declarations(
    bad_skeleton.declarations(),
    index => Some(bad_skeleton.decode_function_body(index)) catch { _ => None },
  )
  inspect(lazy_bad.function(0) is None, content="true")

  let bad_store = @runtime.Store()
  defer bad_store.close()
  let bad_inst = @executor.instantiate_validated_module_with_imports(
    bad_store,
    lazy_bad,
    Imports(bad_store),
  )
  let rejected_interp = try {
    @executor.call_exported_func(bad_store, bad_inst, "bad", []) |> ignore
    false
  } catch {
    InvalidModule(_) | UndefinedElement => true
    _ => false
  }
  inspect(rejected_interp, content="true")
}

///|
async test "load_or_compile_binary_jit skips Section 10 on hits and enforces bytes and WasmFeatures" {
  let root = @async_fs.tmpdir(prefix="wasmoon-binary-cache-policy-")
  defer @async_fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"

  let bulk_mod = @wat.parse(
    (
      #|(module
      #|  (memory 1)
      #|  (func (export "fill") (result i32)
      #|    i32.const 0
      #|    i32.const 33
      #|    i32.const 4
      #|    memory.fill
      #|    i32.const 0
      #|    i32.load8_u))
    ),
  )
  let bulk_bytes = @encoder.encode_bytes(bulk_mod)

  // Cold miss compiles and populates the v15 `.cwasm` entry.
  let cold = @wasmoon_jit.load_or_compile_binary_jit(
    bulk_bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(cold.cache_hit, content="false")

  // Warm hit skips Section-10 decoding (`declaration_snapshot().codes` is empty)
  // and executes identically.
  let warm = @wasmoon_jit.load_or_compile_binary_jit(
    bulk_bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(warm.cache_hit, content="true")
  inspect(warm.validated.declaration_snapshot().codes.length(), content="0")
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (inst, ctx) = bind_cached_jit_instance(
    warm.validated,
    warm.loaded,
    store,
    Imports(store),
  )
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, inst, 0, []), [I32(33)])

  // Disabling bulk-memory on the exact same Wasm bytes and cache directory must
  // miss the `bulk_memory=true` artifact and reject `memory.fill` during validation.
  let no_bulk = @validator.WasmFeatures(bulk_memory=false)
  let rejected_policy = try {
    @wasmoon_jit.load_or_compile_binary_jit(
      bulk_bytes,
      cache_dir=Some(cache_dir),
      opt_level=2,
      features=no_bulk,
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  inspect(rejected_policy, content="true")

  // Changing the Wasm input bytes must also miss the existing cache entry.
  let updated_bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module
        #|  (func (export "lane") (result i32)
        #|    i32.const 99))
      ),
    ),
  )
  let updated = @wasmoon_jit.load_or_compile_binary_jit(
    updated_bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(updated.cache_hit, content="false")
}

///|
async test "load_or_compile_binary_jit recovers from corrupted v15 cache files" {
  let root = @async_fs.tmpdir(prefix="wasmoon-binary-cache-corrupt-")
  defer @async_fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"

  let bytes = @encoder.encode_bytes(
    @wat.parse("(module (func (export \"answer\") (result i32) i32.const 77))"),
  )
  let first = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(first.cache_hit, content="false")

  let entries = @async_fs.readdir(cache_dir)
  let cwasm_names = entries.filter(name => name.has_suffix(".cwasm"))
  inspect(cwasm_names.length(), content="1")
  let cwasm_path = cache_dir + "/" + cwasm_names[0]

  // 1. Truncate right inside the cold diagnostic section (`hot_metadata_size + 1`).
  let valid_cwasm = @async_fs.read_binary(cwasm_path)
  let hot_size = valid_cwasm[8].to_int() |
    (valid_cwasm[9].to_int() << 8) |
    (valid_cwasm[10].to_int() << 16) |
    (valid_cwasm[11].to_int() << 24)
  inspect(hot_size > 12 && hot_size + 1 < valid_cwasm.length(), content="true")
  @async_fs.remove(cwasm_path)
  @async_fs.write_binary(cwasm_path, valid_cwasm[:hot_size + 1].to_owned())
  let recovered_cold = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(recovered_cold.cache_hit, content="false")

  // 2. Corrupt the cached `.cwasm` header/hot metadata directly.
  @async_fs.remove(cwasm_path)
  @async_fs.write_binary(cwasm_path, b"cwas\x0f\x00\x00\x00\xff\xff")
  let recovered = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(recovered.cache_hit, content="false")
  let warm_again = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(warm_again.cache_hit, content="true")
}

///|
async test "warm cached artifact isolates instances, activates private funcrefs, and preserves lazy cold trap offsets" {
  let root = @async_fs.tmpdir(prefix="wasmoon-binary-cache-multi-")
  defer @async_fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"

  let module_wat =
    #|(module
    #|  (type $f (func (result i32)))
    #|  (import "env" "seed" (func $seed (result i32)))
    #|  (memory (export "mem") 1)
    #|  (global $g (mut i32) (i32.const 5))
    #|  (table 1 funcref)
    #|  (func $pub_one (type $f)
    #|    call $seed
    #|    global.get $g
    #|    i32.add)
    #|  (func $priv_bonus (type $f)
    #|    i32.const 0
    #|    i32.load
    #|    i32.const 1000
    #|    i32.add)
    #|  (func $priv_bad (result i64)
    #|    i64.const 9)
    #|  (elem (i32.const 0) func $pub_one)
    #|  (func (export "mutate") (param i32 i32)
    #|    local.get 0
    #|    global.set $g
    #|    i32.const 0
    #|    local.get 1
    #|    i32.store)
    #|  (func (export "dispatch") (result i32)
    #|    i32.const 0
    #|    call_indirect (type $f)))
  let bytes = @encoder.encode_bytes(@wat.parse(module_wat))
  let _ = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  let warm = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(warm.cache_hit, content="true")

  let seed_sig : @types.FuncType = { params: [], results: [I32], }
  let store1 = @runtime.Store::with_c_heap()
  defer store1.close()
  let host1 = store1.alloc_host_func(
    fn(_args) { [I32(100)] },
    func_type=seed_sig,
  )
  let imports1 = @runtime.Imports(store1)
  imports1.add_func("env", "seed", host1)
  let (inst1, ctx1) = bind_cached_jit_instance(
    warm.validated,
    warm.loaded,
    store1,
    imports1,
  )
  defer ctx1.close()

  let store2 = @runtime.Store::with_c_heap()
  defer store2.close()
  let host2 = store2.alloc_host_func(
    fn(_args) { [I32(200)] },
    func_type=seed_sig,
  )
  let imports2 = @runtime.Imports(store2)
  imports2.add_func("env", "seed", host2)
  let (inst2, ctx2) = bind_cached_jit_instance(
    warm.validated,
    warm.loaded,
    store2,
    imports2,
  )
  defer ctx2.close()

  // Initial state uses each instance's own host import + initial global 5.
  // Function indices: 0=$seed, 1=$pub_one, 2=$priv_bonus, 3=$priv_bad, 4=mutate, 5=dispatch
  assert_eq(ctx1.call_core_func(store1, inst1, 5, []), [I32(105)])
  assert_eq(ctx2.call_core_func(store2, inst2, 5, []), [I32(205)])

  // Mutate global and linear memory in instance 1; instance 2 stays untouched.
  assert_eq(ctx1.call_core_func(store1, inst1, 4, [I32(50), I32(77)]), [])
  assert_eq(ctx1.call_core_func(store1, inst1, 5, []), [I32(150)])
  assert_eq(ctx2.call_core_func(store2, inst2, 5, []), [I32(205)])

  // Dynamically write private unexported `$priv_bonus` (index 2) into instance 1's
  // table; instance 2's table still dispatches `$pub_one`.
  let table1 = store1.get_table(inst1.table_addrs[0])
  table1.set(0, FuncRef(inst1.func_addrs[2]))
  assert_eq(ctx1.call_core_func(store1, inst1, 5, []), [I32(1077)])
  assert_eq(ctx2.call_core_func(store2, inst2, 5, []), [I32(205)])

  // Incompatible private `$priv_bad` (index 3) still traps with indirect type mismatch.
  table1.set(0, FuncRef(inst1.func_addrs[3]))
  let mismatch = try {
    ctx1.call_core_func(store1, inst1, 5, []) |> ignore
    ""
  } catch {
    Trap(_, message) => message
    err => err.to_string()
  }
  inspect(mismatch, content="indirect call type mismatch")

  // Verify lazy cold `SourceSite` decoding on a mapped v15 `.cwasm` cache hit
  // preserves exact `wasm_offset` and `@O2` inlined caller stack frames.
  let trap_binary = b"\x00asm\x01\x00\x00\x00\x00\x06\x01x\x00\x00\x00\x00\x01\x08\x02\x60\x00\x00\x60\x00\x01\x7f\x03\x03\x02\x00\x01\x07\x07\x01\x03run\x00\x01\x0a\x0d\x02\x04\x80\x00\x00\x0b\x06\x00\x10\x00\x41\x07\x0b"
  let _ = @wasmoon_jit.load_or_compile_binary_jit(
    trap_binary,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  let warm_trap = @wasmoon_jit.load_or_compile_binary_jit(
    trap_binary,
    cache_dir=Some(cache_dir),
    opt_level=2,
  )
  inspect(warm_trap.cache_hit, content="true")
  let trap_store = @runtime.Store::with_c_heap()
  defer trap_store.close()
  let (trap_inst, trap_ctx) = bind_cached_jit_instance(
    warm_trap.validated,
    warm_trap.loaded,
    trap_store,
    Imports(trap_store),
  )
  defer trap_ctx.close()
  try trap_ctx.call_core_func(trap_store, trap_inst, 1, []) catch {
    Trap(_, _) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("expected unreachable trap")
  }
  let report = trap_ctx.jit_module.get_last_trap_report().unwrap()
  assert_eq(report.wasm_func_idx, Some(0))
  assert_eq(report.wasm_offset, Some(46L))
  assert_eq(report.wasm_frames.map(f => f.func_idx), [0, 1])
  assert_eq(report.wasm_frames.map(f => f.wasm_offset), [Some(46L), Some(50L)])
}
