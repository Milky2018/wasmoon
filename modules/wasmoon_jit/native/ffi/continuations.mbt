///|
priv type ContinuationBridge

///|
priv type ContinuationStorage

///|
#external
priv type ContinuationCreateRequest

///|
priv struct ContinuationState {
  storage : ContinuationStorage
  mut closed : Bool
  mut quota_bound : Bool
  mut quota : Quota
}

///|
/// Store-owned continuation identities. The bridge retains state, while state
/// owns physical storage and never retains the bridge or a native context.
struct NativeContinuationArena {
  state : ContinuationState
  bridge : ContinuationBridge
}

///|
extern "c" fn ContinuationStorage::new() -> ContinuationStorage = "wasmoon_continuation_storage_new"

///|
#borrow(self)
extern "c" fn ContinuationStorage::clear(self : ContinuationStorage) -> Unit = "wasmoon_continuation_storage_clear"

///|
#borrow(self)
extern "c" fn ContinuationStorage::count(self : ContinuationStorage) -> Int32 = "wasmoon_continuation_storage_count"

///|
#borrow(self)
extern "c" fn ContinuationStorage::lookup(
  self : ContinuationStorage,
  reference : Int64,
) -> Int64 = "wasmoon_continuation_lookup"

///|
#borrow(self)
extern "c" fn ContinuationStorage::reclaim(self : ContinuationStorage) -> Unit = "wasmoon_continuation_storage_reclaim"

///|
#borrow(self)
extern "c" fn ContinuationStorage::has_entries(
  self : ContinuationStorage,
) -> Bool = "wasmoon_continuation_has_entries"

///|
#borrow(self, quota)
extern "c" fn ContinuationStorage::create(
  self : ContinuationStorage,
  request : ContinuationCreateRequest,
  quota : Quota,
) -> Int64 = "wasmoon_continuation_storage_create"

///|
extern "c" fn continuation_body_gc_roots(body : Int64) -> FixedArray[Int64] = "wasmoon_continuation_body_gc_roots"

///|
fn ContinuationState::ContinuationState() -> ContinuationState {
  {
    storage: ContinuationStorage::new(),
    closed: false,
    quota_bound: false,
    quota: unlimited(),
  }
}

///|
fn ContinuationState::create(
  self : ContinuationState,
  request : ContinuationCreateRequest,
) -> Int64 {
  guard !self.closed else { return 8L }
  if self.quota_bound {
    self.storage.reclaim()
    guard acquire(self.quota, 1L) else { return 27L }
  }
  let reference = self.storage.create(request, self.quota)
  // Zero denotes allocation failure before the body took ownership of quota.
  if reference == 0L {
    if self.quota_bound {
      release(self.quota, 1L)
    }
    return 9L
  }
  reference
}

///|
#borrow(state, storage)
extern "c" fn ContinuationBridge::allocate(
  state : ContinuationState,
  storage : ContinuationStorage,
  create : FuncRef[(ContinuationState, ContinuationCreateRequest) -> Int64],
) -> ContinuationBridge = "wasmoon_continuation_arena_new"

///|
#borrow(self)
extern "c" fn ContinuationBridge::is_available(
  self : ContinuationBridge,
) -> Bool = "wasmoon_continuation_arena_is_available"

///|
pub fn NativeContinuationArena::new() -> NativeContinuationArena raise NativeAllocationError {
  let state = ContinuationState()
  let bridge = ContinuationBridge::allocate(state, state.storage, fn(
    state,
    request,
  ) {
    state.create(request)
  })
  guard bridge.is_available() else { raise OutOfMemory }
  { state, bridge, }
}

///|
pub fn NativeContinuationArena::clear(self : NativeContinuationArena) -> Unit {
  self.state.closed = true
  self.state.storage.clear()
}

///|
pub fn NativeContinuationArena::gc_roots(
  self : NativeContinuationArena,
  reference : Int64,
) -> FixedArray[Int64] {
  continuation_body_gc_roots(self.state.storage.lookup(reference))
}

///|
pub fn NativeContinuationArena::reclaim_retired(
  self : NativeContinuationArena,
) -> Unit {
  self.state.storage.reclaim()
}

///|
pub fn NativeContinuationArena::is_live(
  self : NativeContinuationArena,
  reference : Int64,
) -> Bool {
  self.state.storage.lookup(reference) != 0L
}

///|
pub fn NativeContinuationArena::bind_quota(
  self : NativeContinuationArena,
  quota : Quota,
) -> Bool {
  guard !self.state.closed &&
    !self.state.quota_bound &&
    self.state.storage.count() == 0 else {
    return false
  }
  self.state.quota = quota
  self.state.quota_bound = true
  true
}

///|
#borrow(self, bridge)
extern "c" fn JITContext::bind_continuation_bridge(
  self : JITContext,
  bridge : ContinuationBridge,
) -> Unit = "wasmoon_continuation_arena_bind"

///|
pub fn JITContext::bind_continuation_arena(
  self : JITContext,
  arena : NativeContinuationArena,
) -> Unit {
  self.bind_continuation_bridge(arena.bridge)
}

///|
#borrow(self)
extern "c" fn JITContext::has_continuation_arena(self : JITContext) -> Bool = "wasmoon_continuation_arena_is_bound"

///|
#borrow(self, roots)
extern "c" fn JITContext::define_continuation_type_raw(
  self : JITContext,
  index : Int32,
  trampoline : Int64,
  params : Int32,
  results : Int32,
  roots : FixedArray[Int32],
) -> Bool = "wasmoon_continuation_define_type"

///|
pub fn JITContext::define_continuation_type(
  self : JITContext,
  index : Int32,
  trampoline : Int64,
  params : Int32,
  results : Int32,
  roots : FixedArray[Int32],
) -> Bool {
  guard index >= 0 &&
    params >= 0 &&
    results >= 0 &&
    params <= 0x7fffffff - results &&
    roots.length() == params else {
    return false
  }
  if !self.has_continuation_arena() {
    let arena = NativeContinuationArena::new() catch { _ => return false }
    self.bind_continuation_arena(arena)
  }
  self.define_continuation_type_raw(index, trampoline, params, results, roots)
}

///|
/// Whether any published handles are live.
pub fn NativeContinuationArena::has_entries(
  self : NativeContinuationArena,
) -> Bool {
  self.state.storage.has_entries()
}
