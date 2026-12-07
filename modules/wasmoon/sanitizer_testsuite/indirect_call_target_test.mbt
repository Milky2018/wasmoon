///|
test "indirect and tail calls observe replacement of a Store table entry" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $f (func (result i32)))
      #|  (table 1 funcref)
      #|  (func $one (type $f) i32.const 1)
      #|  (func $two (type $f) i32.const 2)
      #|  (func $wrong (result i64) i64.const 3)
      #|  (elem (i32.const 0) func $one)
      #|  (func (export "call") (param i32) (result i32)
      #|    local.get 0 call_indirect (type $f))
      #|  (func (export "tail") (param i32) (result i32)
      #|    local.get 0 return_call_indirect (type $f)))
    ),
  )
  @validator.validate_module(module_)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    module_,
    Imports(store),
  )
  let context = build_gc_root_context(module_, instance, store)
  defer context.close()
  let table = store.get_table(instance.table_addrs[0])
  for dispatch in [3, 4] {
    for i in 0..<2 {
      table.set(0, FuncRef(instance.func_addrs[i]))
      assert_eq(context.call_core_func(store, instance, dispatch, [I32(0)]), [
        I32(i + 1),
      ])
    }
    table.set(0, FuncRef(instance.func_addrs[2]))
    try context.call_core_func(store, instance, dispatch, [I32(0)]) catch {
      Trap(_, message) => assert_eq(message, "indirect call type mismatch")
      err => raise err
    } noraise {
      _ => fail("accepted an incompatible target")
    }
    table.set(0, Null)
    try context.call_core_func(store, instance, dispatch, [I32(0)]) catch {
      Trap(_, message) => assert_eq(message, "uninitialized element")
      err => raise err
    } noraise {
      _ => fail("accepted a null target")
    }
  }
}
