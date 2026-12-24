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
    readonly_signatures,
    @core_jit.jit_import_resolver(instance, store),
    start=validated.start(),
    name_resolver=Some(fn(idx) {
      match explicit_names.get(idx) {
        Some(name) => Some(name)
        None => validated.jit_function_name_opt(idx)
      }
    }),
    callable_mask=if mask.is_empty() { None } else { Some(mask) },
    resource_budget=store.resource_budget,
  )
  let (ctx, _) = @core_jit.bind_owned_jit_module_context(
    decls,
    jm,
    instance,
    store,
    classify_suspension=_ => false,
    require_fiber_stack=true,
  )
  (instance, ctx)
}

///|
test "parse_module_skeleton detaches declarations, enforces ParseLimits, and rejects invalid lazy bodies" {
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

  // Mutating a returned declaration snapshot must not alias internal skeleton state.
  let mutated_decls = skeleton.declarations()
  mutated_decls.funcs.clear()
  mutated_decls.types.clear()
  inspect(skeleton.declarations().funcs.length(), content="2")

  let validated = @validator.ValidatedModule::from_trusted_cache_skeleton(
    skeleton,
  )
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

  // `ParseLimits` passed to `parse_module_skeleton` must remain active on lazy body decode.
  let nested_bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module
        #|  (func (export "nested") (result i32)
        #|    block (result i32)
        #|      block (result i32)
        #|        block (result i32)
        #|          i32.const 7
        #|        end
        #|      end
        #|    end))
      ),
    ),
  )
  let depth_limited = @parser.parse_module_skeleton(nested_bytes, limits={
    max_input_bytes: 65536L,
    max_work: 65536L,
    max_depth: 1,
  })
  let depth_rejected = try {
    depth_limited.decode_function_body(0) |> ignore
    false
  } catch {
    err => err.is_resource_exhaustion()
  }
  inspect(depth_rejected, content="true")

  // Valid declarations `(func (export "bad") (result i32))` with an invalid
  // Section-10 body (`i64.const 7`) must fail `function()`, `try_snapshot()`,
  // and raise `InvalidModule` (never `abort` or `UndefinedElement`) in interpreter execution.
  let bad_body_bytes = b"\x00asm\x01\x00\x00\x00\x01\x05\x01\x60\x00\x01\x7f\x03\x02\x01\x00\x07\x07\x01\x03bad\x00\x00\x0a\x06\x01\x04\x00\x42\x07\x0b"
  let bad_skeleton = @parser.parse_module_skeleton(bad_body_bytes)
  let lazy_bad = @validator.ValidatedModule::from_trusted_cache_skeleton(
    bad_skeleton,
  )
  inspect(lazy_bad.function(0) is None, content="true")
  let try_snapshot_rejected = try {
    lazy_bad.try_snapshot() |> ignore
    false
  } catch {
    _ => true
  }
  inspect(try_snapshot_rejected, content="true")
  inspect(lazy_bad.snapshot().codes.length(), content="0")

  let bad_store = @runtime.Store()
  defer bad_store.close()
  let bad_inst = @executor.instantiate_validated_module_with_imports(
    bad_store,
    lazy_bad,
    Imports(bad_store),
  )
  let rejected_interp = try {
    @executor.call_exported_func(bad_store, bad_inst, "bad", []) |> ignore
    "accepted"
  } catch {
    InvalidModule(_) => "invalid_module"
    other => other.to_string()
  }
  inspect(rejected_interp, content="invalid_module")
}

///|
async test "load_or_compile_binary_jit shares compatible feature policies and rejects disabled Section-10 features" {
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

  // Cold miss compiles under default policy (`gc=true`, `bulk_memory=true`).
  let cold = @wasmoon_jit.ValidatedJITInput::load_or_compile_bytes(
    bulk_bytes,
    cache_dir~,
  )
  inspect(cold.cache_hit, content="false")

  // Disabling an UNUSED proposal (`gc=false`) on this non-GC module must STILL
  // hit the existing `.cwasm` cache entry without recompiling.
  let no_gc = @validator.WasmFeatures::resolve(gc=false)
  let compatible_hit = @wasmoon_jit.load_or_compile_binary_jit(
    bulk_bytes,
    cache_dir=Some(cache_dir),
    features=no_gc,
  )
  inspect(compatible_hit.cache_hit, content="true")
  inspect(
    compatible_hit.validated.declaration_snapshot().codes.length(),
    content="0",
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (inst, ctx) = bind_cached_jit_instance(
    compatible_hit.validated,
    compatible_hit.loaded,
    store,
    Imports(store),
  )
  defer ctx.close()
  inspect(ctx.call_core_func(store, inst, 0, []) == [I32(33)], content="true")

  // Disabling a USED Section-10 proposal (`bulk_memory=false`) on the exact same
  // bytes and cache directory must reject the cached summary, validate Section 10,
  // raise the expected error, and leave the default `.cwasm` intact.
  let no_bulk = @validator.WasmFeatures(bulk_memory=false)
  let rejected_policy = try {
    @wasmoon_jit.load_or_compile_binary_jit(
      bulk_bytes,
      cache_dir=Some(cache_dir),
      features=no_bulk,
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  inspect(rejected_policy, content="true")
  let still_warm = @wasmoon_jit.load_or_compile_binary_jit(
    bulk_bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(still_warm.cache_hit, content="true")

  // Changing the Wasm input bytes must miss the existing cache entry.
  let updated_bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module
        #|  (func (export "fill") (result i32)
        #|    i32.const 99))
      ),
    ),
  )
  let updated = @wasmoon_jit.load_or_compile_binary_jit(
    updated_bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(updated.cache_hit, content="false")
}

///|
async test "v16 cache verifies in-place cold diagnostic corruption and lazily materializes mapped traps and unwind" {
  let root = @async_fs.tmpdir(prefix="wasmoon-binary-cache-corrupt-")
  defer @async_fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"

  let bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module
        #|  (func (export "div") (param i32 i32) (result i32)
        #|    local.get 0
        #|    local.get 1
        #|    i32.div_s))
      ),
    ),
  )
  let first = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(first.cache_hit, content="false")

  // Warm mapped hit must still materialize non-empty `traps` and `code_objects()` on demand.
  let warm = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(warm.cache_hit, content="true")
  let verified = warm.loaded.verified()
  let valid_digest_check : Result[Unit, Error] = Ok(
    verified.verify_cold_diagnostics(),
  ) catch {
    err => Err(err)
  }
  inspect(valid_digest_check is Ok(_), content="true")
  inspect(verified.code_objects()[0].traps().length() > 0, content="true")
  let installed = @wasmoon_jit.JitCodeInstaller(_ => None).install(verified)
  defer installed.release()
  inspect(installed.functions()[0].traps().length() > 0, content="true")
  inspect(installed.functions()[0].sources().length() > 0, content="true")

  let entries = @async_fs.readdir(cache_dir)
  let cwasm_names = entries.filter(name => name.has_suffix(".cwasm"))
  inspect(cwasm_names.length(), content="1")
  let cwasm_path = cache_dir + "/" + cwasm_names[0]
  let valid_cwasm = @async_fs.read_binary(cwasm_path)
  let hot_size = valid_cwasm[8].to_int() |
    (valid_cwasm[9].to_int() << 8) |
    (valid_cwasm[10].to_int() << 16) |
    (valid_cwasm[11].to_int() << 24)
  inspect(hot_size > 12 && hot_size + 4 < valid_cwasm.length(), content="true")

  // 1. In-place single-byte bit flip inside the cold diagnostic section
  //    (same file size, untouched hot header) keeps normal startup cold-free
  //    but fails lazy SHA-256 cold digest verification before any cold slice
  //    is decoded or trusted.
  let flipped : Array[Byte] = valid_cwasm.to_array()
  flipped[hot_size + 2] = (flipped[hot_size + 2].to_int() ^ 0xFF).to_byte()
  @async_fs.remove(cwasm_path)
  @async_fs.write_binary(cwasm_path, Bytes::from_array(flipped))
  let mapped_flipped = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(mapped_flipped.cache_hit, content="true")
  let flipped_verified = mapped_flipped.loaded.verified()
  let flipped_digest_check = try {
    flipped_verified.verify_cold_diagnostics()
    "ok"
  } catch {
    err => "\{Repr(err)}"
  }
  inspect(
    flipped_digest_check.contains("cold diagnostic digest mismatch"),
    content="true",
  )
  let flipped_installed = @wasmoon_jit.JitCodeInstaller(_ => None).install(
    flipped_verified,
  )
  defer flipped_installed.release()
  inspect(flipped_installed.functions()[0].traps().length(), content="0")
  inspect(flipped_installed.functions()[0].sources().length(), content="0")

  // 2. Truncate right inside the cold diagnostic section (`hot_size + 1`).
  @async_fs.remove(cwasm_path)
  @async_fs.write_binary(cwasm_path, valid_cwasm[:hot_size + 1].to_owned())
  let recovered_truncated = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(recovered_truncated.cache_hit, content="false")

  // 3. Corrupt the 12-byte header / hot metadata directly.
  @async_fs.remove(cwasm_path)
  @async_fs.write_binary(cwasm_path, b"cwas\x0f\x00\x00\x00\xff\xff")
  let recovered_hot = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(recovered_hot.cache_hit, content="false")
  let warm_again = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(warm_again.cache_hit, content="true")
}

///|
async test "warm cached artifact isolates instances, charges ResourceBudget on lazy private funcrefs, and preserves inlined trap offsets" {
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
  )
  let warm = @wasmoon_jit.load_or_compile_binary_jit(
    bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(warm.cache_hit, content="true")

  let seed_sig : @types.FuncType = { params: [], results: [I32], }
  let budget1 = @runtime.ResourceBudget::new()
  let store1 = @runtime.Store::with_c_heap(resource_budget=Some(budget1))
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
  // `ResourceBudget` admitted `CompilationUnits` from the persisted v16 summary
  // without forcing eager Section-10 decoding on `warm.validated`.
  inspect(budget1.used(CompilationUnits) > 0L, content="true")
  inspect(warm.validated.declaration_snapshot().codes.length(), content="0")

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

  // Function indices: 0=$seed, 1=$pub_one, 2=$priv_bonus, 3=$priv_bad, 4=mutate, 5=dispatch
  inspect(
    ctx1.call_core_func(store1, inst1, 5, []) == [I32(105)],
    content="true",
  )
  inspect(
    ctx2.call_core_func(store2, inst2, 5, []) == [I32(205)],
    content="true",
  )

  // Mutate global and linear memory in instance 1; instance 2 stays untouched.
  inspect(
    ctx1.call_core_func(store1, inst1, 4, [I32(50), I32(77)]) == [],
    content="true",
  )
  inspect(
    ctx1.call_core_func(store1, inst1, 5, []) == [I32(150)],
    content="true",
  )
  inspect(
    ctx2.call_core_func(store2, inst2, 5, []) == [I32(205)],
    content="true",
  )

  // Dynamically write private unexported `$priv_bonus` (index 2) into instance 1's
  // table and verify lazy trampoline installation charges `CodeBytes` to `budget1`.
  let code_before_lazy = budget1.used(CodeBytes)
  let table1 = store1.get_table(inst1.table_addrs[0])
  table1.set(0, FuncRef(inst1.func_addrs[2]))
  inspect(budget1.used(CodeBytes) > code_before_lazy, content="true")
  inspect(
    ctx1.call_core_func(store1, inst1, 5, []) == [I32(1077)],
    content="true",
  )
  inspect(
    ctx2.call_core_func(store2, inst2, 5, []) == [I32(205)],
    content="true",
  )

  // Incompatible private `$priv_bad` (index 3) traps with indirect type mismatch.
  table1.set(0, FuncRef(inst1.func_addrs[3]))
  let mismatch = try {
    ctx1.call_core_func(store1, inst1, 5, []) |> ignore
    ""
  } catch {
    Trap(_, message) => message
    err => err.to_string()
  }
  inspect(mismatch, content="indirect call type mismatch")

  // Closing `ctx1` and `store1` must release all `CodeBytes` reservations,
  // including lazily bound private funcref trampolines.
  ctx1.close()
  store1.close()
  inspect(budget1.used(CodeBytes), content="0")

  // Verify lazy cold `SourceSite` decoding on a mapped v16 `.cwasm` cache hit
  // preserves exact `wasm_offset` and inlined caller stack frames.
  let trap_binary = b"\x00asm\x01\x00\x00\x00\x00\x06\x01x\x00\x00\x00\x00\x01\x08\x02\x60\x00\x00\x60\x00\x01\x7f\x03\x03\x02\x00\x01\x07\x07\x01\x03run\x00\x01\x0a\x0d\x02\x04\x80\x00\x00\x0b\x06\x00\x10\x00\x41\x07\x0b"
  let _ = @wasmoon_jit.load_or_compile_binary_jit(
    trap_binary,
    cache_dir=Some(cache_dir),
  )
  let warm_trap = @wasmoon_jit.load_or_compile_binary_jit(
    trap_binary,
    cache_dir=Some(cache_dir),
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
  debug_inspect(report.wasm_func_idx, content="Some(0)")
  debug_inspect(report.wasm_offset, content="Some(46)")
  debug_inspect(report.wasm_frames.map(f => f.func_idx), content="[0, 1]")
  debug_inspect(
    report.wasm_frames.map(f => f.wasm_offset),
    content="[Some(46), Some(50)]",
  )
}

///|
async test "warm cached WasmGC module preserves safepoint GC survival and activates private CHeap funcrefs" {
  let root = @async_fs.tmpdir(prefix="wasmoon-binary-cache-gc-")
  defer @async_fs.remove(root, recursive=true)
  let cache_dir = root + "/cache"

  let gc_wat =
    #|(module
    #|  (type $fn (func (param i32) (result i32)))
    #|  (type $box (struct (field i32) (field (ref null $fn))))
    #|  (import "env" "force_gc" (func $force_gc))
    #|  (func $priv_triple (type $fn)
    #|    local.get 0
    #|    i32.const 3
    #|    i32.mul)
    #|  (func (export "alloc_and_collect") (param i32) (result i32)
    #|    (local $held (ref $box))
    #|    local.get 0
    #|    ref.null $fn
    #|    struct.new $box
    #|    local.set $held
    #|    call $force_gc
    #|    local.get $held
    #|    struct.get $box 0)
    #|  (func (export "invoke_box") (param (ref $box)) (result i32)
    #|    local.get 0
    #|    struct.get $box 0
    #|    local.get 0
    #|    struct.get $box 1
    #|    ref.as_non_null
    #|    call_ref $fn))
  let gc_bytes = @encoder.encode_bytes(@wat.parse(gc_wat))
  let _ = @wasmoon_jit.load_or_compile_binary_jit(
    gc_bytes,
    cache_dir=Some(cache_dir),
  )
  let warm = @wasmoon_jit.load_or_compile_binary_jit(
    gc_bytes,
    cache_dir=Some(cache_dir),
  )
  inspect(warm.cache_hit, content="true")
  inspect(warm.validated.declares_gc_objects(), content="true")

  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let gc_host = store.alloc_host_func(
    fn(_args) {
      store.collect_garbage() |> ignore
      []
    },
    func_type={ params: [], results: [], },
  )
  let imports = @runtime.Imports(store)
  imports.add_func("env", "force_gc", gc_host)
  let (inst, ctx) = bind_cached_jit_instance(
    warm.validated,
    warm.loaded,
    store,
    imports,
  )
  defer ctx.close()

  // Function indices: 0=$force_gc, 1=$priv_triple, 2=alloc_and_collect, 3=invoke_box
  // 1. Live stack GC root `$held` survives host-triggered `collect_garbage()` at the call safepoint.
  inspect(
    ctx.call_core_func(store, inst, 2, [I32(91)]) == [I32(91)],
    content="true",
  )

  // 2. Host allocates a native CHeap `$box` (type index 1) containing private
  //    unexported `$priv_triple` (`inst.func_addrs[1]`), triggers GC with the
  //    struct rooted, and invokes `$priv_triple` via `call_ref $fn`.
  let box_ref = store.alloc_struct(
    1,
    [I32(14), FuncRef(inst.func_addrs[1])],
    instance=inst,
  )
  store.collect_garbage(additional_roots=[StructRef(box_ref)]) |> ignore
  inspect(
    ctx.call_core_func(store, inst, 3, [StructRef(box_ref)]) == [I32(42)],
    content="true",
  )
}

///|
async test "load_or_compile_binary_jit fast-fails declaration validation before decoding over-budget Section-10 bodies on cold miss" {
  let gc_nested_bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module
        #|  (type $s (struct (field i32)))
        #|  (func (export "nested") (result i32)
        #|    block (result i32)
        #|      block (result i32)
        #|        block (result i32)
        #|          i32.const 1
        #|        end
        #|      end
        #|    end))
      ),
    ),
  )
  let outcome = try {
    @wasmoon_jit.load_or_compile_binary_jit(
      gc_nested_bytes,
      cache_dir=None,
      features=@validator.WasmFeatures::resolve(gc=false),
      parse_limits={ max_input_bytes: 65536L, max_work: 65536L, max_depth: 1, },
    )
    |> ignore
    "accepted"
  } catch {
    @validator.ValidationError::DisabledFeature(feature, _) =>
      "validation_disabled:\{feature}"
    other => "other:\{other}"
  }
  inspect(outcome, content="validation_disabled:gc")
}
