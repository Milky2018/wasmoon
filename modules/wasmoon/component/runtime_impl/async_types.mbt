///|
#derive(Debug, Eq)
pub(all) enum ComponentValue {
  Bool(Bool)
  S8(Int32)
  U8(Int32)
  S16(Int32)
  U16(Int32)
  S32(Int32)
  U32(Int32)
  S64(Int64)
  U64(Int64)
  F32(Float)
  F64(Double)
  Char(Char)
  String(String)
  /// Internal canonical transport; embedding boundaries expose String instead.
  EncodedString(String, StringEncoding, Int32)
  /// Borrowed only while lowering an immediate synchronous guest call.
  GuestString(CanonicalGuestString)
  ErrorContext(String)
  List(Array[ComponentValue])
  Tuple(Array[ComponentValue])
  /// Canonical ABI representation for variants/options/results.
  /// `tag` is the case index, and `payload` is the case payload (if any).
  Variant(Int32, ComponentValue?)
  // Resource representation after a borrow crosses into the component
  // instance that implements its resource type.
  ResourceValue(Int32)
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for ComponentValue with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
/// Embedding-owned cleanup associated with an owned host resource handle.
struct HostResourceDestructor {
  drop : (Int32) -> Unit
}

///|
impl Debug for HostResourceDestructor with fn to_repr(_self) {
  Repr::literal("HostResourceDestructor")
}

///|
pub fn HostResourceDestructor::HostResourceDestructor(
  drop : (Int32) -> Unit,
) -> HostResourceDestructor {
  { drop, }
}

///|
pub fn HostResourceDestructor::destroy(
  self : HostResourceDestructor,
  rep : Int32,
) -> Unit {
  (self.drop)(rep)
}

///|
#derive(Debug)
struct TaskReturnContract {
  result : ValType?
  types : Array[TypeDef?]
  resources : CanonResources
  owner_component_id : Int32
}

///|
#derive(Debug)
struct CanonResources {
  mem_addr : Int32?
  realloc : CanonicalRealloc?
  post_return : CoreFuncRef?
  encoding : StringEncoding
  gc_abi : Bool
}

///|
#derive(Debug)
pub(all) struct ResourceHandle {
  type_id : Int32
  rep : Int32
  dtor : CoreFuncRef?
  host_dtor : HostResourceDestructor?
  kind : ResourceKind
  impl_component_id : Int32
  own : Bool
  borrow_scope : Int64?
  num_lends : Ref[Int32]
}

///|
#derive(Debug)
pub(all) struct ResourceTable {
  id : Int32
  next_handle : Ref[Int32]
  free_handles : Ref[Array[Int32]]
  entries : Ref[Map[Int32, ResourceHandle]]
  // Error contexts use a separate per-component handle namespace.
  error_contexts : ConcurrentMap[Int32, String]
  next_error_context : Ref[Int32]
}

///|
let resource_table_id_counter : Ref[Int32] = Ref(0)

///|
pub fn ResourceTable::ResourceTable(
  resources~ : ConcurrentResources = ConcurrentResources(),
) -> ResourceTable {
  let id = resource_table_id_counter.val
  resource_table_id_counter.val = id + 1
  // Resource handle 0 is invalid; error-context handles start at 0.
  {
    id,
    next_handle: Ref(1),
    free_handles: Ref([]),
    entries: Ref(Map([])),
    error_contexts: ConcurrentMap(resources),
    next_error_context: Ref(0),
  }
}

///|
fn alloc_handle_index(
  next_handle : Ref[Int32],
  free_handles : Ref[Array[Int32]],
) -> (Int32, Bool) {
  if free_handles.val.length() > 0 {
    (free_handles.val.remove(free_handles.val.length() - 1), true)
  } else {
    let handle = next_handle.val
    next_handle.val = handle + 1
    (handle, false)
  }
}

///|
pub fn ResourceTable::alloc(
  self : ResourceTable,
  entry : ResourceHandle,
) -> Int32 {
  let (handle, _from_free) = alloc_handle_index(
    self.next_handle,
    self.free_handles,
  )
  let entries = self.entries.val
  entries.set(handle, entry)
  self.entries.val = entries
  handle
}

///|
pub fn ResourceTable::get(
  self : ResourceTable,
  handle : Int32,
) -> ResourceHandle? {
  self.entries.val.get(handle)
}

///|
pub fn ResourceTable::free(
  self : ResourceTable,
  handle : Int32,
) -> ResourceHandle? {
  let entry = self.entries.val.get(handle)
  if entry is Some(_) {
    let entries = self.entries.val
    entries.remove(handle)
    self.entries.val = entries
    self.free_handles.val.push(handle)
  }
  entry
}

///|
fn resource_handle_index_text(handle : Int32) -> String {
  handle.reinterpret_as_uint().to_string()
}

///|
fn registered_resource_table(
  async_state : AsyncState,
  table : ResourceTable,
) -> ResourceTable {
  match async_state.resource_tables.get(table.id) {
    Some(registered) => registered
    None => table
  }
}

///|
#derive(Debug)
pub(all) struct StreamEndpoint {
  stream_id : Int32
  is_readable : Bool
  // Set once an operation observed that the opposite end was dropped; subsequent
  // reads/writes/lifts should trap (component-spec "done" semantics).
  notified_peer_dropped : Ref[Bool]
  in_waitable_set : Ref[Bool]
}

///|
#derive(Debug)
struct PendingStreamRead {
  // Memory where the read buffer lives (from the canonical options of stream.read).
  // Writes can come from a different component instance/memory, so we must keep
  // enough info to write into the *reader* memory.
  payload_type : CanonicalPayloadType
  mem_addr : Int32?
  realloc : CanonicalRealloc?
  encoding : StringEncoding
  // Resource table of the reader component instance (used to transfer `own` resources).
  reader_table : ResourceTable
  ptr : Int64
  // Element count requested by the read.
  len : Int32
  // Number of elements already written into the buffer.
  filled : Int32
  // Readable endpoint handle (waitable index) that initiated this pending read.
  reader_handle : Int32
  // Whether we've already enqueued a STREAM_READ event for this pending read.
  event_enqueued : Bool
}

///|
#derive(Debug)
struct PendingStreamWrite {
  // Resource table of the writer component instance (used to transfer `own` resources).
  writer_table : ResourceTable
  // Lifted values retain the writer type environment until rendezvous.
  buf : CanonicalPayload
  // Element count is independent of byte length for zero-sized payloads.
  count : Int32
  // Number of elements already consumed by a read.
  sent : Int32
  // Writable endpoint handle (waitable index) that initiated this pending write.
  writer_handle : Int32
  // Whether we've already enqueued a STREAM_WRITE event for this pending write.
  event_enqueued : Bool
  // For sync (non-async) stream.write, defer completion by one cooperative yield once
  // the write becomes fully consumed. This gives the reader a chance to drop the
  // readable end before the writer observes completion (tests/upstream/component-model/upstream/async/sync-streams).
  defer_complete : Bool
}

///|
#derive(Debug)
struct StreamState {
  // Whether guest endpoints in the same component may copy this payload.
  allows_intra_component : Bool
  pending_read : PendingStreamRead?
  pending_write : PendingStreamWrite?
  readable_dropped : Bool
  writable_dropped : Bool
}

///|
#derive(Debug)
pub(all) enum HostValueStreamPoll {
  Pending
  Values(Array[ComponentValue])
  Closed
}

///|
struct HostValueStream {
  payload_ty : ValType
  types : Array[TypeDef?]
  values : Array[ComponentValue]
  next : Ref[Int32]
  pull : ((Int32) -> HostValueStreamPoll raise ComponentRuntimeError)?
  cancel : (() -> Unit)?
  closed : Ref[Bool]
}

///|
impl Debug for HostValueStream with fn to_repr(_self) {
  Repr::literal("HostValueStream")
}

///|
#derive(Debug)
pub(all) struct StreamTable {
  concurrent_resources : ConcurrentResources
  mut next_stream_id : Int32
  // Keyed by `handle_key(component_id, local_handle)`.
  endpoints : ConcurrentMap[Int64, StreamEndpoint]
  streams : ConcurrentMap[Int32, StreamState]
  host_values : Map[Int32, HostValueStream]
}

///|
pub fn StreamTable::StreamTable(
  resource_budget~ : @runtime.ResourceBudget? = None,
) -> StreamTable {
  let concurrent_resources = ConcurrentResources(budget=resource_budget)
  {
    concurrent_resources,
    next_stream_id: 0,
    endpoints: ConcurrentMap(concurrent_resources),
    streams: ConcurrentMap(concurrent_resources),
    host_values: Map([]),
  }
}

///|
fn cleanup_closed_stream(table : StreamTable, stream_id : Int32) -> Unit {
  guard table.streams.get(stream_id) is Some(state) &&
    state.readable_dropped &&
    state.writable_dropped else {
    return
  }
  for (_, endpoint) in table.endpoints {
    if endpoint.stream_id == stream_id {
      return
    }
  }
  table.host_values.remove(stream_id)
  table.streams.remove(stream_id)
}

///|
fn cleanup_closed_future(async_state : AsyncState, future_id : Int32) -> Unit {
  guard async_state.futures.get(future_id) is Some(state) &&
    state.readable_dropped &&
    state.writable_dropped else {
    return
  }
  for (_, endpoint) in async_state.future_endpoints {
    if endpoint.future_id == future_id {
      return
    }
  }
  async_state.host_future_values.remove(future_id)
  async_state.futures.remove(future_id)
}

///|
/// Async/task/waitable state shared across a whole component instantiation tree.
///
/// Waitable/stream/future/subtask handle numbers are per component instance (resource_table.id).
/// Internally we key maps by `handle_key(component_id, local_handle)` to avoid collisions.
#derive(Debug)
pub(all) struct AsyncState {
  concurrent_resources : ConcurrentResources
  // A core trap rejects new host calls; admitted continuations may still resume.
  trapped : Ref[Bool]
  core_engine : CoreExecutionEngine
  // Per-component handle allocator for waitables/streams/futures/subtasks/threads.
  // Handle 0 is invalid; allocation starts at 1 (matches component model ABI).
  next_handle_by_component : Map[Int32, Int32]
  free_handles_by_component : Map[Int32, Array[Int32]]
  // Shared stream table (streams share the same handle space as waitables/subtasks).
  stream_table : StreamTable
  resource_tables : Map[Int32, ResourceTable]
  // Embedding-owned reactor hook for asynchronous host calls. It blocks until
  // at least one registered external operation may make progress.
  host_event_loop : Ref[HostEventLoop?]

  // Task stack + per-task state (used by canon task.return/context.*).
  task_stack : Array[Int64]
  tasks : TaskRegistry
  // Explicit guest threads keyed by `handle_key(owner_component_id, local_handle)`.
  threads : ConcurrentMap[Int64, GuestThread]
  // Whether the currently executing task is allowed to block.
  mut task_can_block : Bool
  can_block_stack : Array[Bool]

  // True while executing an async callback (used to conservatively reject re-entrancy).
  mut in_async_callback : Bool

  // Waitable sets and event queues.
  waitable_sets : ConcurrentMap[Int64, WaitableSet]
  waitable_to_set : Map[Int64, Int64]
  event_revision : Ref[Int32]
  waitable_events : Map[Int64, Array[WaitEvent]]
  sync_waitable_users : Map[Int64, Int64]

  // Subtasks created by `canon lower ... async`.
  inflight_by_instance : Map[Int32, Int32]
  pending_by_instance : Map[Int32, Array[Int64]]
  // Round-robin cursor for the single-threaded host task scheduler.
  mut scheduler_cursor : Int64?

  // Futures created by `canon future.new`.
  mut next_future_id : Int32
  futures : ConcurrentMap[Int32, FutureState]
  future_endpoints : ConcurrentMap[Int64, FutureEndpoint]
  host_future_values : Map[Int32, HostFutureValue]

  // Per-component backpressure counter used by `canon backpressure.*`.
  // Matches Wasmtime behavior: enabled when > 0; valid range is u16.
  backpressure_by_instance : Map[Int32, Int32]
}

///|
#derive(Debug)
struct WaitEvent {
  // Component instance id where this waitable index is valid.
  owner_component_id : Int32
  code : Int32
  index : Int32
  payload : Int32
}

///|
#derive(Debug)
struct WaitableSet {
  // Local index (per component instance).
  id : Int32
  members : Map[Int32, Bool]
  queue : Array[WaitEvent]
  // Number of active waiters; dropping a set with waiters traps.
  waiters : Array[Int32]
}

///|
#derive(Debug)
struct FutureEndpoint {
  future_id : Int32
  is_readable : Bool
  // Component instance id where this future was created (resource_table.id).
  creator_component_id : Int32
  in_waitable_set : Ref[Bool]
}

///|
#derive(Debug)
struct PendingFutureRead {
  // Memory where the read pointer lives (from the canonical options of future.read).
  // Writes can come from a different component instance/memory.
  payload_type : CanonicalPayloadType
  mem_addr : Int32?
  realloc : CanonicalRealloc?
  encoding : StringEncoding
  // Resource table of the reader component instance.
  reader_table : ResourceTable
  // For typed futures, write the payload at `ptr`.
  ptr : Int64
  // The readable endpoint that initiated this pending read.
  reader_component_id : Int32
  reader_handle : Int32
}

///|
#derive(Debug)
struct PendingFutureWrite {
  // The writable endpoint that initiated this pending write.
  writer_component_id : Int32
  writer_handle : Int32
  // Pending write value (already loaded from memory if needed).
  payload : CanonicalPayload
}

///|
#derive(Debug)
struct FutureState {
  // The element type of this future; used for intra-component checks.
  payload_ty : ValType?
  pending_read : PendingFutureRead?
  pending_write : PendingFutureWrite?
  readable_dropped : Bool
  writable_dropped : Bool
  // Set once a read has completed (COMPLETED or DROPPED).
  read_done : Bool
  // Distinguish successful completion from notification that the reader dropped.
  write_succeeded : Bool
  write_observed_readable_drop : Bool
  // True once a value has been provided via `future.write` (even if it blocked).
  wrote_value : Bool
}

///|
#derive(Debug)
pub(all) enum HostFutureValuePoll {
  Pending
  Ready(ComponentValue)
}

///|
struct HostFutureValue {
  payload_ty : ValType
  types : Array[TypeDef?]
  value : Ref[ComponentValue?]
  pull : (() -> HostFutureValuePoll raise ComponentRuntimeError)?
  cancel : (() -> Unit raise ComponentRuntimeError)?
}

///|
impl Debug for HostFutureValue with fn to_repr(_self) {
  Repr::literal("HostFutureValue")
}

///|
#derive(Debug, Eq)
enum GuestThreadPhase {
  NotStarted
  Suspended
  Completed
}

///|
#derive(Debug)
struct GuestThread {
  owner_component_id : Int32
  // Guest-visible local thread handle.
  handle : Int32
  // Root task that owns this thread.
  parent_task_id : Int64
  // Internal task id that owns the explicit thread continuation.
  task_id : Int64
  start_func : CoreFuncRef
  context : Int32
  mut phase : GuestThreadPhase
  mut scheduled : Bool
  mut waiting_ws : Int64?
  mut continuation : CoreContinuation?
}

///|
#derive(Debug, Eq)
enum SubtaskPhase {
  Starting
  Started
  Returned
}

///|
#derive(Debug)
enum SubtaskDriver {
  // Callback-driven: step using callback codes and waitable-set events.
  CallbackLifted(CallbackTask)
}

///|
#derive(Debug, Eq)
enum TaskStep {
  Blocked
  Progressed
  Done
}

///|
priv enum TaskCorePoll {
  CoreReady(Array[@types.Value])
  CorePending(TaskStep)
}

///|
#derive(Debug)
struct CallbackTask {
  func : ComponentFunc
  args : Array[ComponentValue]
  // The component instance id whose handle numbering `args` currently uses.
  // For nested component calls, stream/future readable handles are moved into
  // the callee's local handle space before entering core code.
  mut args_owner_component_id : Int32
  // Whether the initial call has been made (for callback-style tasks).
  mut started : Bool
  // The entry function or final callback has exited; guest threads may remain.
  mut main_finished : Bool
  // Latest callback code from the core task or callback.
  mut code : Int32
  // Waitable-set key (handle_key(owner_component_id, local_index)).
  mut waiting_set : Int64?
  // Lazily-created state for an asynchronous host function.
  mut host_future : HostFuture?
  mut cancelled : Bool
  // Exact core interpreter state captured at the suspension point.
  mut continuation : CoreContinuation?
}

///|
#derive(Debug)
struct SyncLowerState {
  task_id : Int64
  task : CallbackTask
}

///|
#derive(Debug)
struct Subtask {
  id : Int32
  // Detached subtasks are internal background tasks (spawned by sync-lowering)
  // that are never exposed as waitables; they are auto-cleaned up on return.
  detached : Bool
  mut phase : SubtaskPhase
  caller_table : ResourceTable
  callee_instance_id : Int32
  // Backpressure key: only one in-flight subtask per async-lowered core func.
  bp_key : Int32
  retptr : Int64
  mem_addr : Int32?
  result_ty : ValType?
  types : Array[TypeDef?]
  resources : CanonResources
  driver : SubtaskDriver
}

///|
pub fn AsyncState::AsyncState(
  stream_table : StreamTable,
  core_engine~ : CoreExecutionEngine = interpreter_core_execution_engine(),
) -> AsyncState {
  let concurrent_resources = stream_table.concurrent_resources
  {
    concurrent_resources,
    core_engine,
    next_handle_by_component: Map([]),
    free_handles_by_component: Map([]),
    stream_table,
    resource_tables: Map([]),
    host_event_loop: Ref(None),
    trapped: Ref(false),
    task_stack: [0L],
    // Use negative ids for internal tasks so they don't collide with the shared handle space.
    tasks: TaskRegistry(concurrent_resources),
    threads: ConcurrentMap(concurrent_resources),
    task_can_block: false,
    can_block_stack: [false],
    in_async_callback: false,
    waitable_sets: ConcurrentMap(concurrent_resources),
    waitable_to_set: Map([]),
    event_revision: Ref(0),
    waitable_events: Map([]),
    sync_waitable_users: Map([]),
    inflight_by_instance: Map([]),
    pending_by_instance: Map([]),
    scheduler_cursor: None,
    next_future_id: 0,
    futures: ConcurrentMap(concurrent_resources),
    future_endpoints: ConcurrentMap(concurrent_resources),
    host_future_values: Map([]),
    backpressure_by_instance: Map([]),
  }
}

///|
fn handle_key(component_id : Int32, local_handle : Int32) -> Int64 {
  (component_id.to_int64() << 32) | (local_handle.to_int64() & 0xFFFFFFFFL)
}

///|
fn key_local(handle_key : Int64) -> Int32 {
  (handle_key & 0xFFFFFFFFL).to_int()
}

///|
fn key_owner(handle_key : Int64) -> Int32 {
  (handle_key >> 32).to_int()
}

///|
fn find_stream_endpoint_key_by_local(
  async_state : AsyncState,
  local_handle : Int32,
  want_readable : Bool,
) -> Int64? {
  for (k, ep) in async_state.stream_table.endpoints.iter() {
    if key_local(k) == local_handle && ep.is_readable == want_readable {
      return Some(k)
    }
  }
  None
}

///|
fn find_future_endpoint_key_by_local(
  async_state : AsyncState,
  local_handle : Int32,
  want_readable : Bool,
) -> Int64? {
  for (k, ep) in async_state.future_endpoints.iter() {
    if key_local(k) == local_handle && ep.is_readable == want_readable {
      return Some(k)
    }
  }
  None
}

///|
fn remove_waitable_membership(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
) -> Unit {
  let wkey = handle_key(owner_component_id, handle)
  if async_state.stream_table.endpoints.get(wkey) is Some(endpoint) {
    endpoint.in_waitable_set.val = false
  }
  if async_state.future_endpoints.get(wkey) is Some(endpoint) {
    endpoint.in_waitable_set.val = false
  }
  if async_state.waitable_to_set.get(wkey) is Some(ws_key) {
    async_state.waitable_to_set.remove(wkey)
    if async_state.waitable_sets.get(ws_key) is Some(set) {
      set.members.remove(handle)
      let mut i = 0
      while i < set.queue.length() {
        if set.queue[i].index == handle {
          set.queue.remove(i) |> ignore
        } else {
          i = i + 1
        }
      }
    }
  }
  async_state.waitable_events.remove(wkey)
}

///|
fn waitable_is_in_set(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
) -> Bool {
  async_state.waitable_to_set.get(handle_key(owner_component_id, handle))
  is Some(_)
}

///|
fn resume_sync_waitable_use(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
  task_id : Int64,
) -> Bool {
  let key = handle_key(owner_component_id, handle)
  if async_state.sync_waitable_users.get(key) is Some(owner_task_id) &&
    owner_task_id == task_id {
    async_state.sync_waitable_users.remove(key)
    true
  } else {
    false
  }
}

///|
/// Resuming synchronous transmission releases the task's previous claim before
/// checking membership. Asynchronous transmission leaves both maps untouched.
fn AsyncState::resume_transmit_use(
  self : AsyncState,
  owner : Int32,
  handle : Int32,
  task : Int64,
  is_async : Bool,
) -> Bool raise @runtime.RuntimeError {
  if is_async {
    return false
  }
  let resumed = resume_sync_waitable_use(self, owner, handle, task)
  if waitable_is_in_set(self, owner, handle) {
    trap_canon(
      "waitable cannot be used synchronously while added to a waitable set",
    )
  }
  resumed
}

///|
fn mark_sync_waitable_blocked(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
  task_id : Int64,
) -> Unit {
  async_state.sync_waitable_users.set(
    handle_key(owner_component_id, handle),
    task_id,
  )
}

///|
fn waitable_is_in_sync_use(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
) -> Bool {
  async_state.sync_waitable_users.get(handle_key(owner_component_id, handle))
  is Some(_)
}

///|
/// Remove all queued events for the specified waitable matching `(code, index=handle)`.
/// Used to "overwrite" a previously queued completion event when a later state
/// transition (e.g. dropping the peer endpoint) must take precedence.
fn remove_waitable_events_for(
  async_state : AsyncState,
  owner_component_id : Int32,
  handle : Int32,
  code : Int32,
) -> Unit {
  let wkey = handle_key(owner_component_id, handle)
  if async_state.waitable_events.get(wkey) is Some(list0) {
    let list = list0
    let mut i = 0
    while i < list.length() {
      if list[i].code == code && list[i].index == handle {
        list.remove(i) |> ignore
      } else {
        i = i + 1
      }
    }
    if list.length() == 0 {
      async_state.waitable_events.remove(wkey)
    } else {
      async_state.waitable_events.set(wkey, list)
    }
  }
  if async_state.waitable_to_set.get(wkey) is Some(ws_key) &&
    async_state.waitable_sets.get(ws_key) is Some(set) {
    let mut i = 0
    while i < set.queue.length() {
      if set.queue[i].code == code && set.queue[i].index == handle {
        set.queue.remove(i) |> ignore
      } else {
        i = i + 1
      }
    }
  }
}

///|
fn acknowledge_waitable_event(async_state : AsyncState, ev : WaitEvent) -> Unit {
  // STREAM_READ=2 and STREAM_WRITE=3 use the stream endpoint handle as `index`.
  // When an event is delivered, clear the corresponding pending operation so
  // drop-readable/drop-writable can proceed and handle reuse does not see stale state.
  if ev.code == 2 {
    let ep_key = handle_key(ev.owner_component_id, ev.index)
    if async_state.stream_table.endpoints.get(ep_key) is Some(ep) {
      // If the event indicates the peer dropped, remember that this endpoint has
      // been notified so subsequent reads/lifts trap (component-spec "done" semantics).
      if (ev.payload.reinterpret_as_uint() & 1U) != 0U {
        ep.notified_peer_dropped.val = true
      }
      if async_state.stream_table.streams.get(ep.stream_id) is Some(st0) &&
        st0.pending_read is Some(pr) &&
        pr.reader_handle == ev.index {
        async_state.stream_table.streams.replace(ep.stream_id, {
          ..st0,
          pending_read: None,
        })
      }
    }
  } else if ev.code == 3 {
    let ep_key = handle_key(ev.owner_component_id, ev.index)
    if async_state.stream_table.endpoints.get(ep_key) is Some(ep) {
      if (ev.payload.reinterpret_as_uint() & 1U) != 0U {
        ep.notified_peer_dropped.val = true
      }
      if async_state.stream_table.streams.get(ep.stream_id) is Some(st0) &&
        st0.pending_write is Some(pw) &&
        pw.writer_handle == ev.index {
        async_state.stream_table.streams.replace(ep.stream_id, {
          ..st0,
          pending_write: None,
        })
      }
    }
  }
}

///|
fn validate_lifted_arguments(
  func_type : FuncType,
  args : Array[ComponentValue],
  types : Array[TypeDef?],
  async_state : AsyncState,
  owner_component_id : Int32,
) -> Unit raise ComponentRuntimeError {
  for i, param in func_type.params {
    validate_lifted_stream_future(
      param.ty,
      args[i],
      types,
      async_state,
      owner_component_id,
    )
  }
}

///|
fn validate_lifted_stream_future(
  ty : ValType,
  v : ComponentValue,
  types : Array[TypeDef?],
  async_state : AsyncState,
  owner_component_id : Int32,
) -> Unit raise ComponentRuntimeError {
  fn as_i32(v : ComponentValue) -> Int32 raise ComponentRuntimeError {
    match v {
      U32(n) | S32(n) => n
      _ => raise HostCallError("type mismatch")
    }
  }

  match resolve_valtype(ty, types) {
    Prim(_) => ()
    TypeIdx(ti) =>
      match types.get(ti) {
        Some(Some(Tuple(tys))) =>
          match v {
            Tuple(items) =>
              for i in 0..<tys.length() {
                if i < items.length() {
                  validate_lifted_stream_future(
                    tys[i],
                    items[i],
                    types,
                    async_state,
                    owner_component_id,
                  )
                }
              }
            _ => ()
          }
        Some(Some(Record(fields))) =>
          match v {
            Tuple(items) =>
              for i in 0..<fields.length() {
                if i < items.length() {
                  validate_lifted_stream_future(
                    fields[i].ty,
                    items[i],
                    types,
                    async_state,
                    owner_component_id,
                  )
                }
              }
            _ => ()
          }
        Some(Some(List(elem_ty))) | Some(Some(FixedList(elem_ty, _))) =>
          match v {
            List(items) =>
              for it in items {
                validate_lifted_stream_future(
                  elem_ty, it, types, async_state, owner_component_id,
                )
              }
            _ => ()
          }
        Some(Some(Variant(cases))) =>
          match v {
            Variant(tag, payload) =>
              if tag >= 0 && tag < cases.length() {
                match cases[tag].ty {
                  Some(case_ty) =>
                    match payload {
                      Some(p) =>
                        validate_lifted_stream_future(
                          case_ty, p, types, async_state, owner_component_id,
                        )
                      None => ()
                    }
                  None => ()
                }
              }
            _ => ()
          }
        Some(Some(Option(elem_ty))) =>
          match v {
            Variant(tag, payload) =>
              if tag == 1 {
                match payload {
                  Some(p) =>
                    validate_lifted_stream_future(
                      elem_ty, p, types, async_state, owner_component_id,
                    )
                  None => ()
                }
              }
            _ => ()
          }
        Some(Some(Result(ok_ty, err_ty))) =>
          match v {
            Variant(tag, payload) =>
              if tag == 0 {
                match (ok_ty, payload) {
                  (Some(t), Some(p)) =>
                    validate_lifted_stream_future(
                      t, p, types, async_state, owner_component_id,
                    )
                  _ => ()
                }
              } else if tag == 1 {
                match (err_ty, payload) {
                  (Some(t), Some(p)) =>
                    validate_lifted_stream_future(
                      t, p, types, async_state, owner_component_id,
                    )
                  _ => ()
                }
              }
            _ => ()
          }
        Some(Some(Stream(_))) => {
          let h = as_i32(v)
          let k = handle_key(owner_component_id, h)
          match async_state.stream_table.endpoints.get(k) {
            None => raise CanonCallError("unknown stream handle index \{h}")
            Some(ep) =>
              if ep.notified_peer_dropped.val {
                if ep.is_readable {
                  raise CanonCallError(
                    "cannot lift stream after being notified that the writable end dropped",
                  )
                } else {
                  raise CanonCallError(
                    "cannot lift stream after being notified that the readable end dropped",
                  )
                }
              } else if ep.in_waitable_set.val {
                raise CanonCallError(
                  "cannot lift stream while it's in a waitable set",
                )
              }
          }
        }
        Some(Some(Future(_))) => {
          let h = as_i32(v)
          let k = handle_key(owner_component_id, h)
          match async_state.future_endpoints.get(k) {
            None => raise CanonCallError("unknown future handle index \{h}")
            Some(ep) => {
              let st0 = match async_state.futures.get(ep.future_id) {
                Some(s) => s
                None => raise CanonCallError("unknown future handle index \{h}")
              }
              if ep.is_readable && st0.read_done {
                raise CanonCallError(
                  "cannot lift future after previous read succeeded",
                )
              }
              if !ep.is_readable && st0.write_succeeded {
                raise CanonCallError(
                  "cannot lift future after previous write succeeded",
                )
              }
              if ep.in_waitable_set.val {
                raise CanonCallError(
                  "cannot lift future while it's in a waitable set",
                )
              }
            }
          }
        }
        _ => ()
      }
  }
}

///|
fn transfer_stream_readable_handle(
  async_state : AsyncState,
  from_component_id : Int32,
  to_component_id : Int32,
  handle : Int32,
) -> Int32 raise ComponentRuntimeError {
  if from_component_id == to_component_id {
    // Defensive: some call sites (notably sync-lowering + task.return paths) may not
    // precisely know which component instance produced a readable handle. If the
    // handle is not present in `from_component_id`'s table, search for the live
    // endpoint and move it into `to_component_id`.
    let k0 = handle_key(from_component_id, handle)
    if async_state.stream_table.endpoints.get(k0) is Some(_) {
      return handle
    }
    return match find_stream_endpoint_key_by_local(async_state, handle, true) {
      Some(found_key) => {
        let actual_from = key_owner(found_key)
        if actual_from == to_component_id {
          handle
        } else {
          transfer_stream_readable_handle(
            async_state, actual_from, to_component_id, handle,
          )
        }
      }
      None => handle
    }
  }
  let from_key = handle_key(from_component_id, handle)
  let ep = match async_state.stream_table.endpoints.get(from_key) {
    Some(e) => e
    None =>
      raise CanonCallError(
        "unknown stream handle index \{handle} (transfer from \{from_component_id} to \{to_component_id})",
      )
  }
  if ep.in_waitable_set.val {
    raise CanonCallError("cannot lift stream while it's in a waitable set")
  }
  async_state.stream_table.endpoints.remove(from_key)
  free_shared_handle(async_state, from_component_id, handle)
  let new_handle = alloc_shared_handle(async_state, to_component_id)
  errdefer free_shared_handle(async_state, to_component_id, new_handle)
  async_state.stream_table.endpoints.set(
    handle_key(to_component_id, new_handle),
    {
      stream_id: ep.stream_id,
      is_readable: ep.is_readable,
      // Preserve \"done\" notification state across the move.
      notified_peer_dropped: ep.notified_peer_dropped,
      in_waitable_set: ep.in_waitable_set,
    },
  )
  new_handle
}

///|
fn transfer_future_readable_handle(
  async_state : AsyncState,
  from_component_id : Int32,
  to_component_id : Int32,
  handle : Int32,
) -> Int32 raise ComponentRuntimeError {
  if from_component_id == to_component_id {
    let k0 = handle_key(from_component_id, handle)
    if async_state.future_endpoints.get(k0) is Some(_) {
      return handle
    }
    return match find_future_endpoint_key_by_local(async_state, handle, true) {
      Some(found_key) => {
        let actual_from = key_owner(found_key)
        if actual_from == to_component_id {
          handle
        } else {
          transfer_future_readable_handle(
            async_state, actual_from, to_component_id, handle,
          )
        }
      }
      None => handle
    }
  }
  let from_key = handle_key(from_component_id, handle)
  let ep = match async_state.future_endpoints.get(from_key) {
    Some(e) => e
    None => raise CanonCallError("unknown future handle index \{handle}")
  }
  if ep.in_waitable_set.val {
    raise CanonCallError("cannot lift future while it's in a waitable set")
  }
  async_state.future_endpoints.remove(from_key)
  free_shared_handle(async_state, from_component_id, handle)
  let new_handle = alloc_shared_handle(async_state, to_component_id)
  errdefer free_shared_handle(async_state, to_component_id, new_handle)
  async_state.future_endpoints.set(handle_key(to_component_id, new_handle), ep)
  new_handle
}

///|
fn transfer_stream_future_value(
  ty : ValType,
  v : ComponentValue,
  types : Array[TypeDef?],
  async_state : AsyncState,
  from_component_id : Int32,
  to_component_id : Int32,
  gc_abi~ : Bool = false,
  gc_temp_borrows~ : Array[(ResourceTable, Int32)]? = None,
) -> ComponentValue raise ComponentRuntimeError {
  map_canonical_handles(ty, v, types, (definition, v) => {
    match definition {
      Own(resource_tyidx) =>
        match v {
          U32(handle) | S32(handle) =>
            if from_component_id == to_component_id {
              v
            } else {
              let from_table = match
                async_state.resource_tables.get(from_component_id) {
                Some(table) => table
                None => raise CanonCallError("unknown resource owner instance")
              }
              let to_table = match
                async_state.resource_tables.get(to_component_id) {
                Some(table) => table
                None => raise CanonCallError("unknown resource target instance")
              }
              let entry = match from_table.get(handle) {
                Some(entry) => entry
                None =>
                  raise CanonCallError(
                    "transfer own type \{resource_tyidx}: unknown handle index \{handle} in resource table \{from_component_id} -> \{to_component_id}",
                  )
              }
              guard types.get(resource_tyidx)
                is Some(Some(ResourceType(expected, _, _, _))) &&
                entry.type_id == expected else {
                raise CanonCallError(
                  "handle index \{handle} used with the wrong type",
                )
              }
              if !entry.own || entry.num_lends.val > 0 {
                raise CanonCallError(
                  "cannot remove owned resource while borrowed",
                )
              }
              from_table.free(handle) |> ignore
              async_state.resource_tables.set(from_component_id, from_table)
              let new_handle = to_table.alloc(entry)
              async_state.resource_tables.set(to_component_id, to_table)
              U32(new_handle)
            }
          _ => v
        }
      Borrow(resource_tyidx) =>
        match v {
          ResourceValue(_) => v
          U32(handle) | S32(handle) => {
            let from_table = match
              async_state.resource_tables.get(from_component_id) {
              Some(table) => table
              None => raise CanonCallError("unknown resource owner instance")
            }
            let entry = match from_table.get(handle) {
              Some(entry) => entry
              None =>
                raise CanonCallError(
                  "transfer borrow: unknown handle index \{handle} in resource table \{from_component_id}",
                )
            }
            guard types.get(resource_tyidx)
              is Some(Some(ResourceType(expected, _, _, _))) &&
              entry.type_id == expected else {
              raise CanonCallError(
                "handle index \{handle} used with the wrong type",
              )
            }
            if !gc_abi && to_component_id == entry.impl_component_id {
              ResourceValue(entry.rep)
            } else if from_component_id == to_component_id {
              v
            } else if gc_abi {
              let to_table = match
                async_state.resource_tables.get(to_component_id) {
                Some(table) => table
                None => raise CanonCallError("unknown resource target instance")
              }
              let new_handle = to_table.alloc({
                ..entry,
                own: false,
                borrow_scope: None,
              })
              if gc_temp_borrows is Some(temp) {
                temp.push((to_table, new_handle))
              }
              async_state.resource_tables.set(to_component_id, to_table)
              U32(new_handle)
            } else {
              let to_table = match
                async_state.resource_tables.get(to_component_id) {
                Some(table) => table
                None => raise CanonCallError("unknown resource target instance")
              }
              let task_id = current_task_id(async_state)
              entry.num_lends.val += 1
              let count = match async_state.tasks.read_task_borrows(task_id) {
                Some(n) => n
                None => 0
              }
              async_state.tasks.write_task_borrows(task_id, count + 1)
              let new_handle = to_table.alloc({
                ..entry,
                own: false,
                borrow_scope: Some(task_id),
              })
              async_state.resource_tables.set(to_component_id, to_table)
              U32(new_handle)
            }
          }
          _ => v
        }
      Stream(_) =>
        match v {
          U32(h) =>
            U32(
              transfer_stream_readable_handle(
                async_state, from_component_id, to_component_id, h,
              ),
            )
          S32(h) =>
            S32(
              transfer_stream_readable_handle(
                async_state, from_component_id, to_component_id, h,
              ),
            )
          _ => v
        }
      Future(_) =>
        match v {
          U32(h) =>
            U32(
              transfer_future_readable_handle(
                async_state, from_component_id, to_component_id, h,
              ),
            )
          S32(h) =>
            S32(
              transfer_future_readable_handle(
                async_state, from_component_id, to_component_id, h,
              ),
            )
          _ => v
        }
      _ => v
    }
  })
}

///|
fn collect_direct_borrow_lends(
  ty : ValType,
  v : ComponentValue,
  types : Array[TypeDef?],
  async_state : AsyncState,
  from_component_id : Int32,
  to_component_id : Int32,
  lends : Array[Ref[Int32]],
  gc_abi~ : Bool = false,
) -> Unit raise ComponentRuntimeError {
  map_canonical_handles(ty, v, types, (definition, v) => {
    match definition {
      Borrow(_) =>
        match v {
          U32(handle) | S32(handle) => {
            let from_table = match
              async_state.resource_tables.get(from_component_id) {
              Some(table) => table
              None => raise CanonCallError("unknown resource owner instance")
            }
            let entry = match from_table.get(handle) {
              Some(entry) => entry
              None =>
                raise CanonCallError(
                  "transfer borrow: unknown handle index \{handle} in resource table \{from_component_id}",
                )
            }
            if gc_abi || to_component_id == entry.impl_component_id {
              entry.num_lends.val += 1
              lends.push(entry.num_lends)
            }
          }
          _ => ()
        }
      _ => ()
    }
    v
  })
  |> ignore
}

///|
fn alloc_shared_handle_with_source(
  async_state : AsyncState,
  component_id : Int32,
) -> (Int32, Bool) {
  if async_state.resource_tables.get(component_id) is Some(table) {
    return alloc_handle_index(table.next_handle, table.free_handles)
  }
  let free = match async_state.free_handles_by_component.get(component_id) {
    Some(xs) => xs
    None => {
      let xs : Array[Int32] = []
      async_state.free_handles_by_component.set(component_id, xs)
      xs
    }
  }
  if free.length() > 0 {
    // Deterministic allocation: reuse the smallest available handle so suites
    // relying on stable numbering (tests/upstream/component-model/upstream/async) behave consistently.
    let mut best_i = 0
    let mut best = free[0]
    for i in 1..<free.length() {
      let h = free[i]
      if h < best {
        best = h
        best_i = i
      }
    }
    free.remove(best_i) |> ignore
    (best, true)
  } else {
    let h = async_state.next_handle_by_component.get(component_id).unwrap_or(1)
    async_state.next_handle_by_component.set(component_id, h + 1)
    (h, false)
  }
}

///|
fn backpressure_value_for_instance(
  async_state : AsyncState,
  component_id : Int32,
) -> Int32 {
  match async_state.backpressure_by_instance.get(component_id) {
    Some(v) => v
    None => 0
  }
}

///|
fn set_backpressure_value_for_instance(
  async_state : AsyncState,
  component_id : Int32,
  value : Int32,
) -> Unit {
  if value <= 0 {
    async_state.backpressure_by_instance.remove(component_id)
  } else {
    async_state.backpressure_by_instance.set(component_id, value)
  }
}

///|
fn ResourceTable::alloc_error_context(
  self : ResourceTable,
  message : String,
) -> Int32 raise ComponentRuntimeError {
  let handle = self.next_error_context.val
  self.error_contexts.set(handle, message)
  self.next_error_context.val += 1
  handle
}

///|
fn ResourceTable::drop_error_context(
  self : ResourceTable,
  handle : Int32,
) -> Bool {
  if self.error_contexts.get(handle) is Some(_) {
    self.error_contexts.remove(handle)
    true
  } else {
    false
  }
}

///|
fn alloc_shared_handle(async_state : AsyncState, component_id : Int32) -> Int32 {
  let (h, _from_free) = alloc_shared_handle_with_source(
    async_state, component_id,
  )
  h
}

///|
fn free_shared_handle(
  async_state : AsyncState,
  component_id : Int32,
  handle : Int32,
) -> Unit {
  // Handle 0 is invalid; never recycle it.
  if handle > 0 {
    if async_state.resource_tables.get(component_id) is Some(table) {
      table.free_handles.val.push(handle)
      return
    }
    let free = match async_state.free_handles_by_component.get(component_id) {
      Some(xs) => xs
      None => {
        let xs : Array[Int32] = []
        async_state.free_handles_by_component.set(component_id, xs)
        xs
      }
    }
    free.push(handle)
  }
}

///|
fn current_task_id(async_state : AsyncState) -> Int64 {
  if async_state.task_stack.length() == 0 {
    0L
  } else {
    async_state.task_stack[async_state.task_stack.length() - 1]
  }
}

///|
fn init_task_meta(
  async_state : AsyncState,
  task_id : Int64,
  instance_id : Int32,
  caller_task_id : Int64,
) -> Unit {
  async_state.tasks.write_task_instance(task_id, instance_id)
  async_state.tasks.write_task_caller(task_id, caller_task_id)
}

///|
fn async_call_can_enter(func : ComponentFunc, async_state : AsyncState) -> Bool {
  match func {
    Lifted(_, _, _, _, table, entry, _, _) =>
      entry.may_start_async() && !instance_has_sync_wait(async_state, table.id)
    Host(_, _, _) | HostAsync(_, _, _) => true
  }
}

///|
fn instance_has_sync_wait(
  async_state : AsyncState,
  instance_id : Int32,
) -> Bool {
  for (_, task_id) in async_state.sync_waitable_users {
    if async_state.tasks.read_task_instance(task_id) == Some(instance_id) {
      return true
    }
  }
  false
}

///|
fn sync_waitables_for_task(
  async_state : AsyncState,
  task_id : Int64,
) -> Array[Int64] {
  let keys : Array[Int64] = []
  for (key, owner) in async_state.sync_waitable_users {
    if owner == task_id {
      keys.push(key)
    }
  }
  keys
}

///|
fn ensure_task_thread(
  async_state : AsyncState,
  owner_component_id : Int32,
  task_id : Int64,
) -> Unit {
  let per_task = match async_state.tasks.read_task_thread(task_id) {
    Some(m) => m
    None => {
      let m : Map[Int32, Int32] = Map([])
      async_state.tasks.write_task_thread(task_id, m)
      m
    }
  }
  if per_task.get(owner_component_id) is Some(_) {
    return
  }
  let th = alloc_shared_handle(async_state, owner_component_id)
  per_task.set(owner_component_id, th)
}

///|
fn drop_task_thread(async_state : AsyncState, task_id : Int64) -> Unit {
  if async_state.tasks.read_task_thread(task_id) is Some(m) {
    async_state.tasks.clear_task_thread(task_id)
    for (owner_component_id, th) in m {
      free_shared_handle(async_state, owner_component_id, th)
    }
  }
}

///|
fn alloc_task_id(async_state : AsyncState) -> Int64 raise ComponentRuntimeError {
  async_state.tasks.allocate()
}

///|
fn push_task(
  async_state : AsyncState,
  id : Int64,
  can_block : Bool,
) -> Unit raise ComponentRuntimeError {
  let id = async_state.tasks.resolve(id)
  guard !async_state.tasks.closed.val &&
    async_state.tasks.records.get(id) is Some(_) else {
    raise Cancelled
  }
  async_state.task_stack.push(id)
  async_state.can_block_stack.push(can_block)
  async_state.task_can_block = can_block
}

///|
fn pop_task(async_state : AsyncState) -> Unit {
  if async_state.task_stack.length() > 0 {
    async_state.task_stack.remove(async_state.task_stack.length() - 1) |> ignore
  }
  if async_state.can_block_stack.length() > 0 {
    async_state.can_block_stack.remove(async_state.can_block_stack.length() - 1)
    |> ignore
  }
  if async_state.can_block_stack.length() == 0 {
    async_state.task_can_block = false
  } else {
    async_state.task_can_block = async_state.can_block_stack[async_state.can_block_stack.length() -
      1]
  }
}

///|
fn set_task_result(
  async_state : AsyncState,
  task_id : Int64,
  owner_component_id : Int32,
  vals : Array[ComponentValue],
) -> Unit {
  async_state.tasks.write_task_results(task_id, vals)
  async_state.tasks.write_task_result_owner(task_id, owner_component_id)
}

///|
fn take_task_result(
  async_state : AsyncState,
  task_id : Int64,
) -> Array[ComponentValue]? {
  let v = async_state.tasks.read_task_results(task_id)
  if v is Some(_) {
    async_state.tasks.clear_task_results(task_id)
  }
  v
}

///|
fn enqueue_waitable_event(
  async_state : AsyncState,
  waitable_key : Int64,
  ev : WaitEvent,
) -> Unit {
  async_state.event_revision.val += 1
  let list = match async_state.waitable_events.get(waitable_key) {
    Some(xs) => xs
    None => []
  }
  // A subtask exposes its latest unconsumed status, not a history of states.
  if ev.code == 1 {
    for i in 0..<list.length() {
      if list[i].code == 1 {
        list[i] = ev
        if async_state.waitable_to_set.get(waitable_key) is Some(ws_key) &&
          async_state.waitable_sets.get(ws_key) is Some(set) {
          for j, previous in set.queue {
            if previous.code == 1 &&
              previous.owner_component_id == ev.owner_component_id &&
              previous.index == ev.index {
              set.queue[j] = ev
            }
          }
        }
        return
      }
    }
  }
  list.push(ev)
  async_state.waitable_events.set(waitable_key, list)
  if async_state.waitable_to_set.get(waitable_key) is Some(ws_key) &&
    async_state.waitable_sets.get(ws_key) is Some(set) {
    set.queue.push(ev)
  }
}

///|
fn pop_waitable_event(async_state : AsyncState, ws_key : Int64) -> WaitEvent? {
  match async_state.waitable_sets.get(ws_key) {
    None => None
    Some(set) =>
      if set.queue.length() == 0 {
        None
      } else {
        let ev = set.queue.remove(0)
        // Consume from the per-waitable backlog as well.
        let wkey = handle_key(ev.owner_component_id, ev.index)
        if async_state.waitable_events.get(wkey) is Some(list0) &&
          list0.length() > 0 {
          list0.remove(0) |> ignore
          if list0.length() == 0 {
            async_state.waitable_events.remove(wkey)
          } else {
            async_state.waitable_events.set(wkey, list0)
          }
        }
        Some(ev)
      }
  }
}

///|

///|
#derive(Debug)
enum TaskSuspension {
  Yield(Bool)
  Suspend(Bool)
  Wait(Bool)
}

///|
pub extend TaskSuspension with Debug::{to_repr}

///|
fn TaskSuspension::is_cancellable(self : TaskSuspension) -> Bool {
  match self {
    Yield(cancellable) | Suspend(cancellable) | Wait(cancellable) => cancellable
  }
}

///|
fn AsyncState::check_host_entry(
  self : AsyncState,
) -> Unit raise ComponentRuntimeError {
  if self.trapped.val {
    raise CanonCallError("cannot enter component instance")
  }
}
