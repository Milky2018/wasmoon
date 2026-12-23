///|
test "struct view entries expire together across compaction and payload growth" {
  let module_ = struct_view_module()
  let store = @runtime.Store::with_c_heap()
  defer store.close()
  let instance = @executor.instantiate_module_with_imports(
    store,
    module_,
    Imports(store),
  )
  let context = build_gc_root_context(module_, instance, store)
  defer context.close()
  let heap = store.native_heap().unwrap()
  assert_true(
    heap.get_ptr().define_layout(instance.canonical_type_indices[2], [1], true),
  )
  for _ in 0..<12 {
    store.alloc_struct(0, [I64(-1L), I64(0L)], instance~) |> ignore
  }
  let objects = Array::makei(20, index => {
    store.alloc_struct(0, [I64(index.to_int64()), I64(0L)], instance~)
  })
  let roots = store.pin_gc_roots(objects.map(object => StructRef(object)))
  defer roots.release()
  let read_all = fn() raise {
    for index, object in objects {
      assert_eq(
        context.jit_module.call_with_context(
          context.jit_module.get_func(0).unwrap(),
          [(object + 1).to_int64() << 1],
        ),
        [index.to_int64()],
      )
    }
  }
  read_all()
  assert_eq(store.collect_garbage(), 12)
  assert_true(heap.verify())
  read_all()
  let capacity = heap.get_capacity()
  heap.alloc_array(
    2,
    (capacity + 64L).to_int(),
    I32(0),
    runtime_type=instance.canonical_type_indices[2],
  )
  |> ignore
  assert_true(heap.get_capacity() > capacity)
  assert_true(heap.verify())
  read_all()
}

///|
test "loop struct projections reject equal-width foreign nominal hints" {
  let module_ = @wat.parse(
    (
      #|(module
      #| (rec (type $node (struct (field i64) (field (ref null $node)))))
      #| (type $other (struct (field f64) (field (ref null $node))))
      #| (func (param (ref null $node)) (result i64) (local $sum i64)
      #|   block $done
      #|     loop $walk
      #|       local.get 0 ref.is_null br_if $done
      #|       local.get $sum local.get 0 ref.as_non_null struct.get $node 0
      #|       i64.add local.set $sum
      #|       local.get 0 ref.as_non_null struct.get $node 1 local.set 0
      #|       br $walk
      #|     end
      #|   end
      #|   local.get $sum)
      #| (func (param (ref $other)) (result f64)
      #|   local.get 0 struct.get $other 0))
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
  let good = store.alloc_struct(0, [I64(42L), Null], instance~)
  let other = store.alloc_struct(1, [F64(3.0), Null], instance~)
  let sum = fn(object : Int32) -> Array[Int64] raise @jit.JITTrap {
    context.jit_module.call_with_context(
      context.jit_module.get_func(0).unwrap(),
      [(object + 1).to_int64() << 1],
    )
  }
  assert_eq(sum(good), [42L])
  context.jit_module.call_with_context(
    context.jit_module.get_func(1).unwrap(),
    [(other + 1).to_int64() << 1],
  )
  |> ignore
  try sum(other) catch {
    JITTrap(_, message) => assert_true(message.contains("unreachable"))
    error => fail(error.to_string())
  } noraise {
    _ => fail("a cached foreign nominal layout entered a typed loop")
  }
  assert_eq(sum(good), [42L])
}

///|
test "subtype struct views recheck registry replacement clear and object identity" {
  let module_ = @wat.parse(
    (
      #|(module
      #| (type $base (sub (struct (field i64))))
      #| (type $child (sub $base (struct (field i64) (field i32))))
      #| (type $leaf (sub $child (struct (field i64) (field i32))))
      #| (type $wrong (struct (field i64)))
      #| (func (param (ref $base) i32) (result i64) (local $value i64)
      #|  loop $read
      #|    local.get 0 struct.get $base 0 local.set $value
      #|    local.get 1 i32.const 1 i32.sub local.tee 1 br_if $read
      #|  end
      #|  local.get $value)
      #| (func (param (ref $child)) (result i32)
      #|  local.get 0 struct.get $child 1))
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
  let ids = instance.canonical_type_indices
  let mut count = 0
  for identity in ids {
    count = count.max(identity + 1)
  }
  let parents = Array::make(count, -1)
  parents[ids[1]] = ids[0]
  parents[ids[2]] = ids[1]
  let registry = @wasmoon_jit.NativeCallableRegistry()
  registry.replace(parents, [])
  context.jit_module.bind_callable_registry(registry, ids[:].to_owned(), [])
  for object_type in [1, 2] {
    let object = store.alloc_struct(object_type, [I64(42L), I32(17)], instance~)
    let roots = store.pin_gc_roots([StructRef(object)])
    defer roots.release()
    let read = fn() raise @jit.JITTrap {
      context.jit_module.call_with_context(
        context.jit_module.get_func(0).unwrap(),
        [(object + 1).to_int64() << 1, 3L],
      )
    }
    let rejected = fn(change : String) raise {
      try read() catch {
        JITTrap(_, message) => assert_true(message.contains("unreachable"))
        error => fail(error.to_string())
      } noraise {
        _ => fail("a stale subtype admission survived \{change}")
      }
    }
    assert_eq(read(), [42L])
    assert_eq(
      context.jit_module.call_with_context(
        context.jit_module.get_func(1).unwrap(),
        [(object + 1).to_int64() << 1],
      ),
      [17L],
    )
    assert_eq(read(), [42L])
    registry.replace(Array::make(count, -1), [])
    rejected("parent replacement")
    // A parent sentinel is not a type, even when it equals a rebound
    // local entry. The preceding child read warmed the physical prefix.
    let missing_base = ids[:].to_owned()
    missing_base[0] = -1
    context.jit_module.bind_callable_registry(registry, missing_base, [])
    rejected("rebinding the target to a missing identity")
    let out_of_range_parents = Array::make(count, -1)
    out_of_range_parents[ids[object_type]] = count
    registry.replace(out_of_range_parents, [])
    missing_base[0] = count
    context.jit_module.bind_callable_registry(registry, missing_base, [])
    rejected("rebinding the target to an out-of-range identity")
    context.jit_module.bind_callable_registry(registry, ids[:].to_owned(), [])
    registry.replace(parents, [])
    assert_eq(read(), [42L])
    registry.clear()
    rejected("registry clear")
    registry.replace(parents, [])
    assert_eq(read(), [42L])
    let heap = store.native_heap().unwrap()
    heap.set_runtime_type(object, ids[3])
    if object_type == 1 {
      // Exact physical access retains its existing semantics, but may not
      // publish a nominal subtype hint for a different runtime identity.
      assert_eq(
        context.jit_module.call_with_context(
          context.jit_module.get_func(1).unwrap(),
          [(object + 1).to_int64() << 1],
        ),
        [17L],
      )
    }
    rejected("object runtime type replacement")
    heap.set_runtime_type(object, ids[object_type])
    assert_eq(read(), [42L])
    assert_true(heap.verify())
  }
}

///|
test "adjacent exact cast rechecks the live registry before using a warm view" {
  let module_ = @wat.parse(
    (
      #|(module
      #| (type $wanted (struct (field i64)))
      #| (type $other (struct (field f64)))
      #| (func (param (ref null any)) (result i64)
      #|   local.get 0 ref.cast (ref $wanted) struct.get $wanted 0))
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
  let ids = instance.canonical_type_indices[:].to_owned()
  let count = ids[0].max(ids[1]) + 1
  let parents = Array::make(count, -1)
  let registry = @wasmoon_jit.NativeCallableRegistry()
  registry.replace(parents, [])
  context.jit_module.bind_callable_registry(registry, ids, [])
  let object = store.alloc_struct(0, [I64(42L)], instance~)
  let roots = store.pin_gc_roots([StructRef(object)])
  defer roots.release()
  let read = fn() raise @jit.JITTrap {
    context.jit_module.call_with_context(
      context.jit_module.get_func(0).unwrap(),
      [(object + 1).to_int64() << 1],
    )
  }
  let rejected = fn() raise {
    try read() catch {
      JITTrap(_, message) => assert_true(message.contains("cast failure"))
      error => fail(error.to_string())
    } noraise {
      _ => fail("the cast reused a view without a live type proof")
    }
  }
  assert_eq(read(), [42L])
  assert_eq(read(), [42L])
  registry.clear()
  rejected()
  registry.replace(parents, [])
  assert_eq(read(), [42L])
  context.jit_module.bind_callable_registry(registry, [count, ids[1]], [])
  rejected()
  context.jit_module.bind_callable_registry(registry, ids, [])
  assert_eq(read(), [42L])
  let heap = store.native_heap().unwrap()
  heap.set_runtime_type(object, ids[1])
  rejected()
  heap.set_runtime_type(object, ids[0])
  assert_eq(read(), [42L])
  assert_true(heap.verify())
}

///|
test "offset struct projections follow heap and type rebinding" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $expected (struct (field i64)))
      #|  (type $other (struct (field i32)))
      #|  (func (param (ref $expected)) (result i64)
      #|    local.get 0 struct.get $expected 0))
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
  let jit = context.jit_module
  let ids = store.native_type_indices(instance)
  let original = store.native_heap().unwrap()
  let expected = store.alloc_struct(0, [I64(42L)], instance~)
  let other = store.alloc_struct(1, [I32(37)], instance~)
  let read = fn(reference : Int64) raise @jit.JITTrap {
    jit.call_with_context(jit.get_func(0).unwrap(), [reference])
  }
  let rejected = fn(reference : Int64) raise {
    try read(reference) catch {
      JITTrap(_, message) => assert_true(message.contains("unreachable"))
      error => fail(error.to_string())
    } noraise {
      _ => fail("read accepted a different struct binding")
    }
  }
  jit.set_gc_heap(original.get_ptr())
  assert_eq(read(original.encode_ref_word(expected)), [42L])

  // Reuse the same canonical identity and header count in a different heap.
  // Only the physical prefix distinguishes it from the original layout.
  let replacement = @wasmoon_jit.CHeap()
  defer replacement.free()
  assert_true(replacement.get_ptr().define_layout(ids[0], [4], false))
  let foreign = replacement.alloc_struct(0, [I32(99)], runtime_type=ids[0])
  jit.set_gc_heap(replacement.get_ptr())
  rejected(replacement.encode_ref_word(foreign))

  jit.set_gc_heap(original.get_ptr())
  assert_eq(read(original.encode_ref_word(expected)), [42L])
  let registry = store.native_callable_registry().unwrap()
  jit.bind_callable_registry(registry, [ids[1], ids[1]], [])
  rejected(original.encode_ref_word(expected))
  rejected(original.encode_ref_word(other))
  jit.bind_callable_registry(registry, ids, [])
  assert_eq(read(original.encode_ref_word(expected)), [42L])
  assert_true(original.verify())
  assert_true(replacement.verify())
}

///|
test "tableless closure call_ref subtype views and scoped constructor roots verify across collections" {
  let module_ = @wat.parse(
    (
      #|(module
      #|  (type $tree (sub (struct (field i32))))
      #|  (type $leaf (sub final $tree (struct (field i32) (field i32))))
      #|  (type $node (sub final $tree (struct (field i32) (field (ref $tree)) (field (ref $tree)))))
      #|  (rec
      #|    (type $apply_fn (func (param (ref $closure) i32) (result i32)))
      #|    (type $closure (sub (struct (field (ref null $apply_fn)))))
      #|  )
      #|  (type $adder (sub final $closure (struct (field (ref null $apply_fn)) (field i32))))
      #|  (type $wide_leaf (sub final $tree (struct
      #|    (field i32) (field i32) (field i32) (field i32)
      #|    (field i32) (field i32) (field i32) (field i32)
      #|    (field i32) (field i32) (field i32) (field i32)
      #|    (field i32) (field i32) (field i32) (field i32)
      #|    (field i32))))
      #|  (elem declare func $add_bias)
      #|  (func $add_bias (type $apply_fn) (param $env (ref $closure)) (param $x i32) (result i32)
      #|    local.get $env
      #|    ref.cast (ref $adder)
      #|    struct.get $adder 1
      #|    local.get $x
      #|    i32.add)
      #|  (func $wide_tag (param $t (ref $tree)) (result i32)
      #|    local.get $t
      #|    struct.get $tree 0)
      #|  (func $build (param $depth i32) (param $seed i32) (result (ref $tree))
      #|    local.get $depth
      #|    i32.const 0
      #|    i32.le_s
      #|    if (result (ref $tree))
      #|      i32.const 0
      #|      local.get $seed
      #|      struct.new $leaf
      #|    else
      #|      i32.const 1
      #|      local.get $depth
      #|      i32.const 1
      #|      i32.sub
      #|      local.get $seed
      #|      i32.const 1
      #|      i32.add
      #|      call $build
      #|      local.get $depth
      #|      i32.const 1
      #|      i32.sub
      #|      local.get $seed
      #|      i32.const 2
      #|      i32.add
      #|      call $build
      #|      struct.new $node
      #|    end)
      #|  (func $eval (param $t (ref $tree)) (param $f (ref $closure)) (result i32)
      #|    (local $leaf_ref (ref $leaf))
      #|    (local $node_ref (ref $node))
      #|    local.get $t
      #|    struct.get $tree 0
      #|    i32.eqz
      #|    if (result i32)
      #|      local.get $t
      #|      ref.cast (ref $leaf)
      #|      local.tee $leaf_ref
      #|      drop
      #|      local.get $f
      #|      local.get $leaf_ref
      #|      struct.get $leaf 1
      #|      local.get $f
      #|      struct.get $closure 0
      #|      call_ref $apply_fn
      #|    else
      #|      local.get $t
      #|      ref.cast (ref $node)
      #|      local.tee $node_ref
      #|      struct.get $node 1
      #|      local.get $f
      #|      call $eval
      #|      local.get $node_ref
      #|      struct.get $node 2
      #|      local.get $f
      #|      call $eval
      #|      i32.add
      #|    end)
      #|  (func (export "run") (param $rounds i32) (param $use_null i32) (result i32)
      #|    (local $i i32)
      #|    (local $acc i32)
      #|    (local $fn_ref (ref null $apply_fn))
      #|    local.get $use_null
      #|    if (result (ref null $apply_fn))
      #|      ref.null $apply_fn
      #|    else
      #|      ref.func $add_bias
      #|    end
      #|    local.set $fn_ref
      #|    i32.const 7
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 0
      #|    i32.const 99
      #|    struct.new $wide_leaf
      #|    call $wide_tag
      #|    local.set $acc
      #|    block $done
      #|      loop $again
      #|        local.get $i
      #|        local.get $rounds
      #|        i32.ge_s
      #|        br_if $done
      #|        i32.const 6
      #|        local.get $i
      #|        call $build
      #|        local.get $fn_ref
      #|        i32.const 5
      #|        struct.new $adder
      #|        call $eval
      #|        local.get $acc
      #|        i32.add
      #|        local.set $acc
      #|        local.get $i
      #|        i32.const 1
      #|        i32.add
      #|        local.set $i
      #|        br $again
      #|      end
      #|    end
      #|    local.get $acc))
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
  let heap = store.native_heap().unwrap()
  let interp_sum = @executor.call_exported_func(store, instance, "run", [
    I32(8),
    I32(0),
  ])
  assert_eq(interp_sum, [I32(8967)])
  set_allocation_budget(heap.get_ptr(), 512L)
  let collections_before = heap.get_total_collections()
  let sum = context.call_core_func(store, instance, 4, [I32(8), I32(0)])
  assert_eq(sum, interp_sum)
  inspect(heap.get_total_collections() > collections_before, content="true")
  inspect(heap.verify(), content="true")
  let run = context.jit_module.get_func(4).unwrap()
  let trapped = try {
    context.jit_module.call_with_context(run, [1L, 1L]) |> ignore
    "no trap"
  } catch {
    JITTrap(_, message) => message
    error => fail(error.to_string())
  }
  inspect(trapped.contains("null"), content="true")
  inspect(heap.verify(), content="true")
}
