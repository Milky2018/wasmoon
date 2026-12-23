///|
test "native function references retain closed owner code until Store retirement" {
  let linker = @runtime.Linker()
  let store = linker.get_store()
  store.enable_c_heap()
  let owner_module = @wat.parse(
    (
      #|(module
      #|  (type $get (func (result i32)))
      #|  (global (export "value") (mut i32) (i32.const 11))
      #|  (table (export "table") 1 funcref)
      #|  (func $get (type $get) (result i32)
      #|    global.get 0 i32.const 1 i32.add global.set 0 global.get 0)
      #|  (elem (i32.const 0) $get))
    ),
  )
  let owner = @executor.instantiate_with_linker(linker, "owner", owner_module)
  let owner_code = prepare_async_jit_context(owner_module, owner, store)
  let caller_module = @wat.parse(
    (
      #|(module
      #|  (type $get (func (result i32)))
      #|  (import "owner" "table" (table 1 funcref))
      #|  (import "owner" "value" (global (mut i32)))
      #|  (func (export "call") (result i32)
      #|    global.get 0 i32.const 10 i32.add global.set 0
      #|    i32.const 0 call_indirect (type $get)))
    ),
  )
  let caller = @executor.instantiate_with_linker(
    linker, "caller", caller_module,
  )
  let caller_code = prepare_async_jit_context(caller_module, caller, store)
  owner_code.close()
  debug_inspect(
    caller_code.call_core_func(store, caller, 0, []),
    content="[I32(22)]",
  )
  inspect(store.get_global(owner.global_addrs[0]).get(), content="I32(22)")
  store.get_global(owner.global_addrs[0]).set(I32(100))
  debug_inspect(
    caller_code.call_core_func(store, caller, 0, []),
    content="[I32(111)]",
  )
  caller_code.close()
  store.close()
  inspect(owner_code.jit_module.get_func_count(), content="0")
  inspect(caller_code.jit_module.get_func_count(), content="0")
  owner_code.close()
  caller_code.close()
}

///|
test "two JIT instances read an uncompiled function from a shared global" {
  let linker = @runtime.Linker()
  let store = linker.get_store()
  defer store.close()
  store.enable_c_heap()
  let owner_module = @wat.parse(
    (
      #|(module (type $t (func))
      #| (global (export "g") (mut funcref) (ref.null func))
      #| (func (export "get") (result funcref) global.get 0)
      #| (func (export "check") (result i32) global.get 0 ref.test (ref $t)))
    ),
  )
  let owner = @executor.instantiate_with_linker(linker, "owner", owner_module)
  let first = prepare_async_jit_context(owner_module, owner, store)
  defer first.close()
  let importer_module = @wat.parse(
    (
      #|(module (import "owner" "g" (global (mut funcref)))
      #| (func) (func (export "get") (result funcref) global.get 0))
    ),
  )
  let importer = @executor.instantiate_with_linker(
    linker, "reader", importer_module,
  )
  let second = prepare_async_jit_context(importer_module, importer, store)
  defer second.close()
  let third = @executor.instantiate_with_linker(
    linker,
    "interpreted",
    @wat.parse("(module (func))"),
  )
  let address = third.func_addrs[0]
  assert_true(store.lookup_jit_funcref_ptr(address) is None)
  let global = store.get_global(owner.global_addrs[0])
  global.set(FuncRef(address))
  assert_eq(global.get(), FuncRef(address))
  assert_eq(first.call_core_func(store, owner, 0, []), [FuncRef(address)])
  assert_eq(first.call_core_func(store, owner, 1, []), [I32(1)])
  assert_eq(second.call_core_func(store, importer, 1, []), [FuncRef(address)])
}

///|
test "standalone JIT globals resolve ref.func through the Store" {
  let m = @wat.parse(
    (
      #|(module (type $t (func (result i32)))
      #| (func $f (type $t) i32.const 42)
      #| (global (ref $t) (ref.func $f))
      #| (func (export "run") (result i32) global.get 0 call_ref $t))
    ),
  )
  let (store, instance) = @executor.instantiate_module(m)
  defer store.close()
  let (artifact, _) = @wasmoon_jit.compile_module_to_jit(
    m,
    debug=false,
    dump_on_trap=false,
  )
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
  let jm = @jit.JITModule::load_artifact(
    loaded,
    @core_jit.build_func_signatures(m),
  )
  defer jm.close()
  @core_jit.init_jit_globals_from_store(instance, store, jm) |> ignore
  assert_eq(jm.call_with_context(jm.get_func(1).unwrap(), []), [42L])
}
