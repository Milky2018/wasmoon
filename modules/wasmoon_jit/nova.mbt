///|
/// Store function addresses are nonnegative, dense indices. Reserve a
/// separate bridge selector for the resolver within a Nova instance.
pub const NOVA_RESOLVE : Int32 = 0x7fffffff

///|
/// Only absolute relocations are needed before packing stubs into a batch.
fn link_nova_stub(
  stub : @code_object.UnlinkedCodeObject,
  symbols : Map[String, Int64],
) -> Array[Byte] raise Error {
  fn resolve(target : @code_object.RelocationTarget) -> Int64? {
    match target {
      External(symbol) => symbols.get(symbol.name)
      _ => None
    }
  }
  match stub.architecture() {
    AArch64 => @aarch64_target.prepare_aarch64_link(stub).link(0L, resolve)
    X64 => @x64_target.prepare_x64_link(stub).link(0L, resolve)
  }
}

///|
pub using @code_object {type SourceMap}

///|
/// Lightweight metadata for a single lazy body bump-allocated in `ExecArena`.
pub struct InstalledNovaBody {
  function_index : Int32
  refill_budget : Int64
  code_address : Int64
  entry_address : Int64
  code_size : Int32
  slab_base : Int64
  slab_committed_end : Int64
  is_new_slab : Bool
  priv prev_slab_used : Int32
  priv prev_reserved_bytes : Int64
  source_map : SourceMap
  sources : Array[@code_object.SourceSite]
  safepoints : Array[@code_object.SafepointSite]
}

///|
struct NativeEntryTable {
  first : Int32
  cells : FixedArray[Int64]
  targets : FixedArray[Int64]
  final_bodies : FixedArray[Bool]
  runtime : RuntimeSymbolResolver
  bridge : InstalledTrampoline
  slow : InstalledTrampoline
  arena : @jit_ffi.ExecArenaHandle
  mut arena_reservation : @jit_ffi.Reservation?
  mut arena_reserved_bytes : Int64
  arm : Bool
}

///|
pub fn NativeEntryTable::new(
  first : Int32,
  count : Int32,
  code_quota~ : @jit_ffi.Quota?,
) -> NativeEntryTable raise JitInstallError {
  let target = host_native_target() catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let bytes = build_hostcall_import_bytes(
    [I32, I32],
    [I64],
    NOVA_RESOLVE,
    target,
  ) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let installer = JitCodeInstaller(fn(_) { None }, code_quota~)
  let bridge = installer.install_trampoline_bytes(bytes)
  errdefer bridge.release()
  let arm = target is AArch64
  let resolver = link_nova_stub(@nova.resolver_stub(arm), {
    "nova.bridge": bridge.entry_address(),
  }) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let slow = installer.install_trampoline_bytes(resolver)
  let arena = @jit_ffi.ExecArenaHandle::new()
  let cells = FixedArray::make(count * 2, 0L)
  let runtime = RuntimeSymbolResolver::with_wasmoon_runtime_symbols()
  runtime.add_symbol("nova.bridge", bridge.entry_address())
  {
    first,
    cells,
    targets: FixedArray::make(count, 0L),
    final_bodies: FixedArray::make(count, false),
    bridge,
    slow,
    arena,
    arena_reservation: None,
    arena_reserved_bytes: 0L,
    arm,
    runtime,
  }
}

///|
pub fn nova_initial_budget_cell(budget : Int32?) -> Int64 {
  match budget {
    Some(b) => @nova.initial_budget_cell(b)
    None => -1L
  }
}

///|
/// Discount large straight-line bodies that MilkIR can often simplify cheaply.
/// Above 12 KiB, spread out expensive promotions without delaying a hot
/// function by more than two extra windows. Keep bit zero free for returns.
fn nova_refill_budget(
  budget : Int32?,
  code_size : Int32,
  conditional_paths : Int32,
) -> Int64 {
  let pivot = 12L * 1024L
  let weight = code_size.to_int64().min(conditional_paths.to_int64() * 1024L)
  guard weight > pivot && budget is Some(b) && @nova.supports_return_mark(b) else {
    return 0L
  }
  (2L * b.to_int64() * (weight - pivot) / (weight + pivot)) & -2L
}

///|
/// The VMContext table remains the source of instance-bound funcrefs.
/// Only direct calls within this instance can bypass those bindings.
fn NativeEntryTable::bind(
  self : NativeEntryTable,
  batch : NativeCallableBatch,
) -> Unit {
  for i in 0..<self.targets.length() {
    self.targets[i] = batch.entry_address(i)
  }
}

///|
/// Return the current direct-call target address for `index` within this instance.
pub fn NativeEntryTable::target_address(
  self : NativeEntryTable,
  index : Int32,
) -> Int64 {
  if index >= 0 && index < self.targets.length() {
    self.targets[index]
  } else {
    0L
  }
}

///|
pub fn NativeEntryTable::is_final(
  self : NativeEntryTable,
  index : Int32,
) -> Bool {
  index >= self.first &&
  index < self.final_bodies.length() &&
  self.final_bodies[index]
}

///|
pub fn NativeEntryTable::settle_final(
  self : NativeEntryTable,
  index : Int32,
) -> Int64 {
  if self.is_final(index) {
    self.cells[2 * index + 1] = -1L
  }
  self.target_address(index)
}

///|
/// Only ordinary returns exhaust the full cell to zero. A non-OSR
/// backedge leaves the high word set and must promote on reentry.
pub fn NativeEntryTable::refill_after_return(
  self : NativeEntryTable,
  index : Int32,
  extra : Int64,
) -> Int64? {
  guard self.is_mutable_callee(index) &&
    self.cells[2 * index] != 0L &&
    self.cells[2 * index + 1] == 0L else {
    return None
  }
  // Retain the return mark for a backedge in the next invocation.
  self.cells[2 * index + 1] = extra | 1L
  Some(self.cells[2 * index])
}

///|
/// Check whether a baseline backedge expiry belongs to a function that has
/// already completed at least one call. When so, zero its remaining budget so
/// any failed promotion retries on reentry, and return an even grace budget
/// allowing the in-flight Nova loop to finish while subsequent calls enter Tier 1.
pub fn NativeEntryTable::begin_repeated_callee_promotion(
  self : NativeEntryTable,
  index : Int32,
  budget : Int32?,
) -> Int64? {
  guard index >= self.first &&
    index < self.final_bodies.length() &&
    !self.final_bodies[index] &&
    budget is Some(b) &&
    @nova.supports_return_mark(b) else {
    return None
  }
  let remaining = self.cells[2 * index + 1]
  guard remaining > 0L && (remaining & 1L) != 0L else { return None }
  self.cells[2 * index + 1] = 0L
  Some(@nova.initial_budget_cell(b))
}

///|
/// Track final ordinary bodies explicitly so a promoted repeated callee stays
/// non-mutable even while an in-flight baseline loop finishes its grace budget.
pub fn NativeEntryTable::is_mutable_callee(
  self : NativeEntryTable,
  index : Int32,
) -> Bool {
  index >= self.first &&
  index < self.final_bodies.length() &&
  !self.final_bodies[index]
}

///|
fn NativeEntryTable::reserve_arena_bytes(
  self : NativeEntryTable,
  code_quota : @jit_ffi.Quota?,
  code_size : Int32,
) -> Int64 raise JitInstallError {
  let prev = self.arena_reserved_bytes
  guard code_quota is Some(quota) else { return prev }
  let next = prev + code_size.to_int64()
  match self.arena_reservation {
    Some(reservation) => {
      guard reservation.resize(next) else { raise CodeQuotaExceeded }
    }
    None => {
      let reservation = @jit_ffi.Reservation::new(quota, next)
      guard reservation.valid() else { raise CodeQuotaExceeded }
      self.arena.bind_reservation(reservation)
      self.arena_reservation = Some(reservation)
    }
  }
  self.arena_reserved_bytes = next
  prev
}

///|
fn NativeEntryTable::restore_arena_bytes(
  self : NativeEntryTable,
  prev : Int64,
) -> Unit {
  if self.arena_reserved_bytes == prev {
    return
  }
  if self.arena_reservation is Some(reservation) {
    if prev <= 0L {
      reservation.close()
      self.arena_reservation = None
    } else {
      reservation.resize(prev) |> ignore
    }
  }
  self.arena_reserved_bytes = prev
}

///|
/// Fast single-body link and installation directly into the shared `ExecArena`
/// without `Artifact` wrapping, `verify_artifact`, or `O(max_func_idx)` tables.
/// Set `compact_sources` to use `source_map` and leave `sources` empty for
/// compact baseline bodies. The default preserves the expanded array API.
pub fn NativeEntryTable::install_single(
  self : NativeEntryTable,
  compiler : @compiler.NovaCompiler,
  index : Int32,
  budget~ : Int32?,
  optimize~ : Bool,
  osr_ordinal~ : Int32 = 0,
  cache~ : TieredCache? = None,
  compact_sources~ : Bool = false,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledNovaBody raise Error {
  if osr_ordinal != 0 && self.has_body(index) is Some(true) {
    if self.is_final(index) {
      self.cells[2 * index + 1] = -1L
    } else if self.cells[2 * index + 1] > 0L {
      self.cells[2 * index + 1] = 0L
    }
  }
  let compiled = compiler.compile_single_body(
    index,
    budget~,
    optimize~,
    osr_ordinal~,
    mutable_callee=Some(fn(i) {
      !(i == index && budget is None) && self.is_mutable_callee(i)
    }),
  )
  let object = compiled.object
  let has_relocs = !object.relocations().is_empty()
  let arm_plan = if has_relocs && self.arm {
    Some(
      @aarch64_target.prepare_aarch64_link(object) catch {
        e =>
          raise @installer.JitInstallError::RelocationFailed(
            function_index=index,
            message=e.to_string(),
          )
      },
    )
  } else {
    None
  }
  let x64_plan = if has_relocs && !self.arm {
    Some(
      @x64_target.prepare_x64_link(object) catch {
        e =>
          raise @installer.JitInstallError::RelocationFailed(
            function_index=index,
            message=e.to_string(),
          )
      },
    )
  } else {
    None
  }
  let code_size = match (arm_plan, x64_plan) {
    (Some(plan), _) => plan.code().length()
    (_, Some(plan)) => plan.code().length()
    _ => object.code().length()
  }
  if compiled.entry_offset < 0 || compiled.entry_offset >= code_size {
    raise @installer.JitInstallError::RegistrationFailed(
      function_index=index,
      message="entry offset is outside linked code",
    )
  }
  let prev_reserved = self.reserve_arena_bytes(code_quota, code_size)
  let code_address = self.arena.stage(code_size)
  if code_address == 0L {
    self.restore_arena_bytes(prev_reserved)
    raise @installer.JitInstallError::AllocationFailed(function_index=index)
  }
  let targets = self.targets
  let runtime = self.runtime
  let entry_offset = compiled.entry_offset
  fn resolve_symbol(target : @code_object.RelocationTarget) -> Int64? {
    let name = match target {
      Code(s) => s.name
      External(s) => s.name
      Data(_) => return None
    }
    if @artifact.parse_default_wasm_func_symbol(name) is Some(callee) {
      if callee == index && entry_offset == 0 {
        return Some(code_address)
      }
      if callee >= 0 && callee < targets.length() {
        let addr = targets[callee]
        if addr != 0L {
          return Some(addr)
        }
      }
      return None
    }
    runtime.resolve(name)
  }
  let mut committed = false
  errdefer (if !committed {
    self.arena.abort_stage()
    self.restore_arena_bytes(prev_reserved)
  })
  let linked_array = match (arm_plan, x64_plan) {
    (Some(plan), _) =>
      plan.link(code_address, resolve_symbol) catch {
        e =>
          raise @installer.JitInstallError::RelocationFailed(
            function_index=index,
            message=e.to_string(),
          )
      }
    (_, Some(plan)) =>
      plan.link(code_address, resolve_symbol) catch {
        e =>
          raise @installer.JitInstallError::RelocationFailed(
            function_index=index,
            message=e.to_string(),
          )
      }
    _ => object.code()
  }
  let bytes = Bytes::from_array(linked_array[:])
  guard self.arena.commit_body(bytes, code_size) is Some(slab_commit) else {
    raise @installer.JitInstallError::ProtectionFailed(function_index=index)
  }
  committed = true
  let source_map = if compact_sources {
    object.source_map()
  } else {
    Full(object.sources())
  }
  let installed : InstalledNovaBody = {
    function_index: index,
    refill_budget: nova_refill_budget(
      budget,
      code_size,
      compiled.conditional_paths,
    ),
    code_address,
    entry_address: code_address + entry_offset.to_int64(),
    code_size,
    slab_base: slab_commit.slab_base,
    slab_committed_end: slab_commit.slab_committed_end,
    is_new_slab: slab_commit.is_new_slab,
    prev_slab_used: slab_commit.prev_slab_used,
    prev_reserved_bytes: prev_reserved,
    source_map,
    sources: match source_map {
      Full(sites) => sites
      Compact(_, _, _) => []
    },
    safepoints: object.safepoints(),
  }
  errdefer self.rollback_last_body(installed)
  if optimize && osr_ordinal == 0 && cache is Some(c) {
    c.record(compiler, compiled.to_artifact(compiler))
  }
  installed
}

///|
pub fn NativeEntryTable::rollback_last_body(
  self : NativeEntryTable,
  body : InstalledNovaBody,
) -> Unit {
  self.arena.rollback_body(body.prev_slab_used, body.is_new_slab)
  self.restore_arena_bytes(body.prev_reserved_bytes)
}

///|
/// Keep an unresolved edge mutable even if the caller reaches its final
/// tier first. A final recursive edge can bind to the image being installed.
pub fn NativeEntryTable::install(
  self : NativeEntryTable,
  compiler : @compiler.NovaCompiler,
  index : Int32,
  budget~ : Int32?,
  optimize~ : Bool,
  osr_ordinal~ : Int32 = 0,
  cache~ : TieredCache? = None,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode raise Error {
  // OSR branches before storing the exhausted counter. Leave a nested
  // promotion's -1 intact and request an ordinary promotion on reentry.
  if osr_ordinal != 0 && self.has_body(index) is Some(true) {
    if self.is_final(index) {
      self.cells[2 * index + 1] = -1L
    } else if self.cells[2 * index + 1] > 0L {
      self.cells[2 * index + 1] = 0L
    }
  }
  let artifact = compiler.compile_entry(
    index,
    budget~,
    optimize~,
    osr_ordinal~,
    mutable_callee=Some(fn(i) {
      !(i == index && budget is None) && self.is_mutable_callee(i)
    }),
  )
  let image = self.install_image(artifact, optimize~, code_quota~)
  errdefer image.release()
  if optimize && osr_ordinal == 0 && cache is Some(c) {
    c.record(compiler, artifact)
  }
  image
}

///|
fn NativeEntryTable::install_image(
  self : NativeEntryTable,
  artifact : @artifact.Artifact,
  optimize~ : Bool,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode raise Error {
  // This image is owned by the installer and never escapes to an artifact
  // client. Verify it in place. The publisher registers each body's safepoints
  // directly, so a module-sized PreparedSafepoints table would be redundant.
  let compatibility = jit_artifact_compatibility(artifact.manifest)
  compatibility.runtime_symbols.push(ExternalSymbol("nova.bridge"))
  let loaded = @artifact_loader.verify_artifact(artifact, compatibility)
  // Symbolic edges bind to this instance's current targets.
  let runtime = self.runtime
  for imp in artifact.imports {
    runtime.add_symbol(imp.symbol.name, self.targets[imp.function_index])
  }
  let installer = JitCodeInstaller(
    fn(target) {
      match target {
        External(symbol) => runtime.resolve(symbol.name)
        _ => None
      }
    },
    code_quota~,
  )
  // Baseline and MilkIR bodies share a manifest. Only spread individual
  // optimized entries, keeping private OSR continuations page aligned.
  let offset_hint = if optimize &&
    artifact.functions.length() == 1 &&
    artifact.functions[0].entry_offset == 0 {
    artifact.functions[0].identity.function_index.reinterpret_as_uint() * 256U
  } else {
    0U
  }
  installer.install(loaded, offset_hint~)
}

///|
fn NativeEntryTable::stubs(
  self : NativeEntryTable,
  context : Int64,
  offsets : FixedArray[Int32],
) -> Array[Byte] raise JitInstallError {
  link_nova_stub(@nova.entry_stubs(self.arm, self.first, offsets), {
    "nova.context": context,
    "nova.slow": self.slow.entry_address(),
  }) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
}

///|
pub fn NativeEntryTable::has_body(
  self : NativeEntryTable,
  index : Int32,
) -> Bool? {
  guard index >= self.first && index < self.cells.length() / 2 else {
    return None
  }
  Some(self.cells[index * 2] != 0L)
}

///|
pub fn NativeEntryTable::publish(
  self : NativeEntryTable,
  index : Int32,
  body : Int64,
  budget : Int64,
  final_body~ : Bool = budget < 0L,
) -> Unit {
  self.cells[2 * index] = body
  self.cells[2 * index + 1] = budget
  if final_body {
    self.final_bodies[index] = true
    self.targets[index] = body
  }
}

///|
pub fn NativeEntryTable::release(self : NativeEntryTable) -> Unit {
  self.arena.release()
  self.arena_reservation = None
  self.arena_reserved_bytes = 0L
  self.slow.release()
  self.bridge.release()
}
