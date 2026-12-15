// Execution Context - manages stack, store, and call frames

///|
/// Enable forced GC after GC allocations in interpreter mode
const GC_STRESS_ENV : String = "WASMOON_GC_STRESS"

///|
/// Collect every N GC allocations when stress mode is enabled (default 1)
const GC_STRESS_EVERY_ENV : String = "WASMOON_GC_STRESS_EVERY"

///|
fn is_truthy_env_flag(value : String) -> Bool {
  value == "1" ||
  value == "true" ||
  value == "TRUE" ||
  value == "yes" ||
  value == "YES" ||
  value == "on" ||
  value == "ON"
}

///|
fn gc_stress_enabled() -> Bool {
  match @env.get_env_var(GC_STRESS_ENV) {
    Some(v) => is_truthy_env_flag(v)
    None => false
  }
}

///|
fn parse_decimal_int(value : String) -> Int32? {
  if value.length() == 0 {
    return None
  }
  let mut parsed = 0
  for codepoint in value {
    let digit = codepoint.to_int() - b'0'.to_int()
    if digit < 0 || digit > 9 {
      return None
    }
    parsed = parsed * 10 + digit
  }
  Some(parsed)
}

///|
fn gc_stress_every() -> Int32 {
  match @env.get_env_var(GC_STRESS_EVERY_ENV) {
    Some(raw_value) =>
      match parse_decimal_int(raw_value) {
        Some(parsed) if parsed > 0 => parsed
        _ => 1
      }
    None => 1
  }
}

///|
/// Label info for tracking block arity during branching
/// is_loop: true for loops (branch goes to start, uses param arity)
/// arity: number of values to carry when branching
/// stack_height: stack depth when the block was entered (for stack unwinding)
#derive(Debug)
priv struct LabelInfo {
  is_loop : Bool
  arity : Int32
  stack_height : Int32
}

///|
priv struct CancellationPoller {
  callback : () -> Bool
}

///|
impl Debug for CancellationPoller with fn to_repr(_self) {
  Repr::literal("<callback>")
}

///|
priv struct SuspensionClassifier {
  classify : (@runtime.RuntimeError) -> Int64?
}

///|
impl Debug for SuspensionClassifier with fn to_repr(_self) {
  Repr::literal("<suspension-classifier>")
}

///|
priv struct ResumeAction {
  run : (ExecContext) -> Unit raise
  cancel : () -> Unit
}

///|
impl Debug for ResumeAction with fn to_repr(_self) {
  Repr::literal("<resume-action>")
}

///|
/// Execution context for running WASM code
#derive(Debug)
struct ExecContext {
  stack : @runtime.Stack
  store : @runtime.Store
  tiering : Tiering?
  mut instance : @runtime.ModuleInstance // mutable for cross-module call context switching
  execution : Array[ExecutionFrame]
  mut running : Bool
  frames : Array[@runtime.Frame]
  mut current_frame : Int32
  labels : Array[LabelInfo] // Stack of labels for tracking branch arities
  gc_stress : Bool
  gc_stress_every : Int32
  mut gc_stress_alloc_count : Int32
  cancel : CancellationPoller?
  execution_scope : @runtime.ExecutionScope?
  suspension_classifier : SuspensionClassifier?
  async_host_driver : @runtime.AsyncHostCallDriver?
  mut resume_action : ResumeAction?
  mut suspension_reason : SuspensionReason?
  cooperative : Bool
  cooperative_quantum : Int32
  mut instructions_left : Int32
  mut guest_input : @runtime.GuestContinuationInput?
  mut guest_pending : @runtime.GuestContinuationBody?
  mut suspension_roots : Array[@types.Value]
  // Share opt-in with parked guest bodies without retaining the parent context.
  capture_diagnostics : Ref[Bool]
  mut diagnostic_frames : ReadOnlyArray[InterpreterFrame]?
  mut host_exception_root : @runtime.GcRootLease?
}

///|
fn ExecContext::ExecContext(
  store : @runtime.Store,
  tiering~ : Tiering? = None,
  instance : @runtime.ModuleInstance,
  cancel~ : (() -> Bool)? = None,
  classify_suspension~ : (@runtime.RuntimeError) -> Int64? = fn(_) { None },
  async_host_driver~ : @runtime.AsyncHostCallDriver? = None,
  cooperative~ : Bool = false,
  cooperative_quantum~ : Int32 = 1024,
  capture_diagnostics~ : Ref[Bool] = Ref(false),
) -> ExecContext raise @runtime.RuntimeError {
  store.check_instance(instance)
  if tiering is Some(tier) && !physical_equal(tier.store, store) {
    raise ForeignStore
  }
  guard cooperative_quantum > 0 else { raise TypeMismatch }
  {
    stack: Stack(
      max_values=store.interpreter_limits.max_values,
      max_bytes=store.interpreter_limits.max_stack_bytes,
    ),
    execution: [],
    running: false,
    store,
    tiering,
    instance,
    frames: [],
    current_frame: 0,
    labels: [],
    gc_stress: gc_stress_enabled(),
    gc_stress_every: gc_stress_every(),
    gc_stress_alloc_count: 0,
    execution_scope: store.execution_scope(),
    cancel: cancel.map(fn(callback) { { callback, } }),
    suspension_classifier: Some({ classify: classify_suspension, }),
    async_host_driver,
    resume_action: None,
    suspension_reason: None,
    cooperative,
    cooperative_quantum,
    instructions_left: cooperative_quantum,
    guest_input: None,
    guest_pending: None,
    suspension_roots: [],
    capture_diagnostics,
    diagnostic_frames: None,
    host_exception_root: None,
  }
}

///|
/// Poll the invocation-local cancellation callback at a Wasm safepoint.
fn ExecContext::check_cancellation(
  self : ExecContext,
  charge~ : Bool = true,
) -> Unit raise {
  if self.execution_scope is Some(scope) {
    if charge {
      scope.check()
    } else {
      scope.preflight()
    }
  }
  if self.cancel is Some(poller) && (poller.callback)() {
    raise InvocationSignal::Cancelled
  }
}

///|
/// Push a label for a block/loop/if
fn ExecContext::push_label(
  self : ExecContext,
  is_loop : Bool,
  arity : Int32,
) -> Unit {
  self.labels.push({ is_loop, arity, stack_height: self.stack.size(), })
}

///|
/// Pop a label when exiting a block/loop/if
fn ExecContext::pop_label(self : ExecContext) -> Unit {
  if self.labels.length() > 0 {
    self.labels.pop() |> ignore
  }
}

///|
/// Get the arity for a branch to the given depth
fn ExecContext::get_branch_arity(self : ExecContext, depth : Int32) -> Int32 {
  let label_idx = self.labels.length() - 1 - depth
  if label_idx >= 0 && label_idx < self.labels.length() {
    self.labels[label_idx].arity
  } else {
    0
  }
}

///|
/// Restore stack to the given height (discard values above it)
fn ExecContext::restore_stack_to(self : ExecContext, height : Int32) -> Unit {
  while self.stack.size() > height {
    try self.stack.pop() |> ignore catch {
      _ => break
    }
  }
}

///|
fn ExecContext::push_frame(
  self : ExecContext,
  frame : @runtime.Frame,
) -> Unit raise @runtime.RuntimeError {
  if self.frames.length() >= self.store.interpreter_limits.max_frames {
    raise CallStackExhausted
  }
  self.frames.push(frame)
  self.current_frame = self.frames.length() - 1
}

///|
fn ExecContext::pop_frame(
  self : ExecContext,
) -> Unit raise @runtime.RuntimeError {
  if self.frames.length() == 0 {
    raise CallStackExhausted
  }
  self.frames.pop() |> ignore
  self.current_frame = self.frames.length() - 1
}

///|
fn ExecContext::get_frame(
  self : ExecContext,
) -> @runtime.Frame raise @runtime.RuntimeError {
  if self.current_frame < 0 || self.current_frame >= self.frames.length() {
    raise CallStackExhausted
  }
  self.frames[self.current_frame]
}

///|
/// Collect transient GC roots from interpreter stack and frame locals
fn ExecContext::collect_gc_additional_roots(
  self : ExecContext,
) -> Array[@types.Value] {
  let roots = self.stack.active_values()
  for frame in self.frames {
    roots.append(frame.locals_values())
  }
  for i in 0..<self.instance.elem_segments.length() {
    if !self.instance.element_dropped(i) {
      let values = self.instance.element_values(i) catch { _ => [] }
      roots.append(values)
    }
  }
  roots
}

///|
/// In stress mode, force a GC cycle after allocation sites
fn ExecContext::maybe_collect_gc_stress(self : ExecContext) -> Unit {
  if !self.gc_stress {
    return
  }
  self.gc_stress_alloc_count = self.gc_stress_alloc_count + 1
  if self.gc_stress_alloc_count % self.gc_stress_every != 0 {
    return
  }
  let roots = self.collect_gc_additional_roots()
  self.store.collect_garbage(additional_roots=roots) |> ignore
}
