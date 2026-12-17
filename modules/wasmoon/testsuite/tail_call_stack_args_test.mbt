///|
test "mutual tail calls reuse stack space across different parameter counts" {
  let source =
    #|(module
    #|  (type $wide (func (param i32 i32 i32 i32 i32 i32 i32 i32) (result i32)))
    #|  (table (export "table") 1 funcref)
    #|  (elem (i32.const 0) $wide)
    #|  (func $wide (type $wide)
    #|    local.get 0 i32.eqz if local.get 7 return end
    #|    local.get 0 i32.const 1 i32.sub
    #|    local.get 7
    #|    return_call $narrow)
    #|  (func $narrow (export "run") (param i32 i32) (result i32)
    #|    local.get 1 if
    #|      local.get 0 i32.const 1 i32.const 2 i32.const 3
    #|      i32.const 4 i32.const 5 i32.const 6 local.get 1
    #|      i32.const 0 return_call_indirect (type $wide)
    #|    end
    #|    local.get 0 i32.const 1 i32.const 2 i32.const 3
    #|    i32.const 4 i32.const 5 i32.const 6 local.get 1
    #|    return_call $wide))
  for mode in [0, 1] {
    inspect(
      @testsuite.compare_jit_interp(source, "run", [I32(1_000_000), I32(mode)]),
      content="matched",
    )
  }
}

///|
test "shrinking a tail call preserves the ordinary caller's stack" {
  let source =
    #|(module
    #|  (func $small (param i32 i32 i32 i32 i32 i32 i32 i32) (result i32)
    #|    local.get 0 local.get 7 i32.add)
    #|  (func $large (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32) (result i32)
    #|    local.get 11 local.get 10 local.get 9 local.get 8
    #|    local.get 7 local.get 6 local.get 5 local.get 4
    #|    return_call $small)
    #|  (func (export "run") (param i32) (result i32)
    #|    local.get 0
    #|    i32.const 0 i32.const 1 i32.const 2 i32.const 3
    #|    i32.const 4 i32.const 5 i32.const 6 i32.const 7
    #|    i32.const 8 i32.const 9 i32.const 10 i32.const 11
    #|    call $large
    #|    i32.add))
  inspect(
    @testsuite.compare_jit_interp(source, "run", [I32(27)]),
    content="matched",
  )
}

///|
test "tail call with stack overflow args (direct)" {
  let source =
    #|(module
    #|  (func $sum12
    #|    (param i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64)
    #|    (result i64)
    #|    local.get 0
    #|    local.get 1
    #|    i64.add
    #|    local.get 2
    #|    i64.add
    #|    local.get 3
    #|    i64.add
    #|    local.get 4
    #|    i64.add
    #|    local.get 5
    #|    i64.add
    #|    local.get 6
    #|    i64.add
    #|    local.get 7
    #|    i64.add
    #|    local.get 8
    #|    i64.add
    #|    local.get 9
    #|    i64.add
    #|    local.get 10
    #|    i64.add
    #|    local.get 11
    #|    i64.add
    #|  )
    #|  (func (export "main") (result i64)
    #|    i64.const 1
    #|    i64.const 2
    #|    i64.const 3
    #|    i64.const 4
    #|    i64.const 5
    #|    i64.const 6
    #|    i64.const 7
    #|    i64.const 8
    #|    i64.const 9
    #|    i64.const 10
    #|    i64.const 11
    #|    i64.const 12
    #|    return_call $sum12
    #|  )
    #|)
  inspect(@testsuite.compare_jit_interp(source, "main", []), content="matched")
}

///|
test "tail call with stack overflow args (indirect)" {
  let source =
    #|(module
    #|  (type $t12 (func
    #|    (param i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64)
    #|    (result i64)))
    #|  (table 1 funcref)
    #|  (elem (i32.const 0) $sum12)
    #|  (func $sum12
    #|    (type $t12)
    #|    local.get 0
    #|    local.get 1
    #|    i64.add
    #|    local.get 2
    #|    i64.add
    #|    local.get 3
    #|    i64.add
    #|    local.get 4
    #|    i64.add
    #|    local.get 5
    #|    i64.add
    #|    local.get 6
    #|    i64.add
    #|    local.get 7
    #|    i64.add
    #|    local.get 8
    #|    i64.add
    #|    local.get 9
    #|    i64.add
    #|    local.get 10
    #|    i64.add
    #|    local.get 11
    #|    i64.add
    #|  )
    #|  (func (export "main") (result i64)
    #|    i64.const 1
    #|    i64.const 2
    #|    i64.const 3
    #|    i64.const 4
    #|    i64.const 5
    #|    i64.const 6
    #|    i64.const 7
    #|    i64.const 8
    #|    i64.const 9
    #|    i64.const 10
    #|    i64.const 11
    #|    i64.const 12
    #|    i32.const 0
    #|    return_call_indirect (type $t12)
    #|  )
    #|)
  inspect(@testsuite.compare_jit_interp(source, "main", []), content="matched")
}

///|
test "expanded SysV tail calls preserve native helper entry alignment" {
  let probe = @native_test_support.x64_stack_alignment_probe_ptr()
  if probe == 0L {
    return
  }
  let source =
    #|(module
    #|  (import "host" "alignment" (func $probe (result i64)))
    #|  (type $wide (func (param i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64 i64) (result i64)))
    #|  (table 1 funcref)
    #|  (elem (i32.const 0) $callee)
    #|  (func $callee (type $wide) (call $probe))
    #|  (func (export "normal") (result i64) (call $probe))
    #|  (func (export "direct") (result i64)
    #|    i64.const 1 i64.const 2 i64.const 3 i64.const 4
    #|    i64.const 5 i64.const 6 i64.const 7 i64.const 8
    #|    i64.const 9 i64.const 10 i64.const 11 i64.const 12
    #|    return_call $callee)
    #|  (func (export "indirect") (result i64)
    #|    i64.const 1 i64.const 2 i64.const 3 i64.const 4
    #|    i64.const 5 i64.const 6 i64.const 7 i64.const 8
    #|    i64.const 9 i64.const 10 i64.const 11 i64.const 12
    #|    i32.const 0 return_call_indirect (type $wide)))
  let mod_ = @wat.parse(source)
  let (artifact, debug_db) = @wasmoon_jit.compile_module_to_jit(
    mod_,
    debug=false,
    dump_on_trap=false,
    opt_level=0,
  )
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
  let jm = @jit.JITModule::load_with_import_resolver(
    loaded,
    @wast.build_func_signatures(mod_),
    fn(i) {
      if i.module_name == "host" && i.function_name == "alignment" {
        DirectImportFunction(probe)
      } else {
        UnsupportedImportFunction
      }
    },
    function_names=@wasmoon_jit.build_jit_function_names(mod_),
    debug_db~,
  )
  defer jm.close()
  jm.init_indirect_table(1, [(0, 1, mod_.funcs[0])])
  for name in ["normal", "direct", "indirect"] {
    guard jm.get_func_by_name(name) is Some(func) else {
      fail("missing export")
    }
    assert_eq(jm.call_with_context(func, []), [8L])
  }
}
