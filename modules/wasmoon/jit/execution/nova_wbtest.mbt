///|
fn nova_input(wat : String) -> @validator.ValidatedModule raise Error {
  @validator.ValidatedModule::new_with_context(@wat.parse(wat))
}

///|
test "Nova execution limits require opt-in and survive promotion" {
  let wat =
    #|(module (func (param i32)
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end))
  let input = nova_input(wat)
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (_, plain) = instantiate_nova(store, input, Imports(store))
  defer plain.close()
  let f = plain.jit_module.get_func(0).unwrap()
  assert_true(
    plain.jit_module.call_with_context_controlled(f, [1L], timeout_ms=Some(0))
    is UnsupportedCancellation,
  )
  let (_, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    budget=Some(1),
    enable_cancellation=true,
  )
  defer ctx.close()
  let jm = ctx.jit_module
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [1L]), [])
  assert_true(
    jm.call_with_context_controlled(f, [1L], timeout_ms=Some(0)) is TimedOut,
  )
  let mut polls = 0
  let result = jm.call_with_context_controlled(
    f,
    [1000L],
    cancel=Some(fn() {
      polls += 1
      polls >= 5
    }),
  )
  assert_true(result is Cancelled)
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova start rollback releases bindings and code before address reuse" {
  let budget = @runtime.ResourceBudget::new()
  let store = @runtime.Store::with_c_heap(resource_budget=Some(budget))
  let linker = @runtime.Linker::with_store(store)
  defer linker.close()
  // Linked Core instances normally publish before start so imported tables
  // can retain their references. Only an enclosing transaction rolls back.
  let transaction = @runtime.InstantiationTransaction()
  linker.register_rollback(transaction.registrar())
  let imports = @runtime.Imports(store)
  let bad = nova_input("(module (func $start unreachable) (start $start))")
  let failed = try {
    ignore(instantiate_nova(store, bad, imports))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  transaction.rollback()
  assert_true(store.lookup_jit_funcref_ptr(0) is None)
  assert_eq(budget.used(CodeBytes), 0L)
  let good = nova_input("(module (func (result i32) i32.const 42))")
  let (instance, ctx) = instantiate_nova(store, good, imports)
  defer ctx.close()
  assert_eq(instance.func_addrs[0], 0)
  assert_eq(ctx.call_core_func(store, instance, 0, []), [I32(42)])
}

///|
test "Nova refuses a failed installation and can retry the same entry" {
  let limit = 1024L * 1024L
  let budget = @runtime.ResourceBudget::new(code_bytes=limit)
  let store = @runtime.Store::with_c_heap(resource_budget=Some(budget))
  defer store.close()
  let input = nova_input("(module (func (result i32) i32.const 42))")
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    budget=Some(1),
  )
  defer ctx.close()
  let entry = ctx.jit_module.get_func_ptr(0)
  for tier in 0..<2 {
    let before = budget.used(CodeBytes)
    let lease = budget.reserve(CodeBytes, limit - before)
    let failed = try {
      ignore(ctx.call_core_func(store, instance, 0, []))
      false
    } catch {
      HostInvocation(ResourceLimitExceeded(CodeBytes)) => true
      e => fail("unexpected installation error \{e}")
    }
    lease.release()
    assert_true(failed)
    assert_eq(ctx.jit_module.nova_counts(), (tier, 0))
    assert_eq(budget.used(CodeBytes), before)
    assert_eq(ctx.call_core_func(store, instance, 0, []), [I32(42)])
    assert_eq(ctx.jit_module.nova_counts(), (1, tier))
    assert_eq(ctx.jit_module.get_func_ptr(0), entry)
  }
}

///|
test "Nova table binding sees a promoted target without replacing its caller" {
  let wat =
    #|(module (type $t (func (result i32))) (table 1 funcref)
    #|  (func $value (type $t) i32.const 42) (elem (i32.const 0) $value)
    #|  (func (result i32) i32.const 0 call_indirect (type $t)))
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    nova_input(wat),
    Imports(store),
    budget=Some(2),
  )
  defer ctx.close()
  let entry = ctx.jit_module.get_func_ptr(0)
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
  assert_eq(ctx.call_core_func(store, instance, 0, []), [I32(42)])
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
  assert_eq(ctx.jit_module.nova_counts(), (2, 1))
  assert_eq(ctx.jit_module.get_func_ptr(0), entry)
}

///|
test "Nova charges direct and indirect tail calls before transferring arguments" {
  let wat =
    #|(module (type $t (func (param i32) (result i32))) (table 1 funcref)
    #|  (func $id (type $t) local.get 0) (elem (i32.const 0) $id)
    #|  (func (type $t) local.get 0 return_call $id)
    #|  (func (type $t) local.get 0 i32.const 0 return_call_indirect (type $t)))
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    nova_input(wat),
    Imports(store),
    budget=Some(1),
  )
  defer ctx.close()
  for i in [1, 2, 1, 2] {
    assert_eq(ctx.call_core_func(store, instance, i, [I32(42)]), [I32(42)])
  }
  assert_eq(ctx.jit_module.nova_counts(), (3, 3))
}

///|
test "Nova direct imports retain the exporting instance through promotion" {
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let provider =
    #|(module (global i32 (i32.const 2))
    #|  (func (export "add") (param i32) (result i32) local.get 0 global.get 0 i32.add))
  let consumer =
    #|(module (import "dep" "add" (func $add (param i32) (result i32)))
    #|  (global i32 (i32.const 99))
    #|  (func (result i32) i32.const 40 call $add))
  let (dep, exporter) = instantiate_nova(
    store,
    nova_input(provider),
    Imports(store),
    budget=Some(1),
  )
  defer exporter.close()
  let imports = @runtime.Imports(store)
  imports.add_instance("dep", dep)
  let (instance, ctx) = instantiate_nova(
    store,
    nova_input(consumer),
    imports,
    budget=Some(2),
  )
  defer ctx.close()
  for _ in 0..<2 {
    assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
  }
  assert_eq(exporter.jit_module.nova_counts(), (1, 1))
  assert_eq(ctx.jit_module.nova_counts(), (1, 0))
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
  assert_eq(ctx.jit_module.nova_counts(), (1, 1))
}

///|
test "Nova preserves start traps and initial code quota failures" {
  let input = nova_input("(module (func $start unreachable) (start $start))")
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  try instantiate_nova(store, input, Imports(store)) catch {
    Unreachable => ()
    e => fail("unexpected start error \{e}")
  } noraise {
    _ => fail("expected start trap")
  }
  let limited = @runtime.Store::with_c_heap(
    resource_budget=Some(@runtime.ResourceBudget::new(code_bytes=0L)),
  )
  defer limited.close()
  try instantiate_nova(limited, input, Imports(limited)) catch {
    ResourceLimitExceeded(CodeBytes) => ()
    e => fail("unexpected quota error \{e}")
  } noraise {
    _ => fail("expected quota error")
  }
}

///|
test "Nova compile failure cannot mask a later guest trap" {
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let input = nova_input(
    "(module (func unreachable) (func f64.const 1 i32.trunc_f64_s drop))",
  )
  let (instance, ctx) = instantiate_nova(store, input, Imports(store))
  defer ctx.close()
  for index in [0, 1, 0] {
    try ctx.call_core_func(store, instance, index, []) catch {
      Trap(Unreachable, _) if index == 0 => ()
      HostInvocation(LinkErrorDetail(message)) if index == 1 =>
        assert_true(message.contains("I32TruncF64S"))
      e => fail("unexpected error for function \{index}: \{e}")
    } noraise {
      _ => fail("expected failure")
    }
  }
}
