///|
test "standalone indirect table initialization preserves callable entries" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $t (func (result i32)))
      #|  (func $f (type $t) i32.const 42)
      #|  (func $wrong (result i64) i64.const 99)
      #|  (table 2 funcref)
      #|  (func (export "run") (param i32) (result i32)
      #|    local.get 0
      #|    call_indirect (type $t))
      #|)
    ),
  )
  @validator.validate_module(module_)
  let (artifact, debug_db) = @wasmoon_jit.compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
  )
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
  let jm = @jit.JITModule::load_artifact(
    loaded,
    @core_jit.build_func_signatures(module_),
    function_names=@wasmoon_jit.build_jit_function_names(module_),
    debug_db~,
  )
  defer jm.close()
  jm.init_indirect_table(module_, 2, [(0, 0), (1, 1)])
  let run = jm.get_func_by_name("run").unwrap()
  assert_true(jm.has_callable_metadata())
  assert_eq(jm.call_with_context(run, [0L]), [42L])
  try jm.call_with_context(run, [1L]) catch {
    JITTrap(IndirectCallTypeMismatch, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("call_indirect accepted the wrong signature")
  }
}
