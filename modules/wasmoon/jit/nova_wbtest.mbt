///|
fn lazy_module(
  source : String,
  budget~ : Int32? = None,
  policy~ : NovaBudget = if budget is Some(n) { Fixed(n) } else { Baseline },
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  resource_budget~ : @runtime.ResourceBudget? = None,
  caches? : @wasmoon_jit.TieredCaches,
) -> JITModule raise Error {
  let mod_ = @wat.parse(source)
  let validated = @validator.ValidatedModule::new(mod_)
  let compiler = @compiler.NovaCompiler::prepare(
    validated,
    @compiler.host_native_target(),
    source_module=caches.map(_ => @encoder.encode_bytes(mod_)),
    enable_cancellation~,
    formbt~,
  )
  let signatures = FixedArray::makei(mod_.funcs.length(), i => {
    mod_.validated_func_type_at(mod_.funcs[i])
  })
  let jm = JITModule::load_nova_with_policy(
    compiler,
    signatures,
    _ => UnsupportedImportFunction,
    policy,
    resource_budget~,
  )
  if caches is Some(group) {
    assert_true(jm.open_tiered_cache(group))
  }
  jm
}

///|
fn refill_module_source(before~ : String = "", after~ : String = "") -> String {
  let work = "local.get 0 i32.const 1 i32.add local.set 0 ".repeat(220)
  let arms = "local.get 0 i32.eqz if \{work} end ".repeat(24)
  (
    #|(module (type (struct (field i32))) (func (param i32) (result i32)
    $|  \{arms} \{before}
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    $|  \{after} i32.const 42))
  )
}

///|
test "Nova skips refills only when a non-OSR loop exhausts the budget" {
  let allocation = "i32.const 0 if struct.new_default 0 drop end"
  for
    source in [
      refill_module_source(before="try_table nop end"),
      refill_module_source(after=allocation),
    ] {
    for trips in [1L, 10000L] {
      let jm = lazy_module(source, policy=Adaptive(20480))
      defer jm.close()
      let f = jm.get_func(0).unwrap()
      let calls = if trips == 1L { 5 } else { 1 }
      for _ in 0..<calls {
        assert_eq(jm.call_with_context(f, [trips]), [42L])
      }
      assert_eq(jm.nova_osr_count(), 0)
      assert_eq(jm.nova_counts(), (1, 0))
      assert_eq(jm.call_with_context(f, [1L]), [42L])
      assert_true(jm.nova.unwrap().refills.unwrap().is_empty())
      assert_eq(jm.nova_counts(), (1, if trips == 1L { 0 } else { 1 }))
    }
  }
}

///|
test "Nova records exact non-OSR backedge exhaustion before a return" {
  let work = "local.get 0 i32.const 1 i32.add local.set 0 ".repeat(220)
  let arms = "local.get 0 i32.eqz if \{work} end ".repeat(24)
  let source =
    #|(module (func (param i32)
    #|  try_table nop end
    #|  loop
    $|    \{arms}
    #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|  end))
  let jm = lazy_module(source, policy=Adaptive(1024))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  // Each taken backedge reaches the quarter-window cap. Four hit zero exactly.
  assert_eq(jm.call_with_context(f, [5L]), [])
  assert_true(jm.nova.unwrap().refills.unwrap().contains(0))
  assert_eq(jm.call_with_context(f, [1L]), [])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova refills once and keeps the return mark across immediate loop expiry" {
  let source = refill_module_source()
  for trips in [1L, 10000L] {
    let jm = lazy_module(source, policy=Adaptive(20480))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    // Five late returns exhaust the first window. The next invocation
    // gets its extension before executing even one instruction.
    for _ in 0..<5 {
      assert_eq(jm.call_with_context(f, [1L]), [42L])
    }
    let state = jm.nova.unwrap()
    assert_true(state.refills.unwrap().contains(0))
    assert_eq(jm.call_with_context(f, [trips]), [42L])
    assert_false(state.refills.unwrap().contains(0))
    if trips == 1L {
      assert_eq(jm.nova_counts(), (1, 0))
      assert_true(state.entries.is_mutable_callee(0))
      for _ in 0..<10 {
        assert_eq(jm.call_with_context(f, [1L]), [42L])
      }
      assert_eq(jm.nova_osr_count(), 0)
    } else {
      // The return mark forces ordinary promotion before the long loop
      // exhausts its grace window and transfers to a continuation.
      assert_eq(jm.nova_osr_count(), 1)
    }
    assert_eq(jm.nova_counts(), (1, 1))
  }
  let jm = lazy_module(source, policy=Adaptive(20480))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [10000L]), [42L])
  assert_eq(jm.nova_osr_count(), 1)
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova retries a failed backedge promotion without an entry refill" {
  let limit = 1048576L
  let quota = @runtime.ResourceBudget::new(code_bytes=limit)
  let jm = lazy_module(
    refill_module_source(),
    policy=Adaptive(20480),
    resource_budget=Some(quota),
  )
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  assert_true(jm.nova.unwrap().refills.unwrap().contains(0))
  let before = quota.used(CodeBytes)
  let lease = quota.reserve(CodeBytes, limit - before)
  try jm.call_with_context(f, [10000L]) catch {
    JITResourceLimit(CodeBytes) => ()
    e => fail("unexpected error: \{e}")
  } noraise {
    _ => fail("expected code quota failure")
  }
  lease.release()
  assert_eq(quota.used(CodeBytes), before)
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
async test "Nova uses a newly cached promotion before a pending refill" {
  let dir = @fs.tmpdir(prefix="wasmoon-refill-")
  defer @fs.remove(dir, recursive=true)
  let caches = @wasmoon_jit.TieredCaches::new(dir)
  let source = refill_module_source()
  let jm = lazy_module(source, policy=Adaptive(20480), caches~)
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  for _ in 0..<5 {
    assert_eq(jm.call_with_context(f, [1L]), [42L])
  }
  assert_true(jm.nova.unwrap().refills.unwrap().contains(0))
  let other = lazy_module(source, budget=Some(1), caches~)
  defer other.close()
  let g = other.get_func(0).unwrap()
  for _ in 0..<2 {
    assert_eq(other.call_with_context(g, [1L]), [42L])
  }
  assert_eq(other.nova_counts(), (1, 1))
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  assert_eq(jm.nova.unwrap().stats.cached, 1)
  assert_true(jm.nova.unwrap().refills.unwrap().is_empty())
}

///|
test "Nova charges exactly 5116 for late returns and tail calls" {
  let arm = "local.get 0 i32.const 1 i32.add local.set 0 ".repeat(2048)
  for (exit, bodies) in [("return", 1), ("return_call $id", 2)] {
    let wat =
      #|(module
      #| (func (param i32) (result i32)
      $|   local.get 0 if \{arm} end local.get 0 \{exit})
      #| (func $id (param i32) (result i32) local.get 0))
    // The low bit marks returns. Straddle ten debits by one even step.
    for (offset, promoted) in [(-2, 1), (2, 0)] {
      let jm = lazy_module(wat, budget=Some(10 * (4096 + 1020) + offset))
      defer jm.close()
      let entry = jm.get_func(0).unwrap()
      for _ in 0..<10 {
        assert_eq(jm.call_with_context(entry, [0L]), [0L])
      }
      assert_eq(jm.nova_counts(), (bodies, 0))
      assert_eq(jm.call_with_context(entry, [1L]), [2049L])
      assert_eq(jm.nova_counts(), (bodies, promoted))
    }
  }
}

///|
test "Nova baseline PCs retain their compact map across promotion and close" {
  let jm = lazy_module(
    "(module (func (param i32) (result i32) local.get 0 i32.const 1 i32.add))",
    budget=Some(1),
  )
  errdefer jm.close()
  let entry = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(entry, [3L]), [4L])
  let range = jm.address_ranges.entries.last().unwrap()
  guard range.sources is Some(Compact(_, base, sites)) else {
    fail("baseline must retain compact ranges")
  }
  let offset = base + sites[0].offset
  let pc = range.start + offset.to_int64()
  let original = jm.get_func(0).unwrap().source_site(offset).unwrap()
  assert_eq(jm.call_with_context(entry, [4L]), [5L])
  assert_eq(jm.nova_counts(), (1, 1))
  assert_true(jm.get_func(0).unwrap().source_ranges is Full(_))
  let (_, previous, displacement) = jm.find_func_by_pc(pc).unwrap()
  assert_eq(previous.source_site(displacement), Some(original))
  jm.close()
  assert_eq(previous.source_site(displacement), Some(original))
}

///|
async fn warm_nova_module(
  resource_budget~ : @runtime.ResourceBudget? = None,
) -> JITModule {
  let dir = @fs.tmpdir(prefix="wasmoon-nova-")
  defer @fs.remove(dir, recursive=true)
  let source =
    #|(module
    #|  (func $leaf (param i32) (result i32)
    #|    local.get 0 if unreachable end i32.const 1)
    #|  (func $middle (param i32) (result i32) local.get 0 call $leaf)
    #|  (func (param i32) (result i32)
    #|    local.get 0 call $middle local.get 0 call $leaf i32.add)
    #|  (func (result i32) i32.const 42))
  let caches = @wasmoon_jit.TieredCaches::new(dir)
  let cold = lazy_module(source, budget=Some(1), caches~)
  defer cold.close()
  for i in 0..<3 {
    let f = cold.get_func(i).unwrap()
    for _ in 0..<2 {
      ignore(cold.call_with_context(f, [0L]))
    }
  }
  assert_eq(cold.nova_counts(), (3, 3))
  guard caches.values().to_array() is [cache] else {
    fail("expected one module cache")
  }
  assert_true(cache.flush() is Some(Ok(_)))
  lazy_module(
    source,
    budget=Some(1),
    caches=@wasmoon_jit.TieredCaches::new(dir),
    resource_budget~,
  )
}

///|
async test "cached Nova dependencies share an image and retain distinct trap ranges" {
  let warm = warm_nova_module()
  defer warm.close()
  let state = warm.nova.unwrap()
  let caller = warm.get_func(2).unwrap()
  assert_eq(warm.call_with_context(caller, [0L]), [2L])
  assert_eq(state.stats.cached, 3)
  assert_eq(state.images.length(), 1)
  assert_eq(state.images[0].functions()[0].code_address() % 4096L, 0L)
  assert_eq(warm.nova_counts(), (0, 0))
  assert_eq(warm.call_with_context(warm.get_func(3).unwrap(), []), [42L])
  assert_eq(warm.nova_counts(), (1, 0))
  try warm.call_with_context(caller, [1L]) catch {
    JITTrap(Unreachable, _) => ()
    e => fail("unexpected trap: \{e}")
  } noraise {
    _ => fail("expected unreachable")
  }
  assert_eq(warm.get_last_trap_report().unwrap().wasm_func_idx, Some(0))
}

///|
async test "a single cached Nova helper keeps its promoted placement" {
  let warm = warm_nova_module()
  defer warm.close()
  // Publish the leaf first so the next installation only contains the caller.
  for i in 0..<2 {
    assert_eq(warm.call_with_context(warm.get_func(i).unwrap(), [0L]), [1L])
  }
  let state = warm.nova.unwrap()
  assert_eq(state.stats.cached, 2)
  assert_eq(state.images.length(), 2)
  assert_eq(state.images[1].functions()[0].code_address() % 4096L, 256L)
}

///|
async test "cached Nova batch retries after quota failure and reuses a published leaf" {
  let limit = 1048576L
  let budget = @runtime.ResourceBudget::new(code_bytes=limit)
  let warm = warm_nova_module(resource_budget=Some(budget))
  defer warm.close()
  let state = warm.nova.unwrap()
  assert_eq(warm.call_with_context(warm.get_func(0).unwrap(), [0L]), [1L])
  let caller = warm.get_func(2).unwrap()
  let lease = budget.reserve(CodeBytes, limit - budget.used(CodeBytes))
  try warm.call_with_context(caller, [0L]) catch {
    JITResourceLimit(CodeBytes) => ()
    e => fail("unexpected quota failure: \{e}")
  } noraise {
    _ => fail("expected code quota failure")
  }
  lease.release()
  assert_eq(state.stats.cached, 1)
  assert_eq(warm.call_with_context(caller, [0L]), [2L])
  assert_eq(state.stats.cached, 3)
  assert_eq(state.images.length(), 2)
}

///|
test "standalone Nova resolves calls without a host callback" {
  let jm = lazy_module(
    "(module (func (result i32) i32.const 42))",
    budget=Some(1),
  )
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  inspect(jm.call_with_context(f, [])[0], content="42")
  jm.set_hostcall_frame_callback(_ => HostcallTrap(3))
  jm.clear_hostcall_callback()
  guard jm.start_continuation_call(f, []) is JITReturned([42L]) else {
    fail("expected a promoted result")
  }
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova preserves lazy compilation errors after a suspended host call" {
  let source =
    #|(module (import "env" "wait" (func $wait))
    #|  (func $unsupported call $large unreachable)
    #|  (func call $wait call $unsupported)
    $|  (func $large (result \{"i64 ".repeat(4112)}) unreachable))
  let compiler = @compiler.NovaCompiler::prepare(
    @validator.ValidatedModule::new(@wat.parse(source)),
    @compiler.host_native_target(),
  )
  let jm = JITModule::load_nova(
    compiler,
    [
      FuncType([], []),
      FuncType([], []),
      FuncType([], []),
      FuncType([], Array::make(4112, @types.ValueType::I64)[:]),
    ],
    _ => HostImportFunctionAddr(0),
  )
  defer jm.close()
  let mut ready = false
  jm.set_hostcall_frame_callback(_ => {
    if ready {
      HostcallCompleted
    } else {
      HostcallSuspended
    }
  })
  guard jm.start_continuation_call(jm.get_func(2).unwrap(), [])
    is JITSuspended(HostCall, continuation) else {
    fail("expected suspension")
  }
  ready = true
  try continuation.continue_execution() catch {
    JITTrap(BackendFailure, message) =>
      inspect(message.contains("stack argument area too large"), content="true")
    e => fail("unexpected failure: \{e}")
  } noraise {
    _ => fail("expected a compilation failure on resume")
  }
}

///|
fn nova_diagnostic_module() -> JITModule raise Error {
  lazy_module(
    (
      #|(module (func call $large unreachable) (func unreachable)
      $|  (func $large (result \{"i64 ".repeat(4112)}) unreachable))
    ),
  )
}

///|
test "Nova fibers preserve compiler diagnostics across successive calls" {
  let jm = nova_diagnostic_module()
  defer jm.close()
  for i in [1, 0, 1] {
    try jm.start_continuation_call(jm.get_func(i).unwrap(), []) catch {
      JITTrap(BackendFailure, message) if i == 0 =>
        inspect(
          message.contains("stack argument area too large"),
          content="true",
        )
      JITTrap(Unreachable, _) if i == 1 => ()
      e => fail("unexpected failure: \{e}")
    } noraise {
      _ => fail("expected trap")
    }
  }
}

///|
test "Nova fibers preserve code quota errors for entry trampolines and lazy bodies" {
  let limit = 1048576L
  let budget = @runtime.ResourceBudget::new(code_bytes=limit)
  let jm = lazy_module(
    "(module (func (result i32) i32.const 41) (func (result i32) i32.const 42))",
    resource_budget=Some(budget),
  )
  defer jm.close()
  // The second function reuses the first one's entry trampoline.
  for i in 0..<2 {
    let f = jm.get_func(i).unwrap()
    let lease = budget.reserve(CodeBytes, limit - budget.used(CodeBytes))
    try jm.start_continuation_call(f, []) catch {
      JITResourceLimit(CodeBytes) => ()
      e => fail("unexpected quota failure: \{e}")
    } noraise {
      _ => fail("expected code quota failure")
    }
    lease.release()
    guard jm.start_continuation_call(f, []) is JITReturned([value]) else {
      fail("expected successful retry")
    }
    assert_eq(value, 41L + i.to_int64())
  }
}

///|
test "Nova lazy entry and promotion" {
  let wat =
    #|(module
    #|  (func $add (param i32) (result i32) local.get 0 i32.const 2 i32.add)
    #|  (func (param i32) (result i32) local.get 0 call $add))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(1).unwrap()
  let entry = jm.get_func_ptr(1)
  assert_eq(jm.nova_counts(), (0, 0))
  assert_eq(jm.call_with_context(f, [40L]), [42L])
  assert_eq(jm.nova_counts(), (2, 0))
  assert_eq(jm.call_with_context(f, [41L]), [43L])
  // The promoted caller inlines $add. Its standalone entry is still lazy.
  assert_eq(jm.nova_counts(), (2, 1))
  assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), [41L]), [43L])
  assert_eq(jm.nova_counts(), (2, 2))
  assert_eq(jm.get_func_ptr(1), entry)
}

///|
test "Nova compiles only taken paths, including a sparse module" {
  let unused = "(func f32.const 3 drop)"
  let wat = "(module (func (export \"run\") i32.const 0 if call 1 end)" +
    Array::make(2000, unused).join("") +
    ")"
  let jm = lazy_module(wat)
  defer jm.close()
  for _ in 0..<2 {
    assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), []), [])
  }
  assert_eq(jm.nova_counts(), (1, 0))
}

///|
test "Nova charges returns after recursive calls unwind" {
  let wat =
    #|(module (func $f (param i32)
    #|  local.get 0 if local.get 0 i32.const 1 i32.sub call $f end))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [4L]), [])
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [4L]), [])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova charges emitted bytes on returns and taken backedges with a quarter-budget cap" {
  let large = Array::make(1400, "i32.const 1 local.set 1 ").join("")
  // A large body costs 5000 per checkpoint. The fifth debit overshoots by 4999.
  for
    (body, trips, calls, promoted) in [
      ("", 5L, 5, 0),
      (large, 1L, 5, 1),
      (large, 5L, 1, 1),
    ] {
    let wat =
      #|(module (func (param i32) (local i32)
      $|  loop \{body}
      #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|  end return))
    let jm = lazy_module(wat, budget=Some(20_001))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    for _ in 0..<calls {
      assert_eq(jm.call_with_context(f, [trips]), [])
      assert_eq(jm.nova_counts(), (1, 0))
    }
    assert_eq(jm.call_with_context(f, [1L]), [])
    assert_eq(jm.nova_counts(), (1, promoted))
  }
}

///|
test "Nova transfers the current invocation before promoting the ordinary entry" {
  let wat =
    #|(module (func (param i32) (result i32)
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|  local.get 0))
  let jm = lazy_module(wat, budget=Some(10))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [100L]), [0L])
  assert_eq(jm.nova_osr_count(), 1)
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [5L]), [0L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova preserves direct calls for each caller and callee tier combination" {
  let wat =
    #|(module (func $inc (param i32) (result i32) block (result i32) local.get 0 i32.const 1 i32.add end)
    #|  (func (param i32) (result i32)
    #|    local.get 0 if (result i32) local.get 0 call $inc else i32.const 0 end))
  for hot_caller in [false, true] {
    for hot_callee in [false, true] {
      let jm = lazy_module(wat, budget=Some(1))
      defer jm.close()
      let caller = jm.get_func(1).unwrap()
      let callee = jm.get_func(0).unwrap()
      if hot_caller {
        assert_eq(jm.call_with_context(caller, [0L]), [0L])
      }
      if hot_callee {
        assert_eq(jm.call_with_context(callee, [5L]), [6L])
      }
      assert_eq(jm.call_with_context(caller, [41L]), [42L])
      let count = (if hot_caller { 1 } else { 0 }) +
        (if hot_callee { 1 } else { 0 })
      assert_eq(jm.nova_counts(), (2, count))
      assert_eq(jm.call_with_context(caller, [42L]), [43L])
      assert_eq(jm.nova_counts(), (2, 2))
    }
  }
}

///|
test "Nova direct calls bind final bodies and follow later promotions through slots" {
  for op in ["call", "return_call"] {
    let wat =
      #|(module (func $inc (param i32) (result i32) block (result i32) local.get 0 i32.const 1 i32.add end)
      $|  (func (param i32) (result i32) local.get 0 \{op} $inc))
    let jm = lazy_module(wat, budget=Some(1))
    defer jm.close()
    let caller = jm.get_func(1).unwrap()
    let stable = jm.get_func_ptr(0)
    let state = jm.nova.unwrap()
    assert_eq(state.entries.target_address(0), stable)
    assert_true(state.entries.is_mutable_callee(0))
    // When caller compiles while $inc is still mutable, it emits no direct
    // relocation to wasm.func.0 (loading NovaTargets[0] inline instead).
    let mutable_compiled = state.compiler.compile_entry(
      1,
      optimize=true,
      mutable_callee=Some(i => state.entries.is_mutable_callee(i)),
    )
    assert_true(mutable_compiled.imports.is_empty())
    assert_eq(jm.call_with_context(caller, [40L]), [41L])
    assert_eq(jm.call_with_context(caller, [41L]), [42L])
    assert_eq(jm.nova_counts(), (2, 2))
    assert_false(state.entries.is_mutable_callee(0))
    assert_not_eq(state.entries.target_address(0), stable)
    assert_eq(jm.call_with_context(caller, [42L]), [43L])
    assert_eq(jm.get_func_ptr(0), stable)
    assert_eq(jm.context.unwrap().ctx.func_ptr(0), stable)

    let other = lazy_module(wat, budget=Some(1))
    defer other.close()
    let other_state = other.nova.unwrap()
    let inc = other.get_func(0).unwrap()
    let run = other.get_func(1).unwrap()
    for _ in 0..<2 {
      assert_eq(other.call_with_context(inc, [0L]), [1L])
    }
    let body = other_state.entries.target_address(0)
    assert_not_eq(body, other.get_func_ptr(0))
    let final_compiled = other_state.compiler.compile_entry(
      1,
      optimize=true,
      mutable_callee=Some(i => other_state.entries.is_mutable_callee(i)),
    )
    assert_eq(final_compiled.imports.length(), 1)
    assert_eq(final_compiled.imports[0].function_index, 0)
    for _ in 0..<2 {
      assert_eq(other.call_with_context(run, [41L]), [42L])
      assert_eq(other_state.entries.target_address(0), body)
    }
  }
}

///|
test "Nova loop carries integer locals while a callee promotes" {
  let wat =
    #|(module
    #| (func $inc (param i32) (result i32) local.get 0 i32.const 1 i32.add)
    #| (func (param i32) (result i32) (local i32)
    #|   loop
    #|     local.get 1 call $inc local.set 1
    #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|   end local.get 1))
  let jm = lazy_module(wat, budget=Some(4000))
  defer jm.close()
  let caller = jm.get_func(1).unwrap()
  assert_eq(jm.call_with_context(caller, [12L]), [12L])
  assert_false(jm.nova.unwrap().entries.is_mutable_callee(0))
  assert_eq(jm.nova_counts(), (2, 1))
  assert_eq(jm.call_with_context(caller, [1000L]), [1000L])
}

///|
test "Nova loop polls cancellation with tiering disabled" {
  let wat =
    #|(module (func (param i32) (result i32)
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|  local.get 0))
  let jm = lazy_module(wat, enable_cancellation=true)
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  let mut polls = 0
  let result = jm.call_with_context_controlled(
    f,
    [1000000L],
    cancel=Some(fn() {
      polls += 1
      polls >= 5
    }),
  )
  assert_true(result is Cancelled)
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [4L]), [0L])
}

///|
test "Nova preserves live optimized caller values across a nested multi-result call" {
  let wat =
    #|(module
    #|  (func $many (result i32 i32 i32 i32 i32 i32 i32 i32 i32)
    #|    i32.const 1 i32.const 2 i32.const 3 i32.const 4 i32.const 5
    #|    i32.const 6 i32.const 7 i32.const 8 i32.const 9)
    #|  (func $wrapper (result i32) call $many drop drop drop drop drop drop drop drop)
    #|  (func (param i32 i32 i32 i32 i32 i32) (result i32)
    #|    local.get 0 if (result i32) call $wrapper else i32.const 0 end
    #|    local.get 1 i32.add local.get 2 i32.add local.get 3 i32.add
    #|    local.get 4 i32.add local.get 5 i32.add))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let caller = jm.get_func(2).unwrap()
  inspect(
    jm.call_with_context(caller, [0L, 2L, 3L, 4L, 5L, 6L])[0],
    content="20",
  )
  inspect(
    jm.call_with_context(caller, [1L, 2L, 3L, 4L, 5L, 6L])[0],
    content="21",
  )
  assert_eq(jm.nova_counts(), (3, 1))
}

///|
test "Nova handles target and budget offsets beyond the AArch64 load immediate" {
  let wat = "(module (func (result i32) call 4096)" +
    Array::make(4095, "(func)").join("") +
    "(func (result i32) block (result i32) i32.const 42 end))"
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  for _ in 0..<3 {
    inspect(jm.call_with_context(f, [])[0], content="42")
  }
  assert_eq(jm.nova_counts(), (2, 2))
}

///|
test "Nova standalone calls distinguish compilation failures from guest traps" {
  let jm = nova_diagnostic_module()
  defer jm.close()
  for i in 0..<2 {
    try jm.call_with_context(jm.get_func(i).unwrap(), []) catch {
      JITTrap(BackendFailure, message) if i == 0 =>
        inspect(
          message.contains("stack argument area too large"),
          content="true",
        )
      JITTrap(Unreachable, _) if i == 1 => ()
      e => fail("unexpected trap: \{e}")
    } noraise {
      _ => fail("expected trap")
    }
  }
}

///|
test "Tiered bypasses Nova only for stack switching and publishes once" {
  let source =
    #|(module (tag $t)
    #| (func (param i32) (result i32) local.get 0 if suspend $t end i32.const 42)
    #| (func (result i32) i32.const 0 call 0))
  let compiler = @compiler.NovaCompiler::prepare(
    @validator.ValidatedModule::new(
      @wat.parse(source),
      features=WasmFeatures(stack_switching=true),
    ),
    @compiler.host_native_target(),
  )
  let jm = JITModule::load_nova(
    compiler,
    [FuncType([I32], [I32]), FuncType([], [I32])],
    _ => UnsupportedImportFunction,
    budget=Some(100000),
  )
  defer jm.close()
  for _ in 0..<2 {
    inspect(jm.call_with_context(jm.get_func(1).unwrap(), [])[0], content="42")
    assert_eq(jm.nova_counts(), (1, 0))
    assert_eq(jm.nova_experimental_count(), 1)
  }
}

///|
test "Nova packs baseline and promoted bodies into a shared aligned slab" {
  let wat =
    #|(module
    #| (func $inc (param i32) (result i32) local.get 0 i32.const 1 i32.add)
    #| (func (param i32) (result i32) local.get 0 call $inc)
    #| (func (param i32) (result i32) local.get 0
  // Rotating 41 and XORing with 123 yields 41 again.
  let wat = wat +
    " i32.const 1 i32.rotl i32.const 123 i32.xor".repeat(96) +
    " call $inc))"
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  for index in 0..<3 {
    for tier in 0..<2 {
      let func = jm.get_func(index).unwrap()
      assert_eq(jm.call_with_context(func, [41L]), [42L])
      let range = jm.address_ranges[jm.address_ranges.length() - 1]
      assert_eq(range.start % 16L, 0L)
      if index == 2 && tier == 1 {
        assert_true(range.end - range.start > 512L)
      }
    }
  }
  assert_eq(jm.nova_counts(), (3, 3))
  assert_eq(jm.address_ranges.length(), 6)
  // All 6 lazy bodies share a single executable slab interval and retain zero
  // standalone InstalledCode wrappers.
  let state = jm.nova.unwrap()
  assert_true(state.images.is_empty())
  assert_eq(state.coarse_ranges.length(), 1)
}

///|
test "OSR trap PC is in the continuation during the first invocation" {
  let wat =
    #|(module (func) (func (param i32)
    #| loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #| unreachable))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  try jm.call_with_context(jm.get_func(1).unwrap(), [20L]) catch {
    JITTrap(Unreachable, _) => ()
    e => fail("unexpected trap: \{e}")
  } noraise {
    _ => fail("expected unreachable")
  }
  let report = jm.get_last_trap_report().unwrap()
  let state = jm.nova.unwrap()
  let osr_range = jm.address_ranges[1]
  let osr_entry = state.osr[(1, 1)]
  assert_eq(osr_range.start % 16L, 0L)
  assert_true(osr_entry > osr_range.start && osr_entry < osr_range.end)
  // Guest traps belong to the optimized body before the transfer code.
  assert_true(report.pc >= osr_range.start && report.pc < osr_entry)
  assert_eq(report.wasm_func_idx, Some(1))
}

///|
test "a large frame pays for argument moves only on the taken OSR exit" {
  let wat = "(module (func (param i32) (result i32) (local" +
    " i32".repeat(1000) +
    ") i32.const 42 local.set 1000 " +
    "loop i32.const 0 br_if 0 end ".repeat(100) +
    "loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end local.get 1000))"
  let budget = @runtime.ResourceBudget::new(code_bytes=1048576L)
  let jm = lazy_module(wat, budget=Some(12), resource_budget=Some(budget))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  assert_eq(jm.nova_osr_count(), 0)
  assert_eq(jm.call_with_context(f, [20L]), [42L])
  assert_eq(jm.nova_osr_count(), 1)
}

///|
test "OSR quota failure releases staged code and leaves ordinary promotion usable" {
  let wat =
    #|(module (func (param i32) (result i32)
    #| loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #| i32.const 42))
  let limit = 1048576L
  let budget = @runtime.ResourceBudget::new(code_bytes=limit)
  let jm = lazy_module(wat, budget=Some(12), resource_budget=Some(budget))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [1L]), [42L])
  let before = budget.used(CodeBytes)
  let lease = budget.reserve(CodeBytes, limit - before)
  try jm.call_with_context(f, [20L]) catch {
    JITResourceLimit(CodeBytes) => ()
    e => fail("unexpected error: \{e}")
  } noraise {
    _ => fail("expected OSR code quota failure")
  }
  lease.release()
  assert_eq(budget.used(CodeBytes), before)
  assert_eq(jm.nova_osr_count(), 0)
  assert_eq(jm.call_with_context(f, [20L]), [42L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "OSR forwards stack arguments, float locals and overflow results" {
  let wat =
    #|(module (func (param i32) (result i32 i32 i32 i32 i32 i32 i32 i32 i32)
    #| (local i32 i32 i32 i32 i32 i32 i32 f64)
    #| i32.const 99 local.set 7
    #| f64.const 13.0 local.set 8
    #| loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #| local.get 0 local.get 1 local.get 2 local.get 3 local.get 4
    #| local.get 5 local.get 6 local.get 7 local.get 8 i32.trunc_f64_s))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), [20L]), [
    0L, 0L, 0L, 0L, 0L, 0L, 0L, 99L, 13L,
  ])
  assert_eq(jm.nova_osr_count(), 1)
}

///|
test "OSR carries loop operands from destination slots and both vector lanes" {
  let wat =
    #|(module (func (param i32) (result i64) (local v128)
    #|   v128.const i64x2 12 23 local.set 1
    #|   block (result i64)
    #|     i64.const 7
    #|     loop (param i64) (result i64)
    #|       local.get 0 i64.extend_i32_u i64.add
    #|       local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|     end
    #|   end
    #|   local.get 1 i64x2.extract_lane 0 i64.add
    #|   local.get 1 i64x2.extract_lane 1 i64.add))
  let jm = lazy_module(wat, budget=Some(4))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [20L]), [252L])
  assert_eq(jm.nova_osr_count(), 1)
}

///|
test "OSR preserves the operand prefix below a loop" {
  let wat =
    #|(module (func (param i32) (result i32)
    #| i32.const 37
    #| loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #| i32.const 5 i32.add))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [20L]), [42L])
  assert_eq(jm.nova_osr_count(), 1)
  assert_eq(jm.call_with_context(f, [20L]), [42L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "OSR reuses a continuation across nested Nova frames" {
  let wat =
    #|(module
    #| (func $f (param i32) (result i32) (local i32)
    #|   local.get 0 if call $reenter local.set 1 end
    #|   i32.const 10 local.set 0
    #|   loop
    #|     local.get 1 i32.const 1 i32.add local.set 1
    #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|   end local.get 1)
    #| (func $reenter (result i32) i32.const 0 call $f))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), [1L]), [20L])
  assert_eq(jm.nova_osr_count(), 1)
  assert_eq(jm.nova_counts(), (2, 0))
}

///|
test "OSR keeps cancellation polls active on the first invocation" {
  let wat =
    #|(module (func (param i32)
    #| loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end))
  let jm = lazy_module(wat, budget=Some(1), enable_cancellation=true)
  defer jm.close()
  let mut polls = 0
  let result = jm.call_with_context_controlled(
    jm.get_func(0).unwrap(),
    [10000L],
    cancel=Some(fn() {
      polls += 1
      polls >= 10
    }),
  )
  assert_true(result is Cancelled)
  assert_eq(jm.nova_osr_count(), 1)
}

///|
test "OSR enters the inner loop in either arm and branches back to the outer header" {
  let wat =
    #|(module (func (param i32) (result i32) (local i32 i32)
    #|  loop $outer
    #|    local.get 1 i32.const 100 i32.add local.set 1
    #|    i32.const 10 local.set 2
    #|    local.get 0
    #|    if
    #|      loop
    #|        local.get 1 i32.const 1 i32.add local.set 1
    #|        local.get 2 i32.const 1 i32.sub local.tee 2 br_if 0
    #|      end
    #|      i32.const 0 local.set 0 br $outer
    #|    else
    #|      loop
    #|        local.get 1 i32.const 2 i32.add local.set 1
    #|        local.get 2 i32.const 1 i32.sub local.tee 2 br_if 0
    #|      end
    #|    end
    #|  end local.get 1))
  for flag in [0L, 1L] {
    let jm = lazy_module(wat, budget=Some(1))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    assert_eq(jm.call_with_context(f, [flag]), [
      if flag == 0L {
        120L
      } else {
        230L
      },
    ])
    let state = jm.nova.unwrap()
    assert_eq(jm.nova_osr_count(), 1)
    assert_false(state.osr.contains((0, 1)))
  }
}

///|
test "OSR carries typed prefixes across nested loop parameters and sibling arms" {
  let wat =
    #|(module (func (param i32) (result i32) (local i32)
    #|   f64.const 4.5
    #|   i32.const 3
    #|   loop $outer (param i32) (result i32)
    #|     local.tee 1
    #|     local.get 1 i32.const 1 i32.gt_s
    #|     if (result i32)
    #|       i32.const 0
    #|       loop $inner (param i32) (result i32)
    #|         i32.const 1 i32.add
    #|         local.get 0 i32.const 1 i32.sub local.tee 0 br_if $inner
    #|       end
    #|       drop i32.const 10 local.set 0
    #|       local.get 1 i32.const 1 i32.sub br $outer
    #|     else
    #|       i32.const 40
    #|     end
    #|     i32.add
    #|   end
    #|   local.set 1 i32.trunc_f64_s local.get 1 i32.add))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), [20L]), [45L])
  assert_eq(jm.nova_osr_count(), 1)
}

///|
test "Nested OSR calls its ordinary signature on recursive reentry" {
  let wat =
    #|(module (func $f (param i32) (result i32) (local i32)
    #|  loop
    #|    i32.const 4 local.set 1
    #|    loop local.get 1 i32.const 1 i32.sub local.tee 1 br_if 0 end
    #|  end
    #|  local.get 0 if (result i32)
    #|    local.get 0 i32.const 1 i32.sub call $f i32.const 1 i32.add
    #|  else i32.const 42 end))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), [3L]), [45L])
  assert_eq(jm.nova_osr_count(), 1)
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Tiered keeps reference prefixes out of numeric OSR signatures" {
  for
    (value, consume, expected) in [
      ("ref.null extern", "ref.is_null", 1L),
      ("i32.const 42 ref.i31", "i31.get_s", 42L),
    ] {
    let wat =
      #|(module (func (param i32) (result i32)
      $|  \{value}
      #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      $|  \{consume}))
    let jm = lazy_module(wat, budget=Some(1))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    assert_eq(jm.call_with_context(f, [10L]), [expected])
    assert_eq(jm.nova_osr_count(), 0)
    assert_eq(jm.call_with_context(f, [10L]), [expected])
    assert_eq(jm.nova_counts(), (1, 1))
  }
}

///|
test "late try tables and allocations keep earlier loops on ordinary promotion" {
  for
    suffix in [
      "i32.const 0 if try_table nop end end", "i32.const 0 if struct.new_default 0 drop end",
      "i32.const 42 return block struct.new_default 0 drop end",
    ] {
    let wat =
      $|(module (type (struct (field i32)))
      $|  (func (param i32) (result i32)
      $|    loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
      $|    \{suffix} i32.const 42))
    let jm = lazy_module(wat, budget=Some(1))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    assert_eq(jm.call_with_context(f, [10L]), [42L])
    assert_eq(jm.nova_osr_count(), 0)
    assert_eq(jm.call_with_context(f, [10L]), [42L])
    assert_eq(jm.nova_counts(), (1, 1))
  }
}

///|
async test "Tiered cache isolates formbt promotions and preserves void-leaf trap origins" {
  let dir = @fs.tmpdir(prefix="wasmoon-nova-formbt-")
  defer @fs.remove(dir, recursive=true)
  let source =
    #|(module
    #|  (type $fn (func (param i32) (result i32)))
    #|  (elem declare func $adapter)
    #|  (func $inner (param i32) (result i32)
    #|    i32.const 42 local.get 0 i32.div_s)
    #|  (func $adapter (type $fn) (param i32) (result i32)
    #|    local.get 0 call $inner)
    #|  (func (param i32) (result i32)
    #|    local.get 0 ref.func $adapter call_ref $fn))
  let untuned_group = @wasmoon_jit.TieredCaches::new(dir)
  let untuned = lazy_module(source, budget=Some(1), caches=untuned_group)
  defer untuned.close()
  let untuned_fn = untuned.get_func(2).unwrap()
  let untuned_first = untuned.call_with_context(untuned_fn, [1L])
  let untuned_second = untuned.call_with_context(untuned_fn, [1L])
  // Untuned promotion does not expand direct-call reference adapters, so $adapter promotes too.
  debug_inspect(
    (untuned_first, untuned_second, untuned.nova_counts()),
    content="([42], [42], (3, 2))",
  )
  for cache in untuned_group.values() {
    inspect(cache.flush() is Some(Ok(_)), content="true")
  }

  let tuned_group = @wasmoon_jit.TieredCaches::new(dir)
  let tuned_cold = lazy_module(
    source,
    budget=Some(1),
    formbt=true,
    caches=tuned_group,
  )
  defer tuned_cold.close()
  let tuned_fn = tuned_cold.get_func(2).unwrap()
  // Untuned .cwasm.tiered cache must not satisfy a formbt=true run.
  let cold_first = tuned_cold.call_with_context(tuned_fn, [1L])
  let cold_cached_before = tuned_cold.nova.unwrap().stats.cached
  let cold_second = tuned_cold.call_with_context(tuned_fn, [1L])
  // Tuned promotion guards and inlines both $adapter and $inner into the caller.
  debug_inspect(
    (
      cold_first,
      cold_cached_before,
      cold_second,
      tuned_cold.nova_counts(),
      tuned_cold.nova.unwrap().images.is_empty(),
    ),
    content="([42], 0, [42], (3, 1), true)",
  )
  for cache in tuned_group.values() {
    inspect(cache.flush() is Some(Ok(_)), content="true")
  }

  let tuned_warm = lazy_module(
    source,
    budget=Some(1),
    formbt=true,
    caches=@wasmoon_jit.TieredCaches::new(dir),
  )
  defer tuned_warm.close()
  let warm_fn = tuned_warm.get_func(2).unwrap()
  let warm_ok = tuned_warm.call_with_context(warm_fn, [1L])
  // Only the caller is loaded from the tuned cache because $adapter and $inner were inlined.
  debug_inspect(
    (
      warm_ok,
      tuned_warm.nova.unwrap().stats.cached,
      tuned_warm.nova_counts(),
      tuned_warm.nova.unwrap().images.last().unwrap().imports().is_empty(),
    ),
    content="([42], 1, (0, 0), true)",
  )
  try tuned_warm.call_with_context(warm_fn, [0L]) catch {
    err => inspect(err is JITTrap(IntegerDivisionByZero, _), content="true")
  } noraise {
    _ => fail("expected division-by-zero trap")
  }
  debug_inspect(
    tuned_warm.get_last_trap_report().unwrap().wasm_func_idx,
    content="Some(0)",
  )
}

///|
async test "Repeated callee backedge expiry promotes ordinary entry and resumes cached locals" {
  let dir = @fs.tmpdir(prefix="wasmoon-nova-repeated-callee-")
  defer @fs.remove(dir, recursive=true)
  // Exercise both cached scalar local slots (1..5), uncached integer/float
  // locals, a live operand-stack prefix, and two distinct loop exits.
  let source =
    #|(module
    #|  (func $step (param $mode i32) (param $trips i32) (result i64)
    #|    (local $a i64) (local $b i64) (local $c i64) (local $d i64) (local $f f64)
    #|    i64.const 1 local.set $a
    #|    i64.const 2 local.set $b
    #|    i64.const 3 local.set $c
    #|    i64.const 4 local.set $d
    #|    f64.const 5.0 local.set $f
    #|    i64.const 1000
    #|    local.get $mode
    #|    if
    #|      loop
    #|        local.get $a local.get $trips i64.extend_i32_u i64.const 2 i64.mul i64.add local.set $a
    #|        local.get $b i64.const 20 i64.add local.set $b
    #|        local.get $c i64.const 200 i64.add local.set $c
    #|        local.get $d i64.const 2000 i64.add local.set $d
    #|        local.get $f f64.const 2.5 f64.add local.set $f
    #|        local.get $trips i32.const 1 i32.sub local.tee $trips br_if 0
    #|      end
    #|    else
    #|      loop
    #|        local.get $a local.get $trips i64.extend_i32_u i64.add local.set $a
    #|        local.get $b i64.const 10 i64.add local.set $b
    #|        local.get $c i64.const 100 i64.add local.set $c
    #|        local.get $d i64.const 1000 i64.add local.set $d
    #|        local.get $f f64.const 1.5 f64.add local.set $f
    #|        local.get $trips i32.const 1 i32.sub local.tee $trips br_if 0
    #|      end
    #|    end
    #|    local.get $a i64.add
    #|    local.get $b i64.add
    #|    local.get $c i64.add
    #|    local.get $d i64.add
    #|    local.get $f i64.trunc_f64_s i64.add)
    #|  (func (param $mode i32) (param $trips i32) (result i64)
    #|    local.get $mode local.get $trips call $step))
  fn expected(mode : Int64, n : Int64) -> Int64 {
    let sum = n * (n + 1L) / 2L
    if mode == 0L {
      1000L +
      (1L + sum) +
      (2L + 10L * n) +
      (3L + 100L * n) +
      (4L + 1000L * n) +
      (5L + n * 3L / 2L)
    } else {
      1000L +
      (1L + 2L * sum) +
      (2L + 20L * n) +
      (3L + 200L * n) +
      (4L + 2000L * n) +
      (5L + n * 5L / 2L)
    }
  }
  for mode in [0L, 1L] {
    let caches = if mode == 0L {
      Some(@wasmoon_jit.TieredCaches::new(dir))
    } else {
      None
    }
    let jm = lazy_module(source, budget=Some(20480), caches?)
    defer jm.close()
    let caller = jm.get_func(1).unwrap()
    let step = jm.get_func(0).unwrap()
    // First return marks $step as a multi-call callee without exhausting budget.
    assert_eq(jm.call_with_context(caller, [mode, 1L]), [expected(mode, 1L)])
    assert_eq(jm.nova_counts(), (2, 0))
    assert_eq(jm.nova_osr_count(), 0)
    // Second call expires mid-loop on a backedge, promotes $step's ordinary
    // entry directly, reloads cached locals, and finishes in Nova without OSR.
    assert_eq(jm.call_with_context(caller, [mode, 400L]), [expected(mode, 400L)])
    assert_eq(jm.nova_osr_count(), 0)
    assert_eq(jm.nova_counts(), (2, 1))
    assert_false(jm.nova.unwrap().entries.is_mutable_callee(0))
    // Subsequent direct and exported calls enter the promoted Tier 1 body.
    assert_eq(jm.call_with_context(caller, [mode, 400L]), [expected(mode, 400L)])
    assert_eq(jm.call_with_context(step, [mode, 400L]), [expected(mode, 400L)])
    assert_eq(jm.nova_osr_count(), 0)
    assert_eq(jm.nova_counts(), (2, 1))
    if caches is Some(group) {
      for cache in group.values() {
        inspect(cache.flush() is Some(Ok(_)), content="true")
      }
    }
  }

  // The promoted ordinary body from the repeated-callee backedge is persisted.
  let warm = lazy_module(
    source,
    budget=Some(20480),
    caches=@wasmoon_jit.TieredCaches::new(dir),
  )
  defer warm.close()
  let warm_step = warm.get_func(0).unwrap()
  assert_eq(warm.call_with_context(warm_step, [0L, 12L]), [expected(0L, 12L)])
  assert_eq(warm.nova.unwrap().stats.cached, 1)
  assert_eq(warm.nova_counts(), (0, 0))
  assert_eq(warm.nova_osr_count(), 0)
}

///|
test "Single-call loops still OSR immediately while huge second calls fall back after grace" {
  let wat =
    #|(module
    #|  (func (param $n i32) (result i64) (local $acc i64)
    #|    loop
    #|      local.get $acc local.get $n i64.extend_i32_u i64.add local.set $acc
    #|      local.get $n i32.const 1 i32.sub local.tee $n br_if 0
    #|    end
    #|    local.get $acc))
  fn tri(n : Int64) -> Int64 {
    n * (n + 1L) / 2L
  }
  // 0 prior returns: first-invocation long loop still compiles OSR immediately.
  let first_call = lazy_module(wat, budget=Some(4096))
  defer first_call.close()
  let f0 = first_call.get_func(0).unwrap()
  assert_eq(first_call.call_with_context(f0, [500L]), [tri(500L)])
  assert_eq(first_call.nova_osr_count(), 1)
  assert_eq(first_call.nova_counts(), (1, 0))

  // 1 prior return followed by a loop far exceeding grace: promotes ordinary
  // entry first, then falls back to OSR once the grace window also expires.
  let huge_second = lazy_module(wat, budget=Some(4096))
  defer huge_second.close()
  let f1 = huge_second.get_func(0).unwrap()
  assert_eq(huge_second.call_with_context(f1, [1L]), [1L])
  assert_eq(huge_second.call_with_context(f1, [2000L]), [tri(2000L)])
  assert_eq(huge_second.nova_counts(), (1, 1))
  assert_eq(huge_second.nova_osr_count(), 1)

  // CodeBytes failure during repeated-callee promotion rolls back cleanly and
  // leaves ordinary entry promotion armed for the next call.
  let limit = 1048576L
  let quota = @runtime.ResourceBudget::new(code_bytes=limit)
  let gated = lazy_module(wat, budget=Some(4096), resource_budget=Some(quota))
  defer gated.close()
  let f2 = gated.get_func(0).unwrap()
  assert_eq(gated.call_with_context(f2, [1L]), [1L])
  let before = quota.used(CodeBytes)
  let lease = quota.reserve(CodeBytes, limit - before)
  try gated.call_with_context(f2, [500L]) catch {
    JITResourceLimit(CodeBytes) => ()
    e => fail("unexpected error: \{e}")
  } noraise {
    _ => fail("expected repeated-callee promotion code quota failure")
  }
  lease.release()
  assert_eq(quota.used(CodeBytes), before)
  assert_eq(gated.nova_osr_count(), 0)
  assert_eq(gated.nova_counts(), (1, 0))
  assert_eq(gated.call_with_context(f2, [500L]), [tri(500L)])
  assert_eq(gated.nova_osr_count(), 0)
  assert_eq(gated.nova_counts(), (1, 1))
}
