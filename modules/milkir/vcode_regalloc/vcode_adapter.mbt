///|
struct VCodeAllocationEnvironment {
  allocatable_regs : Array[@vcode.PhysicalReg]
  spill_scratch_regs : Array[@vcode.PhysicalReg]
  fixed_operand_regs : Array[@vcode.PhysicalReg]
}

///|
pub fn VCodeAllocationEnvironment::VCodeAllocationEnvironment(
  allocatable_regs : Array[@vcode.PhysicalReg],
  spill_scratch_regs : Array[@vcode.PhysicalReg],
) -> VCodeAllocationEnvironment {
  {
    allocatable_regs: allocatable_regs.copy(),
    spill_scratch_regs: spill_scratch_regs.copy(),
    fixed_operand_regs: [],
  }
}

///|
/// Declare reserved registers that selected VCode may name only through fixed
/// operand constraints.
pub fn VCodeAllocationEnvironment::with_fixed_operand_regs(
  self : VCodeAllocationEnvironment,
  fixed_operand_regs : Array[@vcode.PhysicalReg],
) -> VCodeAllocationEnvironment {
  { ..self, fixed_operand_regs: fixed_operand_regs.copy(), }
}

///|
pub fn VCodeAllocationEnvironment::allocatable_regs(
  self : VCodeAllocationEnvironment,
) -> Array[@vcode.PhysicalReg] {
  self.allocatable_regs.copy()
}

///|
pub fn VCodeAllocationEnvironment::spill_scratch_regs(
  self : VCodeAllocationEnvironment,
) -> Array[@vcode.PhysicalReg] {
  self.spill_scratch_regs.copy()
}

///|
pub fn VCodeAllocationEnvironment::fixed_operand_regs(
  self : VCodeAllocationEnvironment,
) -> Array[@vcode.PhysicalReg] {
  self.fixed_operand_regs.copy()
}

///|
#derive(Debug)
pub suberror VCodeAllocationError {
  InvalidSelected(cause~ : @vcode.VCodeVerifyError)
  RegallocFailure(cause~ : @regalloc.VerifyError)
  AllocationConstructionRejected
  InvalidAllocation(cause~ : @vcode.AllocationVerifyError)
}

///|
pub impl Show for VCodeAllocationError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
/// Allocates VCode that has already passed `@vcode.verify_selected`.
///
/// The caller must not mutate `function` between validation and this call.
/// Prefer `allocate_vcode` unless validation is owned by an aggregate compile
/// pipeline.
struct AllocationSession {
  core : @regalloc.AllocationSession
}

///|
pub fn AllocationSession::AllocationSession() -> AllocationSession {
  { core: AllocationSession(), }
}

///|
/// A target classifies instructions whose emitter reads canonical operand homes
/// directly (`reads_value_homes`) and instructions whose destructive two-address
/// encoding prefers reusing a non-overlapping input register (`reusable_inputs`).
/// Without `reads_value_homes`, every input home is treated as observable.
/// Mark setjmp-like calls with `returns_twice` to preserve live spill slots.
pub fn[Inst] AllocationSession::allocate_selected_vcode(
  self : AllocationSession,
  function : @vcode.Function[Inst],
  environment : VCodeAllocationEnvironment,
  on_phase~ : ((String?) -> Unit)? = None,
  on_statistics~ : ((@vcode.RegallocLoopStatistics) -> Unit)? = None,
  verify~ : Bool = true,
  returns_twice~ : (Inst) -> Bool = _ => false,
  reads_value_homes~ : (Inst) -> Bool = _ => true,
  reusable_inputs~ : (Inst) -> Int32 = _ => 0,
) -> @vcode.Allocation raise VCodeAllocationError {
  // Translate the allocator's phase enum to a name here so neither the
  // allocator nor the event enum has to know about the other (ISS-371).
  let observer : ((@regalloc.RegallocPhase?) -> Unit)? = match on_phase {
    Some(notify) =>
      Some(phase => {
        notify(
          match phase {
            Some(p) => Some("\{p}")
            None => None
          },
        )
      })
    None => None
  }
  let statistics_observer : ((@regalloc.BundleAllocationStatistics) -> Unit)? = match
    on_statistics {
    Some(notify) =>
      Some(statistics => {
        notify({
          queue_pops: statistics.queue_pops,
          register_probes: statistics.register_probes,
          occupied_segments_scanned: statistics.occupied_segments_scanned,
          conflicts: statistics.conflicts,
          evictions: statistics.evictions,
          bundle_splits: statistics.bundle_splits,
          second_chance_attempts: statistics.second_chance_attempts,
          max_queue_length: statistics.max_queue_length,
        })
      })
    None => None
  }
  if on_phase is Some(notify) {
    notify(Some("function_view"))
  }
  let function_view = VCodeFunctionView(
    function,
    returns_twice~,
    reads_value_homes~,
    reusable_inputs~,
  )
  if on_phase is Some(notify) {
    notify(Some("output_storage"))
  }
  let builder = @vcode.AllocationBuilder::for_selected_function(function)
  let sink : VCodeAllocationSink[Inst] = {
    builder,
    view: function_view,
    validation_edits: if verify {
      Some([])
    } else {
      None
    },
    rejected: false,
  }
  self.core.allocate_into(
    function_view,
    @regalloc.MachineEnv(
      environment.allocatable_regs,
      environment.spill_scratch_regs,
    )
    .with_operand_scratch_regs([])
    .with_fixed_operand_regs(environment.fixed_operand_regs),
    sink,
    config=RegallocConfig(verify~, observer~, statistics_observer~),
  ) catch {
    error => raise RegallocFailure(cause=error)
  }
  if sink.rejected {
    raise AllocationConstructionRejected
  }
  guard builder.finish_selected() is Some(allocation) else {
    raise AllocationConstructionRejected
  }
  if verify {
    @vcode.verify_allocation_invariants(function, allocation) catch {
      error => raise InvalidAllocation(cause=error)
    }
  }
  allocation
}

///|
/// Allocate one selected function with an ephemeral session.
pub fn[Inst] allocate_selected_vcode(
  function : @vcode.Function[Inst],
  environment : VCodeAllocationEnvironment,
  on_phase~ : ((String?) -> Unit)? = None,
  on_statistics~ : ((@vcode.RegallocLoopStatistics) -> Unit)? = None,
  verify~ : Bool = true,
  returns_twice~ : (Inst) -> Bool = _ => false,
  reads_value_homes~ : (Inst) -> Bool = _ => true,
  reusable_inputs~ : (Inst) -> Int32 = _ => 0,
) -> @vcode.Allocation raise VCodeAllocationError {
  AllocationSession().allocate_selected_vcode(
    function,
    environment,
    on_phase~,
    on_statistics~,
    verify~,
    returns_twice~,
    reads_value_homes~,
    reusable_inputs~,
  )
}

///|
pub fn[Inst] allocate_vcode(
  function : @vcode.Function[Inst],
  environment : VCodeAllocationEnvironment,
  returns_twice~ : (Inst) -> Bool = _ => false,
  reads_value_homes~ : (Inst) -> Bool = _ => true,
  reusable_inputs~ : (Inst) -> Int32 = _ => 0,
) -> @vcode.Allocation raise VCodeAllocationError {
  @vcode.verify_selected(function) catch {
    error => raise InvalidSelected(cause=error)
  }
  allocate_selected_vcode(
    function,
    environment,
    returns_twice~,
    reads_value_homes~,
    reusable_inputs~,
  )
}
