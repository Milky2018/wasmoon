///|
#borrow(storage)
extern "c" fn test_generation(
  storage : ContinuationStorage,
  next : Int32,
) -> Unit = "wasmoon_test_continuation_generation"

///|
extern "c" fn continuation_body_close(body : Int64) -> Unit = "wasmoon_continuation_body_close"

///|
#borrow(state, context)
extern "c" fn test_create_continuation(
  state : ContinuationState,
  context : JITContext,
  create : FuncRef[(ContinuationState, ContinuationCreateRequest) -> Int64],
) -> Int64 = "wasmoon_test_create_continuation"

///|
test "unpublished continuation bodies and parked roots retire before arena close" {
  for with_heap in [false, true] {
    let arena = NativeContinuationArena::new()
    defer arena.clear()
    let context = JITContext::new(0)
    context.bind_continuation_arena(arena)
    let heap = if with_heap {
      GCHeapHandle::new(65536L)
    } else {
      GCHeapHandle::null()
    }
    c_jit_gc_set_heap_managed(context, heap)
    let quota = Quota(1L)
    assert_true(arena.bind_quota(quota))
    // Exhaustion happens after body/value/root allocation, inside publication.
    test_generation(arena.state.storage, 0x7fffffff)
    for _ in 0..<16 {
      assert_eq(
        test_create_continuation(arena.state, context, fn(state, request) {
          state.create(request)
        }),
        9L,
      )
      arena.reclaim_retired()
      assert_eq(arena.state.storage.count(), 0)
      assert_false(arena.has_entries())
      assert_eq(quota.used(), 0L)
      if with_heap {
        assert_eq(heap.execution_roots().length(), 0)
      }
    }
    // A fresh identity succeeds in the same storage/heap after failed attempts.
    test_generation(arena.state.storage, 0)
    assert_eq(
      test_create_continuation(arena.state, context, fn(state, request) {
        let reference = state.create(request)
        guard reference < 0L else { return 1L }
        let body = state.storage.lookup(reference)
        guard body > 0L else { return 2L }
        continuation_body_close(body)
        state.storage.reclaim()
        reference
      }),
      -1L,
    )
    assert_eq(arena.state.storage.count(), 0)
    assert_eq(quota.used(), 0L)
  }
}

///|
test "slot reuse rejects a stale generation and preserves higher slots" {
  let arena = NativeContinuationArena::new()
  defer arena.clear()
  let context = JITContext::new(0)
  context.bind_continuation_arena(arena)
  let quota = Quota(3L)
  assert_true(arena.bind_quota(quota))
  let code = test_create_continuation(arena.state, context, fn(state, request) {
    let first = state.create(request)
    let second = state.create(request)
    let storage = state.storage
    let survivor = storage.lookup(second)
    guard first < 0L && second < 0L && survivor != 0L else { return 1L }
    continuation_body_close(storage.lookup(first))
    state.storage.reclaim()
    let third = state.create(request)
    guard third < 0L && third != first && storage.lookup(first) == 0L else {
      return 2L
    }
    guard storage.count() == 2 && storage.lookup(second) == survivor else {
      return 3L
    }
    let replacement = storage.lookup(third)
    guard replacement != 0L && replacement != survivor else { return 4L }
    continuation_body_close(replacement)
    continuation_body_close(survivor)
    storage.reclaim()
    0L
  })
  assert_eq(code, 0L)
  assert_eq(quota.used(), 0L)
  assert_false(arena.has_entries())
}
