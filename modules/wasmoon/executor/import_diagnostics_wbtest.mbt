///|
fn module_with_imported_func(expected_type : @types.FuncType) -> @types.Module {
  {
    ..Module(),
    types: [@types.SubType::from_func(expected_type)],
    type_rec_groups: [0],
    imports: [{ mod_name: "env", name: "f", desc: Func(0), }],
    funcs: [0],
    codes: [{ locals: [], body: [Call(0)], }],
    exports: [{ name: "main", desc: Func(1), }],
  }
}

///|
test "validate_imports_with_diagnostics: missing import" {
  let store = @runtime.Store()
  let mod = module_with_imported_func({ params: [], results: [I32], })
  let result = validate_imports_with_diagnostics(store, mod, Imports(store))
  assert_false(result.ok)
  inspect(result.diagnostics.length(), content="1")
  match result.diagnostics[0].kind {
    MissingImport => ()
    _ => fail("Expected MissingImport")
  }
  inspect(result.diagnostics[0].module_name, content="env")
  inspect(result.diagnostics[0].name, content="f")
}

///|
test "validate_imports_with_diagnostics: import kind mismatch" {
  let store = @runtime.Store()
  let mod = module_with_imported_func({ params: [], results: [I32], })
  let mem_addr = store.alloc_mem(Memory(1, None))
  let imports = @runtime.Imports(store)
  imports.add_memory("env", "f", mem_addr)
  let result = validate_imports_with_diagnostics(store, mod, imports)
  assert_false(result.ok)
  inspect(result.diagnostics.length(), content="1")
  match result.diagnostics[0].kind {
    ImportKindMismatch => ()
    _ => fail("Expected ImportKindMismatch")
  }
  inspect(result.diagnostics[0].expected, content="func")
  inspect(
    @debug.to_string(result.diagnostics[0].actual),
    content="Some(\"memory\")",
  )
}

///|
test "validate_imports_with_diagnostics: function signature mismatch" {
  let store = @runtime.Store()
  let mod = module_with_imported_func({ params: [], results: [I32], })
  let host_addr = store.alloc_host_func_with_caller(
    (_caller, _args) => [I64(1L)],
    func_type={ params: [], results: [I64], },
    type_idx=0,
  )
  let imports = @runtime.Imports(store)
  imports.add_func("env", "f", host_addr)
  let result = validate_imports_with_diagnostics(store, mod, imports)
  assert_false(result.ok)
  inspect(result.diagnostics.length(), content="1")
  match result.diagnostics[0].kind {
    ImportTypeMismatch => ()
    _ => fail("Expected ImportTypeMismatch")
  }
}

///|
test "import diagnostics preserve duplicate bindings and publication on a start trap" {
  let store = @runtime.Store()
  defer store.close()
  let calls = Ref(0)
  let addr = store.alloc_host_func_with_caller(
    (_caller, _args) => {
      calls.val += 1
      []
    },
    func_type={ params: [], results: [], },
    type_idx=0,
  )
  let imports = @runtime.Imports(store)
  imports.add_func("env", "f", addr)
  let imp : @types.Import = { mod_name: "env", name: "f", desc: Func(0), }
  let mod : @types.Module = {
    ..Module(),
    types: [@types.SubType::func([], [])],
    type_rec_groups: [0],
    imports: [imp, imp],
    funcs: [0],
    codes: [{ locals: [], body: [Call(0), Call(1), Unreachable], }],
    start: Some(2),
  }
  let before = store.counts()
  guard instantiate_module_with_import_diagnostics(store, mod, imports)
    is RuntimeFailure(error) else {
    fail("expected start failure")
  }
  inspect(error.to_string(), content="unreachable")
  assert_eq(calls.val, 2)
  assert_eq(store.counts().instances, before.instances + 1)
  assert_eq(store.counts().funcs, before.funcs + 1)
}

///|
test "instantiate_module_with_import_diagnostics: returns import error" {
  let store = @runtime.Store()
  let mod = module_with_imported_func({ params: [], results: [I32], })
  let result = instantiate_module_with_import_diagnostics(
    store,
    mod,
    Imports(store),
  )
  match result {
    ImportError(diagnostics) => assert_false(diagnostics.ok)
    _ => fail("Expected ImportError")
  }
}

///|
test "instantiate_module_with_import_diagnostics: returns ok on valid imports" {
  let store = @runtime.Store()
  let mod = module_with_imported_func({ params: [], results: [I32], })
  let host_addr = store.alloc_host_func_with_caller(
    (_caller, _args) => [I32(9)],
    func_type={ params: [], results: [I32], },
    type_idx=0,
  )
  let imports = @runtime.Imports(store)
  imports.add_func("env", "f", host_addr)
  let result = instantiate_module_with_import_diagnostics(store, mod, imports)
  match result {
    Ok(instance) => {
      let values = call_exported_func(store, instance, "main", [])
      inspect(values[0], content="I32(9)")
    }
    _ => fail("Expected successful instantiation")
  }
}

///|
test "instantiate_module_with_import_diagnostics: returns runtime failure" {
  let store = @runtime.Store()
  let mod : @types.Module = {
    ..Module(),
    types: [@types.SubType::func([], [])],
    type_rec_groups: [0],
    funcs: [0],
    codes: [{ locals: [], body: [Unreachable], }],
    start: Some(0),
  }
  let result = instantiate_module_with_import_diagnostics(
    store,
    mod,
    Imports(store),
  )
  match result {
    RuntimeFailure(err) => inspect(err.to_string(), content="unreachable")
    _ => fail("Expected RuntimeFailure")
  }
}

///|
test "diagnostics defer instance admission and release temporary compilation work" {
  let budget = @runtime.ResourceBudget::new(instances=0L)
  let store = @runtime.Store(resource_budget=Some(budget))
  defer store.close()
  let imports = @runtime.Imports(store)
  let missing = module_with_imported_func({ params: [], results: [I32], })
  assert_true(
    instantiate_module_with_import_diagnostics(store, missing, imports)
    is ImportError(_),
  )
  assert_eq(budget.used(CompilationUnits), 0L)
  let valid = @types.Module::simple([], [I32], [I32Const(1)], "run")
  assert_true(validate_imports_with_diagnostics(store, valid, imports).ok)
  assert_eq(budget.used(CompilationUnits), 0L)
  assert_true(
    instantiate_module_with_import_diagnostics(store, valid, imports)
    is RuntimeFailure(ResourceLimitExceeded(Instances)),
  )
  assert_eq(budget.used(CompilationUnits), 0L)
  assert_eq(budget.used(Instances), 0L)
}
