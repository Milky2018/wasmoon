///|
let test_run_options : RunOptions = {
  invoke: None,
  func_args: [],
  wasm_args: [],
  preloads: [],
  dirs: [],
  readonly_dirs: [],
  envs: [],
  wasi_options: [],
  debug: false,
  dump_on_trap: false,
  engine: Eager,
  enable_dwarf: false,
  explore_output: None,
  features: WasmFeatures(),
  nan_canonicalization: false,
  formbt: false,
}

///|
async test "CLI entry preserves Store function identities and abstract array results" {
  let code = @core_wat.parse(
    (
      #|(module
      #| (type $a (array (mut i32)))
      #| (func $f)
      #| (elem declare func $f)
      #| (func (export "run") (result funcref anyref v128)
      #|   ref.func $f
      #|   i32.const 7 i32.const 2 array.new $a
      #|   v128.const i64x2 1 2))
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
  let validated = validate_module_for_execution(code)
  let index = find_exported_func_idx(code, "run").unwrap()
  let ctx = compile_eager_main(
    code,
    validated,
    instance,
    store,
    Some(index),
    debug=false,
    dump_on_trap=false,
    None,
    None,
    [],
  )
  defer ctx.close()
  let results = ctx.call_core_func(store, instance, index, [])
  assert_eq(results.length(), 3)
  assert_eq(results[0], FuncRef(instance.func_addrs[0]))
  guard results[1] is ArrayRef(reference) else {
    fail("abstract array result lost its object kind")
  }
  assert_eq(store.array_get(reference, 1), I32(7))
  assert_eq(results[2], V128(@types.int64_pair_to_v128_le(1L, 2L)))
}

///|
async test "CLI eager engine invokes the default entry and aliases by export name" {
  let path = @test_fs.temp_dir() + "/wasmoon-named-entry-\{@env.now()}.wat"
  @fs.write_text(
    path,
    (
      #|(module
      #|  (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
      #|  (func $moonbit_entry (export "_start") (export "run")
      #|    i32.const 23 call $exit))
    ),
  )
  defer (@fs.remove(path) catch { _ => () })
  for invoke in [None, Some("run")] {
    assert_eq(run_with_options(path, { ..test_run_options, invoke, }), 23)
  }
}

///|
async test "CLI main module uses aliases of the same preloaded global" {
  let dir = @fs.tmpdir(prefix="wasmoon-preload-alias-")
  defer @fs.remove(dir, recursive=true)
  let provider = dir + "/provider.wat"
  let main = dir + "/main.wat"
  @fs.write_text(
    provider,
    (
      #|(module (global (export "a") (export "b") (mut i32) (i32.const 1)))
    ),
  )
  @fs.write_text(
    main,
    (
      #|(module
      #| (import "p" "a" (global $a (mut i32)))
      #| (import "p" "b" (global $b (mut i32)))
      #| (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
      #| (func (export "_start") i32.const 23 global.set $a global.get $b call $exit))
    ),
  )
  assert_eq(
    run_with_options(main, { ..test_run_options, preloads: ["p=\{provider}"], }),
    23,
  )
}

///|
async test "CLI preserves distinct import types for aliases of an immutable global" {
  let dir = @fs.tmpdir(prefix="wasmoon-preload-alias-")
  defer @fs.remove(dir, recursive=true)
  let provider = dir + "/provider.wat"
  let main = dir + "/main.wat"
  @fs.write_text(
    provider,
    (
      #|(module (global (export "a") (export "b") (ref i31) (ref.i31 (i32.const 7))))
    ),
  )
  @fs.write_text(
    main,
    (
      #|(module
      #| (import "p" "a" (global $a anyref))
      #| (import "p" "b" (global $b (ref i31)))
      #| (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
      #| (func (export "_start") global.get $b i31.get_s call $exit))
    ),
  )
  for engine in [Engine::Interp, Eager, Tiered] {
    assert_eq(
      run_with_options(main, {
        ..test_run_options,
        preloads: ["p=\{provider}"],
        engine,
      }),
      7,
    )
  }
}
