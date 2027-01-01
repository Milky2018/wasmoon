///|
test "continuation root leases cannot release an exception arena" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $f (func)) (type $c (cont $f))
      #|  (global $saved (mut (ref null $c)) (ref.null $c))
      #|  (func $body) (elem declare func $body)
      #|  (func (export "make") (global.set $saved (cont.new $c (ref.func $body)))))
    ),
  )
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    module_,
    Imports(store),
  )
  let context = prepare_async_jit_context(module_, instance, store)
  defer context.close()
  let first = store.native_execution.exceptions()
  first.enable_reclamation()
  assert_true(first.define_tag(7, []))
  let reference = first.insert(store.get_c_heap_ptr(), 7, [])
  assert_true(reference != 0L)
  context.call_core_func(store, instance, 1, []) |> ignore
  store.native_execution.continuations().clear()
  let second = @wasmoon_jit.NativeExceptionArena::new()
  defer second.clear()
  second.enable_reclamation()
  assert_true(second.define_tag(7, []))
  assert_eq(second.insert(store.get_c_heap_ptr(), 7, []), 0L)
  assert_eq(first.snapshot(reference), Some((7, [])))
  first.release_snapshot(reference)
  assert_true(second.insert(store.get_c_heap_ptr(), 7, []) != 0L)
}

///|
test "heapless nested suspension forwards across a live continuation local" {
  let source =
    #|(module
    #|  (type $f (func (result i32)))
    #|  (type $k (cont $f))
    #|  (tag $a) (tag $b)
    #|  (func $child (type $f) (result i32)
    #|    (suspend $a) (suspend $a) (suspend $b) (suspend $a) (suspend $a) (i32.const 40))
    #|  (elem declare func $child $mid)
    #|  (func $mid (type $f) (result i32)
    #|    (local $k (ref $k))
    #|    (local.set $k (cont.new $k (ref.func $child)))
    #|    (loop $more
    #|      (block $got (result (ref $k))
    #|        (resume $k (on $a $got) (local.get $k))
    #|        i32.const 1 i32.add return)
    #|      local.set $k br $more)
    #|    unreachable)
    #|  (func (export "run") (result i32)
    #|    (block $outer (result (ref $k))
    #|      (resume $k (on $b $outer) (cont.new $k (ref.func $mid))) unreachable)
    #|    resume $k i32.const 1 i32.add))
  let module_ = @wat.parse(source)
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  let store = @runtime.Store()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    module_,
    Imports(store),
  )
  let context = prepare_async_jit_context(module_, instance, store)
  defer context.close()
  debug_inspect(
    context.call_core_func(store, instance, 2, []),
    content="[I32(42)]",
  )
}

///|
test "direct suspension resolves the second handler and rejoins resume_throw" {
  let source =
    #|(module
    #|  (type $fn (func (result i32))) (type $k (cont $fn))
    #|  (tag $a) (tag $b (param i32)) (tag $ex (param i32))
    #|  (global $old (mut (ref null $k)) (ref.null $k))
    #|  (func $child (type $fn) (result i32)
    #|    (suspend $a)
    #|    (suspend $b (i32.const 7))
    #|    (block $caught (result i32 exnref)
    #|      (try_table (result i32) (catch_ref $ex $caught)
    #|        (suspend $a) (i32.const 0))
    #|      return)
    #|    drop)
    #|  (elem declare func $child)
    #|  (func (export "run") (result i32) (local $next (ref $k)) (local $value i32)
    #|    (block $first (result (ref $k))
    #|      (resume $k (on $a $first) (cont.new $k (ref.func $child))) unreachable)
    #|    local.set $next
    #|    (block $got (result i32 (ref $k))
    #|      (block $unexpected (result (ref $k))
    #|        (resume $k (on $a $unexpected) (on $b $got) (local.get $next)) unreachable)
    #|      unreachable)
    #|    global.set $old local.set $value
    #|    (block $last (result (ref $k))
    #|      (resume $k (on $a $last) (global.get $old)) unreachable)
    #|    local.set $next
    #|    (resume_throw $k $ex (i32.const 35) (local.get $next))
    #|    local.get $value i32.add)
    #|  (func (export "stale") (result i32) (resume $k (global.get $old))))
  let module_ = @wat.parse(source)
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  for store in [@runtime.Store(), @runtime.Store::with_c_heap()] {
    defer store.close()
    let instance = @executor.instantiate_module_with_imports(
      store,
      module_,
      Imports(store),
    )
    let context = prepare_async_jit_context(module_, instance, store)
    defer context.close()
    for _ in 0..<2 {
      debug_inspect(
        context.call_core_func(store, instance, 1, []),
        content="[I32(42)]",
      )
      try context.call_core_func(store, instance, 2, []) |> ignore catch {
        Trap(ContinuationConsumed, _) => ()
        e => raise e
      } noraise {
        _ => fail("the previous suspension handle was consumed")
      }
    }
  }
}

///|
test "direct guest switches trace stack locals only through the live handle" {
  let source =
    #|(module
    #|  (type $s (struct (field i32)))
    #|  (type $f (func (result i32))) (type $k (cont $f))
    #|  (tag $pause)
    #|  (global $source (mut (ref null $s)) (ref.null $s))
    #|  (global $saved (mut (ref null $k)) (ref.null $k))
    #|  (func $child (type $f) (result i32) (local $held (ref $s))
    #|    (suspend $pause)
    #|    (local.set $held (ref.as_non_null (global.get $source)))
    #|    (global.set $source (ref.null $s))
    #|    (suspend $pause)
    #|    (suspend $pause)
    #|    (struct.get $s 0 (local.get $held)))
    #|  (elem declare func $child)
    #|  (func (export "park") (param (ref $s)) (local $next (ref $k))
    #|    (global.set $source (local.get 0))
    #|    (local.set $next (cont.new $k (ref.func $child)))
    #|    (block $first (result (ref $k))
    #|      (resume $k (on $pause $first) (local.get $next)) unreachable)
    #|    local.set $next
    #|    (block $second (result (ref $k))
    #|      (resume $k (on $pause $second) (local.get $next)) unreachable)
    #|    local.set $next
    #|    (block $third (result (ref $k))
    #|      (resume $k (on $pause $third) (local.get $next)) unreachable)
    #|    global.set $saved)
    #|  (func (export "finish") (result i32) (resume $k (global.get $saved)))
    #|  (func (export "forget") (global.set $saved (ref.null $k))))
  let module_ = @wat.parse(source)
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  let store = @runtime.Store::with_c_heap()
  let linker = @runtime.Linker::with_store(store)
  defer linker.close()
  let instance = @executor.instantiate_with_linker(linker, "guest", module_)
  let context = prepare_async_jit_context(module_, instance, store)
  defer context.close()
  for should_resume in [true, false] {
    let held = store.alloc_struct(0, [I32(42)], instance~)
    context.call_core_func(store, instance, 1, [StructRef(held)]) |> ignore
    inspect(store.collect_garbage(), content="0")
    if should_resume {
      debug_inspect(
        context.call_core_func(store, instance, 2, []),
        content="[I32(42)]",
      )
    } else {
      context.call_core_func(store, instance, 3, []) |> ignore
    }
    inspect(store.collect_garbage(), content="1")
    inspect(store.is_gc_valid(held), content="false")
  }
}

///|
test "native guest continuation binds retain GC arguments after suspension" {
  let source =
    #|(module
    #|  (type $s (struct (field i32)))
    #|  (type $f (func (result i32))) (type $c (cont $f))
    #|  (type $f1 (func (param (ref $s)) (result i32))) (type $k (cont $f1))
    #|  (tag $yield (result (ref $s)))
    #|  (global $saved (mut (ref null $c)) (ref.null $c))
    #|  (func $body (result i32) suspend $yield struct.get $s 0)
    #|  (elem declare func $body)
    #|  (func (export "start") (param (ref $s)) (local $k (ref $k))
    #|    (block $suspended (result (ref $k))
    #|      (resume $c (on $yield $suspended) (cont.new $c (ref.func $body)))
    #|      unreachable)
    #|    local.set $k
    #|    (global.set $saved (cont.bind $k $c (local.get 0) (local.get $k))))
    #|  (func (export "finish") (result i32) (resume $c (global.get $saved))))
  let module_ = @wat.parse(source)
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  let store = @runtime.Store::with_c_heap()
  let linker = @runtime.Linker::with_store(store)
  defer linker.close()
  let instance = @executor.instantiate_with_linker(linker, "guest", module_)
  let context = prepare_async_jit_context(module_, instance, store)
  defer context.close()
  let reference = store.alloc_struct(0, [I32(42)], instance~)
  context.call_core_func(store, instance, 1, [StructRef(reference)]) |> ignore
  inspect(store.collect_garbage(), content="0")
  debug_inspect(
    context.call_core_func(store, instance, 2, []),
    content="[I32(42)]",
  )
  inspect(store.collect_garbage(), content="1")
}

///|
test "native guest continuation cancellation releases occupied child stacks" {
  let source =
    #|(module
    #|  (type $s (struct (field i32)))
    #|  (type $f (func (param (ref $s)))) (type $c (cont $f))
    #|  (type $rest (func)) (type $k (cont $rest)) (tag $yield)
    #|  (func $body (type $f)
    #|    suspend $yield
    #|    (loop $again (drop (struct.get $s 0 (local.get 0))) br $again))
    #|  (elem declare func $body)
    #|  (func (export "run") (param (ref $s))
    #|    (block $paused (result (ref $k))
    #|      (resume $c (on $yield $paused) (local.get 0) (cont.new $c (ref.func $body)))
    #|      unreachable)
    #|    resume $k))
  let module_ = @wat.parse(source)
  @validator.validate_module(
    module_,
    features=WasmFeatures(stack_switching=true),
  )
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    module_,
    Imports(store),
  )
  let context = prepare_async_jit_context(
    module_,
    instance,
    store,
    cooperative=true,
  )
  defer context.close()
  let reference = store.alloc_struct(0, [I32(42)], instance~)
  guard context.call_core_func_resumable(store, instance, 1, [
      StructRef(reference),
    ])
    is NativeCoreSuspended(CooperativeYield, continuation) else {
    fail("expected guest cooperative suspension")
  }
  defer continuation.cancel()
  inspect(store.collect_garbage(), content="0")
  continuation.cancel()
  continuation.cancel()
  inspect(store.native_execution.live_count(), content="0")
  inspect(store.collect_garbage(), content="1")
}

///|
test "native guest continuation inherits the resumer scheduling context" {
  let owner_module = @wat.parse(
    (
      #|(module
      #|  (type $f (func (result i32))) (type $c (cont $f))
      #|  (func $body (result i32) (local $count i32)
      #|    i32.const 10000 local.set $count
      #|    (loop $again local.get $count i32.const 1 i32.sub local.tee $count br_if $again)
      #|    i32.const 42)
      #|  (elem declare func $body)
      #|  (func (export "make") (result (ref $c)) (cont.new $c (ref.func $body))))
    ),
  )
  let caller_module = @wat.parse(
    (
      #|(module
      #|  (type $f (func (result i32))) (type $c (cont $f))
      #|  (import "owner" "make" (func $make (result (ref $c))))
      #|  (func (export "run") (result i32) (resume $c (call $make))))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  let linker = @runtime.Linker::with_store(store)
  defer linker.close()
  let owner = @executor.instantiate_with_linker(linker, "owner", owner_module)
  let owner_code = prepare_async_jit_context(
    owner_module,
    owner,
    store,
    cooperative=true,
  )
  defer owner_code.close()
  assert_true(owner_code.jit_module.set_cooperative_scheduling(false))
  let caller = @executor.instantiate_with_linker(
    linker, "caller", caller_module,
  )
  let caller_code = prepare_async_jit_context(
    caller_module,
    caller,
    store,
    cooperative=true,
  )
  defer caller_code.close()
  let mut outcome = caller_code.call_core_func_resumable(store, caller, 1, [])
  defer (if outcome is NativeCoreSuspended(_, continuation) {
    continuation.cancel()
  })
  let mut yields = 0
  while outcome is NativeCoreSuspended(CooperativeYield, continuation) {
    yields += 1
    outcome = continuation.continue_execution()
  }
  assert_true(yields > 1)
  guard outcome is NativeCoreReturned(values) else {
    fail("unexpected suspension")
  }
  debug_inspect(values, content="[I32(42)]")
}

///|
test "native guest continuation restores an environment across another module" {
  let owner_module = @wat.parse(
    (
      #|(module
      #|  (type $f (func (result i32))) (type $c (cont $f))
      #|  (func (export "call") (param (ref $f)) (result i32)
      #|    (resume $c (cont.new $c (local.get 0)))))
    ),
  )
  let caller_module = @wat.parse(
    (
      #|(module
      #|  (type $f (func (result i32))) (type $c (cont $f))
      #|  (import "owner" "call" (func $call (param (ref $f)) (result i32)))
      #|  (func $value (result i32) i32.const 42)
      #|  (func $inner (result i32) (resume $c (cont.new $c (ref.func $value))))
      #|  (func (export "run") (result i32) (call $call (ref.func $inner)))
      #|  (elem declare func $value $inner))
    ),
  )
  let store = @runtime.Store::with_c_heap()
  let linker = @runtime.Linker::with_store(store)
  defer linker.close()
  let owner = @executor.instantiate_with_linker(linker, "owner", owner_module)
  let owner_code = prepare_async_jit_context(owner_module, owner, store)
  defer owner_code.close()
  let caller = @executor.instantiate_with_linker(
    linker, "caller", caller_module,
  )
  let caller_code = prepare_async_jit_context(caller_module, caller, store)
  defer caller_code.close()
  debug_inspect(
    caller_code.call_core_func(store, caller, 3, []),
    content="[I32(42)]",
  )
}

///|
test "suspend preserves scalar and SIMD values in the switching frame and its callers" {
  let source =
    #|(module
    #|  (type $f (func (param i32) (result i32))) (type $c (cont $f))
    #|  (tag $yield (result i32))
    #|  (func $step (type $f) (param $n i32) (result i32)
    #|    (local $v v128) (local $d f64) (local $x i64)
    #|    (local.set $v (i32x4.splat (i32.add (local.get $n) (i32.const 1))))
    #|    (local.set $d (f64.convert_i32_s (i32.add (local.get $n) (i32.const 2))))
    #|    (local.set $x (i64.mul (i64.extend_i32_s (i32.add (local.get $n) (i32.const 3))) (i64.const 3)))
    #|    (if (result i32) (local.get $n)
    #|      (then (call $step (i32.sub (local.get $n) (i32.const 1))))
    #|      (else (i32.add (suspend $yield) (suspend $yield))))
    #|    local.get $v i32x4.extract_lane 3 i32.add
    #|    local.get $d i32.trunc_f64_s i32.add
    #|    local.get $x i32.wrap_i64 i32.add)
    #|  (elem declare func $step)
    #|  (func (export "run") (param i32) (result i32) (local $k (ref $c))
    #|    (block $first (result (ref $c))
    #|      (resume $c (on $yield $first) (local.get 0) (cont.new $c (ref.func $step)))
    #|      unreachable)
    #|    local.set $k
    #|    (block $second (result (ref $c))
    #|      (resume $c (on $yield $second) (i32.const 11) (local.get $k))
    #|      unreachable)
    #|    local.set $k
    #|    (resume $c (i32.const 31) (local.get $k))))
    #|(assert_return (invoke "run" (i32.const 0)) (i32.const 54))
    #|(assert_return (invoke "run" (i32.const 32)) (i32.const 3078))
  let result = @wast.run_wast_commands(
    @wast.parse(source),
    engine=Eager,
    features=WasmFeatures(stack_switching=true),
  )
  assert_eq(result.failed, 0, msg=result.failures.join("\n"))
  assert_eq(result.passed, 2)
}

///|
test "resumed argument buffers grow after bind without reviving consumed handles" {
  let source =
    #|(module
    #|  (type $f (func (result i32))) (type $c (cont $f))
    #|  (type $one (func (param i32) (result i32))) (type $k (cont $one))
    #|  (type $two (func (param i32 i32) (result i32))) (type $pair (cont $two))
    #|  (tag $small (result i32)) (tag $large (result i32 i32))
    #|  (global $old (mut (ref null $k)) (ref.null $k))
    #|  (global $next (mut (ref null $k)) (ref.null $k))
    #|  (func $body (result i32)
    #|    suspend $small suspend $large i32.sub i32.add suspend $small i32.add)
    #|  (elem declare func $body)
    #|  (func (export "start") (local $p (ref $pair))
    #|    (block $a (result (ref $k))
    #|      (resume $c (on $small $a) (cont.new $c (ref.func $body))) unreachable)
    #|    global.set $old
    #|    (block $b (result (ref $pair))
    #|      (resume $k (on $large $b) (i32.const 5) (global.get $old)) unreachable)
    #|    local.set $p
    #|    (global.set $next (cont.bind $pair $k (i32.const 40) (local.get $p))))
    #|  (func (export "stale") (result i32)
    #|    (resume $k (i32.const 1) (global.get $old)))
    #|  (func (export "finish") (result i32) (local $last (ref $k))
    #|    (block $c1 (result (ref $k))
    #|      (resume $k (on $small $c1) (i32.const 10) (global.get $next)) unreachable)
    #|    local.set $last
    #|    (resume $k (i32.const 7) (local.get $last))))
    #|(assert_return (invoke "start"))
    #|(assert_trap (invoke "stale") "continuation already consumed")
    #|(assert_return (invoke "finish") (i32.const 42))
  let result = @wast.run_wast_commands(
    @wast.parse(source),
    engine=Eager,
    features=WasmFeatures(stack_switching=true),
  )
  assert_eq(result.failed, 0, msg=result.failures.join("\n"))
  assert_eq(result.passed, 3)
}
