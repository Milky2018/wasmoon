///|
test "standalone indirect table initialization preserves callable entries" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $t (func (result i32)))
      #|  (func $f (type $t) i32.const 42)
      #|  (table 1 funcref)
      #|  (func (export "run") (result i32)
      #|    i32.const 0
      #|    call_indirect (type $t))
      #|)
    ),
  )
  @validator.validate_module(module_)
  let (artifact, debug_db) = @wasmoon_jit.compile_module_to_jit(
    module_,
    debug=false,
    dump_on_trap=false,
    opt_level=0,
  )
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
  let jm = @jit.JITModule::load_artifact_with_imports(
    loaded,
    @wast.build_func_signatures(module_),
    {},
    function_names=@wasmoon_jit.build_jit_function_names(module_),
    debug_db~,
  )
  defer jm.close()
  jm.init_indirect_table(1, [(0, 0, module_.funcs[0])])
  let run = jm.get_func_by_name("run").unwrap()
  assert_eq(jm.call_with_context(run, []), [42L])
}
