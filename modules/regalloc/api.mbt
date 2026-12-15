///|
/// The allocator's internal phases, in the order they run.
///
/// Reported through `RegallocConfig::observer` so a caller that owns a clock
/// can attribute compile time per phase. This module stays clock-free: it
/// only says which phase it is entering (ISS-371).
#derive(Eq, Debug)
pub(all) enum RegallocPhase {
  InputValidation
  LiveRanges
  SegmentConstruction
  BundleFormation
  BundleAllocation
  HomeAssignment
  OperandAssignment
  EdgeTransfers
  EditResolution
  Verification
}

///|
pub impl Show for RegallocPhase with fn output(self, logger) {
  logger.write_string(
    match self {
      InputValidation => "input_validation"
      LiveRanges => "live_ranges"
      SegmentConstruction => "segment_construction"
      BundleFormation => "bundle_formation"
      BundleAllocation => "bundle_allocation"
      HomeAssignment => "home_assignment"
      OperandAssignment => "operand_assignment"
      EdgeTransfers => "edge_transfers"
      EditResolution => "edit_resolution"
      Verification => "verification"
    },
  )
}

///|
/// Deterministic work counters for the backtracking bundle loop.
///
/// These count allocator decisions rather than elapsed time, so callers can
/// compare runs without making this reusable module own a clock.
#derive(Eq, Debug)
pub struct BundleAllocationStatistics {
  queue_pops : Int32
  register_probes : Int32
  occupied_segments_scanned : Int32
  conflicts : Int32
  evictions : Int32
  bundle_splits : Int32
  second_chance_attempts : Int32
  max_queue_length : Int32
}

///|
priv struct BundleAllocationCounters {
  mut queue_pops : Int32
  mut register_probes : Int32
  mut occupied_segments_scanned : Int32
  mut conflicts : Int32
  mut evictions : Int32
  mut bundle_splits : Int32
  mut second_chance_attempts : Int32
  mut max_queue_length : Int32
}

///|
fn BundleAllocationCounters::BundleAllocationCounters() -> BundleAllocationCounters {
  {
    queue_pops: 0,
    register_probes: 0,
    occupied_segments_scanned: 0,
    conflicts: 0,
    evictions: 0,
    bundle_splits: 0,
    second_chance_attempts: 0,
    max_queue_length: 0,
  }
}

///|
pub struct RegallocConfig {
  verify : Bool
  // Called as each phase begins, and once with None when the last one ends.
  // Absent by default so the allocator pays nothing when nobody is measuring.
  observer : ((RegallocPhase?) -> Unit)?
  statistics_observer : ((BundleAllocationStatistics) -> Unit)?
}

///|
/// Reusable storage for a serial sequence of register-allocation jobs.
///
/// A session is intentionally not thread-safe. Independent compilation jobs
/// must own independent sessions; callers compiling functions serially may
/// reuse one session to retain scratch capacity between functions.
struct AllocationSession {
  context_priorities : Array[Int32]
  context_weights : Array[Int32]
  context_fixed_constraints : Array[Bool]
  context_boundary_costs : Array[Int32]
  context_minimals : Array[Bool]
  context_spill_sets : Array[Int32]
  segment_owner : Array[Int32]
  segment_spill_set : Array[Int32]
  owner_run_count : Array[Int32]
  occupied_block_order : Array[Int32]
  occupied_roots : Array[Int32]
  occupied_left : Array[Int32]
  occupied_right : Array[Int32]
  occupied_parent : Array[Int32]
  occupied_previous : Array[Int32]
  occupied_next : Array[Int32]
  occupied_starts : Array[Int64]
  occupied_ends : Array[Int64]
  preferred_by_value : Array[Int32]
  conflict_marks : Array[Int32]
  probe_conflicts : Array[Int32]
  eviction_conflicts : Array[Int32]
  register_order : Array[Int32]
  register_order_marks : Array[Bool]
  reuse_register_order : Array[Int32]
  reuse_peer_offsets : Array[Int32]
  reuse_peer_counts : Array[Int32]
  reuse_peer_targets : Array[Int32]
  physical_register_indexes : Array[Int32]
  clobber_index : RegisterClobberIndex
  queue_items : Array[BundleQueueEntry]
  queue_in_queue : Array[Bool]
}

///|
pub fn RegallocConfig::RegallocConfig(
  verify~ : Bool = true,
  observer~ : ((RegallocPhase?) -> Unit)? = None,
  statistics_observer~ : ((BundleAllocationStatistics) -> Unit)? = None,
) -> RegallocConfig {
  { verify, observer, statistics_observer, }
}

///|
fn RegallocConfig::report_bundle_statistics(
  self : RegallocConfig,
  counters : BundleAllocationCounters,
) -> Unit {
  if self.statistics_observer is Some(notify) {
    notify({
      queue_pops: counters.queue_pops,
      register_probes: counters.register_probes,
      occupied_segments_scanned: counters.occupied_segments_scanned,
      conflicts: counters.conflicts,
      evictions: counters.evictions,
      bundle_splits: counters.bundle_splits,
      second_chance_attempts: counters.second_chance_attempts,
      max_queue_length: counters.max_queue_length,
    })
  }
}

///|
/// Announce that `phase` is starting, or that the last one has finished.
pub fn RegallocConfig::enter_phase(
  self : RegallocConfig,
  phase : RegallocPhase?,
) -> Unit {
  if self.observer is Some(notify) {
    notify(phase)
  }
}
