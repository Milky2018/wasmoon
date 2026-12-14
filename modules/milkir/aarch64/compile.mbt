///|
#derive(Debug)
pub suberror AArch64CompileError {
  CountdownConventionDeclined
  TargetValidationFailed(cause~ : TargetVCodeVerifyError)
  AllocationFailed(cause~ : AArch64AllocationError)
  FramePlanningFailed(cause~ : AArch64FrameError)
  EmissionFailed(cause~ : AArch64EmitError)
}

///|
pub impl Show for AArch64CompileError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
/// Compiles selected AArch64 VCode through allocation, frame planning, and
/// emission. Each stage validates the invariant it introduces without
/// revalidating invariants already established by this pipeline.
///
/// `on_event` is an observation-only seam. It must not mutate `function` or any
/// compiler object reachable while the callback runs.
struct CompilationSession {
  allocation : @vcode_regalloc.AllocationSession
  allocation_environment : @vcode_regalloc.VCodeAllocationEnvironment
  lse_atomic_add : Bool
  mut emitted_lse_atomic_add : Bool
}

///|
/// Callers enabling LSE must restrict generated code to CPUs supporting it.
pub fn CompilationSession::CompilationSession(
  lse_atomic_add~ : Bool = false,
) -> CompilationSession {
  {
    lse_atomic_add,
    emitted_lse_atomic_add: false,
    allocation: AllocationSession(),
    allocation_environment: VCodeAllocationEnvironment(
      allocatable_physical_regs(),
      spill_scratch_regs(),
    ),
  }
}

///|
pub fn CompilationSession::emitted_lse_atomic_add(
  self : CompilationSession,
) -> Bool {
  self.emitted_lse_atomic_add
}

///|
fn CompilationSession::compile_selected_function(
  self : CompilationSession,
  function : @vcode.Function[AArch64Inst],
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
  verify_allocation~ : Bool = true,
  countdown_calls? : CountdownCalls,
  include_allocation~ : Bool = true,
  on_diagnostics~ : ((String, String) -> Unit)? = None,
) -> (@code_object.UnlinkedCodeObject, Int32) raise AArch64CompileError {
  on_event(RegallocStarted)
  let allocation = allocate_verified(
    function,
    on_phase=Some(phase => {
      match phase {
        Some(name) => on_event(RegallocPhaseStarted(name))
        None => on_event(RegallocPhasesFinished)
      }
    }),
    on_statistics=Some(statistics => on_event(RegallocLoopMeasured(statistics))),
    verify_allocation~,
    allocation_session=self.allocation,
    allocation_environment=self.allocation_environment,
  ) catch {
    error => raise AllocationFailed(cause=error)
  }
  on_event(RegallocFinished(allocation.statistics()))
  if countdown_calls is Some(calls) &&
    !admit_countdown(function, allocation, calls) {
    raise CountdownConventionDeclined
  }
  on_event(FramePlanningStarted)
  let frame = plan_frame_verified(
    function,
    allocation,
    verify_frame=verify_allocation,
  ) catch {
    error => raise FramePlanningFailed(cause=error)
  }
  on_event(FramePlanningFinished)
  on_event(EmissionStarted)
  let (object, frame_size, used_lse) = emit_with_branch_fallback_and_features(
    function,
    allocation,
    frame,
    countdown_calls?,
    lse_atomic_add=self.lse_atomic_add,
  ) catch {
    error => raise EmissionFailed(cause=error)
  }
  if used_lse {
    self.emitted_lse_atomic_add = true
  }
  on_event(EmissionFinished)
  if on_diagnostics is Some(observe) {
    let selected_text = function.summary()
    observe(
      selected_text,
      if include_allocation {
        selected_text + allocation.summary()
      } else {
        ""
      },
    )
  }
  (object, frame_size)
}

///|
/// Compile VCode produced by `select` without repeating target validation.
pub fn compile_selected(
  selected : SelectedFunction,
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
  verify_allocation~ : Bool = true,
) -> (@code_object.UnlinkedCodeObject, Int32) raise AArch64CompileError {
  CompilationSession().compile_selected_function(
    selected.constructed.function,
    on_event~,
    verify_allocation~,
  )
}

///|
/// Compile selected VCode while retaining allocator scratch capacity for the
/// next serial call on this session. Diagnostic strings are rendered only when
/// `on_diagnostics` is supplied; the callback observes this same compilation.
pub fn CompilationSession::compile_selected(
  self : CompilationSession,
  selected : SelectedFunction,
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
  verify_allocation~ : Bool = true,
  countdown_calls? : CountdownCalls,
  include_allocation~ : Bool = true,
  on_diagnostics~ : ((String, String) -> Unit)? = None,
) -> (@code_object.UnlinkedCodeObject, Int32) raise AArch64CompileError {
  self.compile_selected_function(
    selected.constructed.function,
    on_event~,
    verify_allocation~,
    countdown_calls?,
    include_allocation~,
    on_diagnostics~,
  )
}

///|
pub(all) struct CompilationDiagnostics {
  target_vcode : String
  allocated_vcode : String
  object : @code_object.UnlinkedCodeObject
}

///|
pub fn diagnose_selected(
  selected : SelectedFunction,
) -> CompilationDiagnostics raise AArch64CompileError {
  let renderings : Ref[(String, String)] = { val: ("", ""), }
  let (object, _) = CompilationSession().compile_selected(
    selected,
    on_diagnostics=Some(fn(target_vcode, allocated_vcode) {
      renderings.val = (target_vcode, allocated_vcode)
    }),
  )
  { target_vcode: renderings.val.0, allocated_vcode: renderings.val.1, object, }
}

///|
/// Compile externally supplied AArch64 VCode through the safe validated entry.
pub fn compile(
  function : @vcode.Function[AArch64Inst],
  on_event~ : (@vcode.TargetCompileEvent) -> Unit = fn(_) { () },
  verify_allocation~ : Bool = true,
) -> (@code_object.UnlinkedCodeObject, Int32) raise AArch64CompileError {
  verify_vcode(function) catch {
    error => raise TargetValidationFailed(cause=error)
  }
  CompilationSession().compile_selected_function(
    function,
    on_event~,
    verify_allocation~,
  )
}
