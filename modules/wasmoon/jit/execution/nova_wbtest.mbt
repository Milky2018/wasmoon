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
    "(module (func unreachable) (func call 2 unreachable) (func (result \{"i64 ".repeat(4112)}) unreachable))",
  )
  let (instance, ctx) = instantiate_nova(store, input, Imports(store))
  defer ctx.close()
  for index in [0, 1, 0] {
    try ctx.call_core_func(store, instance, index, []) catch {
      Trap(Unreachable, _) if index == 0 => ()
      HostInvocation(LinkErrorDetail(message)) if index == 1 =>
        assert_true(message.contains("stack argument area too large"))
      e => fail("unexpected error for function \{index}: \{e}")
    } noraise {
      _ => fail("expected failure")
    }
  }
}

///|
test "Nova keeps reference operands and locals live when a callee collects" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (func $allocate i32.const 0 struct.new $s drop)
      #| (func (export "run") (result i32) (local $obj (ref $s))
      #|   i32.const 19 struct.new $s local.set $obj
      #|   i32.const 23 struct.new $s
      #|   call $allocate
      #|   struct.get $s 0 local.get $obj struct.get $s 0 i32.add))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(store, input, Imports(store))
  defer ctx.close()
  let heap = store.native_heap().unwrap()
  let before = heap.get_total_collections()
  @wasmoon_jit.gc_debug_set_fail_alloc(3)
  defer @wasmoon_jit.gc_debug_set_fail_alloc(0)
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
  assert_true(heap.get_total_collections() > before)
  assert_true(heap.verify())
}

///|
test "Nova parks both local and operand roots at cooperative loop polls" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (func (result i32) (local $obj (ref $s))
      #|   i32.const 19 struct.new $s local.set $obj
      #|   i32.const 23 struct.new $s
      #|   loop nop end
      #|   struct.get $s 0 local.get $obj struct.get $s 0 i32.add))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    enable_cancellation=true,
  )
  defer ctx.close()
  assert_true(ctx.jit_module.set_cooperative_scheduling(true, quantum=2))
  let heap = store.native_heap().unwrap()
  guard ctx.call_core_func_resumable(store, instance, 0, [])
    is NativeCoreSuspended(CooperativeYield, parked) else {
    fail("expected a loop poll to suspend")
  }
  defer parked.cancel()
  assert_eq(store.collect_garbage(), 0)
  guard parked.continue_execution() is NativeCoreReturned(values) else {
    fail("unexpected second suspension")
  }
  assert_eq(values, [I32(42)])
  assert_eq(store.collect_garbage(), 2)
  assert_true(heap.verify())
}

///|
test "Nova parks transferred references at a tail callee's entry poll" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (func $get (param (ref $s)) (result i32) local.get 0 struct.get $s 0)
      #| (func (result i32) i32.const 42 struct.new $s return_call $get))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    enable_cancellation=true,
  )
  defer ctx.close()
  assert_true(ctx.jit_module.set_cooperative_scheduling(true, quantum=2))
  guard ctx.call_core_func_resumable(store, instance, 1, [])
    is NativeCoreSuspended(CooperativeYield, parked) else {
    fail("expected to suspend on entry to the tail callee")
  }
  defer parked.cancel()
  assert_eq(store.collect_garbage(), 0)
  parked.cancel()
  assert_eq(store.collect_garbage(), 1)
  assert_eq(store.native_execution.live_count(), 0)
}

///|
test "Tiered keeps caller roots and caught payloads live across all tier pairs" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (type $t (func (param i32)))
      #| (import "h" "collect" (func $collect))
      #| (tag $e (param (ref $s)))
      #| (table 1 funcref) (elem (i32.const 0) $raise)
      #| (func $raise (type $t)
      #|   local.get 0 if
      #|     i32.const 23 struct.new $s call $collect throw $e
      #|   end)
      #| (func (param i32) (result i32) (local $obj (ref $s))
      #|   local.get 0 i32.eqz if i32.const 0 return end
      #|   i32.const 19 struct.new $s local.set $obj
      #|   (block $caught (result (ref $s))
      #|     (try_table (catch $e $caught)
      #|       i32.const 1 i32.const 0 call_indirect (type $t))
      #|     unreachable)
      #|   call $collect
      #|   struct.get $s 0 local.get $obj struct.get $s 0 i32.add))
    ),
  )
  for warm in [[], [1], [2], [1, 2]] {
    let store = @runtime.Store::with_c_heap()
    defer store.close()
    let imports = @runtime.Imports(store)
    let collections = []
    imports.add_func(
      "h",
      "collect",
      store.alloc_host_func(fn(_) {
        collections.push(store.collect_garbage())
        []
      }),
    )
    let (instance, ctx) = instantiate_nova(
      store,
      input,
      imports,
      budget=Some(1),
    )
    defer ctx.close()
    // Each warm-up exhausts only the selected function's budget.
    for index in warm {
      ignore(ctx.call_core_func(store, instance, index, [I32(0)]))
    }
    assert_eq(ctx.call_core_func(store, instance, 2, [I32(1)]), [I32(42)])
    assert_eq(ctx.jit_module.nova_counts(), (2, warm.length()))
    assert_eq(collections, [0, 0])
    assert_eq(store.collect_garbage(), 2)
    assert_true(store.native_heap().unwrap().verify())
  }
}

///|
test "OSR releases parked caller roots after host resume, trap or cancellation" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (import "h" "wait" (func $wait))
      #| (func $hot (param $trap i32) (local $n i32)
      #|   i32.const 3 local.set $n
      #|   loop local.get $n i32.const 1 i32.sub local.tee $n br_if 0 end
      #|   call $wait local.get $trap if unreachable end)
      #| (func (param i32) (result i32)
      #|   i32.const 42 struct.new $s local.get 0 call $hot struct.get $s 0))
    ),
  )
  for mode in ["return", "trap", "cancel"] {
    let store = @runtime.Store::with_c_heap()
    defer store.close()
    let mut ready = false
    let imports = @runtime.Imports(store)
    imports.add_func(
      "h",
      "wait",
      store.alloc_host_func(fn(_) raise @runtime.RuntimeError {
        if !ready {
          raise HostCallbackError("park")
        }
        []
      }),
    )
    let (instance, ctx) = instantiate_nova(
      store,
      input,
      imports,
      budget=Some(1),
    )
    defer ctx.close()
    ctx.install_hostcall_dispatcher(store, instance, classify_suspension=e => {
      e is HostCallbackError("park")
    })
    let trap = if mode == "trap" { 1 } else { 0 }
    guard ctx.call_core_func_resumable(store, instance, 2, [I32(trap)])
      is NativeCoreSuspended(HostCall, parked) else {
      fail("expected suspension after OSR")
    }
    defer parked.cancel()
    assert_eq(ctx.jit_module.nova_osr_count(), 1)
    assert_eq(store.collect_garbage(), 0)
    ready = true
    if mode == "cancel" {
      parked.cancel()
    } else if mode == "trap" {
      try parked.continue_execution() catch {
        Trap(Unreachable, _) => ()
        e => fail(e.to_string())
      } noraise {
        _ => fail("expected trap after resume")
      }
    } else {
      guard parked.continue_execution() is NativeCoreReturned(values) else {
        fail("unexpected second suspension")
      }
      assert_eq(values, [I32(42)])
    }
    assert_eq(store.native_execution.active_depth(), 0)
    assert_eq(store.native_execution.live_count(), 0)
    assert_eq(store.collect_garbage(), 1)
    assert_eq(ctx.call_core_func(store, instance, 2, [I32(0)]), [I32(42)])
    assert_true(store.native_heap().unwrap().verify())
  }
}

///|
test "Nova and cold Tiered execute large frames without promotion" {
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  for count in [4095, 4096, 6145] {
    let input = nova_input(
      (
        $|(module (func (local \{"i32 ".repeat(count)}))
        $| (func (param i32) (result i32) (local \{"i32 ".repeat(count)})
        $|   local.get \{count} local.get 0 i32.add local.set \{count}
        $|   call 0 local.get \{count}))
      ),
    )
    for budget in [None, Some(32000000)] {
      let (instance, ctx) = instantiate_nova(
        store,
        input,
        Imports(store),
        budget~,
      )
      defer ctx.close()
      assert_eq(ctx.call_core_func(store, instance, 0, []), [])
      assert_eq(ctx.call_core_func(store, instance, 1, [I32(42)]), [I32(42)])
      assert_eq(ctx.jit_module.nova_counts(), (2, 0))
    }
  }
}

///|
test "Nova preserves the result pointer and memory bounds across far accesses" {
  let input = nova_input(
    (
      #|(module (memory 1)
      #| (func (param i32) (result i32 i32 i32 i32 i32 i32 i32 i32 i32)
      $|   (local \{"i32 ".repeat(4096)})
      #|   local.get 0 i32.load local.set 4096
      #|   local.get 0 i32.load offset=8192
      #|   local.get 4096 local.get 1 local.get 2 local.get 3
      #|   local.get 4 local.get 5 local.get 6 i32.const 42)
      $| (func (result i32) (local \{"i32 ".repeat(4096)})
      #|   i32.const 0 call 0
      #|   i32.add i32.add i32.add i32.add i32.add i32.add i32.add i32.add))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(store, input, Imports(store))
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
}

///|
test "Nova addresses far SIMD, floating point and GC slots across calls" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (func (param v128 f64) (result f64 v128) local.get 1 local.get 0)
      $| (func (result i32) (local \{"i32 ".repeat(8193)})
      #|   (local $obj (ref $s)) (local $v v128) (local $f f64)
      #|   i32.const 19 struct.new $s local.set $obj
      #|   v128.const i32x4 1 2 3 20 local.set $v
      #|   f64.const 3 local.set $f
      #|   local.get $v local.get $f call 0
      #|   i32x4.extract_lane 3 local.get $obj struct.get $s 0 i32.add
      #|   local.set 0 i32.trunc_f64_s local.get 0 i32.add))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    enable_cancellation=true,
  )
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
}

///|
test "Tiered never retries a Nova call ABI limit through the optimizing compiler" {
  let input = nova_input(
    "(module (func call 1 unreachable) (func (result \{"i64 ".repeat(4112)}) unreachable))",
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    budget=Some(1),
  )
  defer ctx.close()
  try ctx.call_core_func(store, instance, 0, []) catch {
    HostInvocation(LinkErrorDetail(msg)) =>
      assert_true(msg.contains("stack argument area too large"))
    e => fail("unexpected error \{e}")
  } noraise {
    _ => fail("expected a strict compilation failure")
  }
  assert_eq(ctx.jit_module.nova_counts(), (0, 0))
}

///|
test "Nova canonicalizes SIMD arithmetic NaNs without touching other lanes" {
  let input = nova_input(
    (
      #|(module (func (export "run") (result i64 i64 i64)
      #|  v128.const f64x2 -nan:0x8000000000042 1 f32x4.demote_f64x2_zero i64x2.extract_lane 0
      #|  v128.const f32x4 -nan:0x400042 2 0 0 f64x2.promote_low_f32x4 i64x2.extract_lane 0
      #|  v128.const f32x4 -nan:0x400042 4 0 0 f32x4.sqrt i64x2.extract_lane 0))
    ),
  )
  let store = @runtime.Store::with_c_heap(nan_canonicalization=true)
  defer store.close()
  let (instance, ctx) = instantiate_nova(store, input, Imports(store))
  defer ctx.close()
  assert_eq(ctx.call_core_func(store, instance, 0, []), [
    I64(0x3f8000007fc00000L),
    I64(0x7ff8000000000000L),
    I64(0x400000007fc00000L),
  ])
}

///|
test "Tiered passes vectors and references through a promoted callee" {
  let input = nova_input(
    (
      #|(module (type $s (struct (field i32)))
      #| (func $add (param v128 (ref $s)) (result v128)
      #|   local.get 0 local.get 1 struct.get $s 0 i32x4.splat i32x4.add)
      #| (func (export "run") (result i32)
      #|   v128.const i32x4 1 2 3 4
      #|   i32.const 19 struct.new $s call $add
      #|   i32.const 19 struct.new $s call $add
      #|   i32x4.extract_lane 3))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    input,
    Imports(store),
    budget=Some(1),
  )
  defer ctx.close()
  for promoted in [1, 2] {
    assert_eq(ctx.call_core_func(store, instance, 1, []), [I32(42)])
    assert_eq(ctx.jit_module.nova_counts(), (2, promoted))
    assert_eq(ctx.jit_module.nova_experimental_count(), 0)
  }
}

///|
test "OSR preserves cached locals, loop exits and exactly-once side effects" {
  let wat =
    #|(module (global $g (mut i32) (i32.const 0))
    #| (func (param i32) (result i32) (local i32)
    #|   global.get $g i32.const 1 i32.add global.set $g
    #|   i32.const 7 local.set 1
    #|   block $done
    #|     loop $again
    #|       local.get 0 i32.eqz br_if $done
    #|       local.get 0 local.get 1 i32.add local.set 1
    #|       local.get 0 i32.const 1 i32.sub local.set 0
    #|       br $again
    #|     end
    #|   end
    #|   global.get $g i32.const 1000 i32.mul local.get 1 i32.add))
  for enable_cancellation in [false, true] {
    let store = @runtime.Store::with_c_heap()
    defer store.close()
    let (instance, ctx) = instantiate_nova(
      store,
      nova_input(wat),
      Imports(store),
      budget=Some(10),
      enable_cancellation~,
    )
    defer ctx.close()
    assert_eq(ctx.call_core_func(store, instance, 0, [I32(20)]), [I32(1217)])
    assert_eq(ctx.jit_module.nova_osr_count(), 1)
    assert_eq(ctx.call_core_func(store, instance, 0, [I32(10)]), [I32(2062)])
    assert_eq(ctx.jit_module.nova_counts(), (1, 1))
  }
}

///|
test "Tiered preserves loop locals through polls and charges taken backedges" {
  let input = nova_input(
    (
      #|(module (func (export "run") (param i32) (result i32) (local i32)
      #|  i32.const 7 local.set 1
      #|  loop
      #|    local.get 0 local.get 1 i32.add local.set 1
      #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|  end local.get 1))
    ),
  )
  for enable_cancellation in [false, true] {
    let store = @runtime.Store::with_c_heap()
    defer store.close()
    let (instance, ctx) = instantiate_nova(
      store,
      input,
      Imports(store),
      budget=Some(400),
      enable_cancellation~,
    )
    defer ctx.close()
    for promoted in [0, 1] {
      assert_eq(ctx.call_core_func(store, instance, 0, [I32(20)]), [I32(217)])
      assert_eq(ctx.jit_module.nova_counts(), (1, promoted))
    }
  }
}

///|
test "native funcref results reject invalid encodings and unknown Store addresses" {
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let (instance, ctx) = instantiate_nova(
    store,
    nova_input("(module (func) (func))"),
    Imports(store),
  )
  defer ctx.close()
  fn decode(raw : Int64) -> Array[@types.Value] raise JITCoreCallError {
    decode_jit_entry_results([raw], [FuncRef], store, ctx.jit_module, instance)
  }
  assert_eq(decode(0L), [Null])
  assert_eq(decode(-1L), [FuncRef(instance.func_addrs[0])])
  assert_eq(decode(@wasmoon_jit.encode_store_funcref(instance.func_addrs[1])), [
    FuncRef(instance.func_addrs[1]),
  ])
  for
    invalid in [
      1L,
      -3L,
      -4294967297L,
      @wasmoon_jit.encode_store_funcref(12345),
      @wasmoon_jit.tag_funcref_ptr(0L),
    ] {
    try decode(invalid) catch {
      HostInvocation(InvalidHandle) => ()
      e => fail(e.to_string())
    } noraise {
      _ => fail("accepted invalid funcref")
    }
  }
}
