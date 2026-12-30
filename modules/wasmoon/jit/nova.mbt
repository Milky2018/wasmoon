///|
/// Count published function bodies independently of code image ownership.
pub struct NovaStats {
  mut baseline : Int32
  mut promoted : Int32
  mut experimental : Int32
  mut osr : Int32
  mut cached : Int32
}

///|
pub fn NovaStats::new() -> NovaStats {
  { baseline: 0, promoted: 0, experimental: 0, osr: 0, cached: 0, }
}

///|
pub fn NovaStats::add_module(self : NovaStats, jm : JITModule) -> Unit {
  guard jm.nova is Some(state) else { return }
  self.baseline += state.stats.baseline
  self.promoted += state.stats.promoted
  self.experimental += state.stats.experimental
  self.osr += state.stats.osr
  self.cached += state.stats.cached
}

///|
/// Tiering policy for the lifetime of one Nova instance.
pub(all) enum NovaBudget {
  Baseline
  Fixed(Int32)
  Adaptive(Int32)
}

///|
fn NovaBudget::initial(self : NovaBudget) -> Int32? {
  match self {
    Baseline => None
    Fixed(n) | Adaptive(n) => Some(n)
  }
}

///|
priv struct NovaState {
  compiler : @compiler.NovaCompiler
  entries : @wasmoon_jit.NativeEntryTable
  budget : Int32?
  refills : Map[Int32, Int64]?
  resources : @runtime.ResourceBudget?
  images : Array[@wasmoon_jit.InstalledCode]
  coarse_ranges : Array[(Int64, Int64)]
  osr : Map[(Int32, Int32), Int64]
  resolving : Set[Int32]
  mut standalone_error : @runtime.RuntimeError?
  stats : NovaStats
  mut cache : @wasmoon_jit.TieredCache?
}

///|
fn NovaState::new(
  compiler : @compiler.NovaCompiler,
  entries : @wasmoon_jit.NativeEntryTable,
  policy : NovaBudget,
  resources : @runtime.ResourceBudget?,
  coarse_ranges~ : Array[(Int64, Int64)] = [],
) -> NovaState {
  {
    compiler,
    entries,
    budget: policy.initial(),
    refills: if policy is Adaptive(_) {
      Some(Map([]))
    } else {
      None
    },
    resources,
    images: [],
    coarse_ranges,
    osr: {},
    resolving: Set([]),
    standalone_error: None,
    stats: NovaStats::new(),
    cache: None,
  }
}

///|
fn NovaState::release(self : NovaState) -> Unit {
  self.entries.release()
  for image in self.images {
    image.release()
  }
  self.images.clear()
  self.coarse_ranges.clear()
  self.osr.clear()
}

///|
/// Install stable instance entries before executing any Wasm, including start.
/// A missing budget requests baseline-only execution.
pub fn JITModule::load_nova(
  compiler : @compiler.NovaCompiler,
  signatures : FixedArray[@types.FuncType],
  resolve : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  function_names~ : Array[String] = [],
  name_resolver~ : ((Int32) -> String?)? = None,
  resource_budget~ : @runtime.ResourceBudget? = None,
  budget~ : Int32? = None,
) -> JITModule raise Error {
  JITModule::load_nova_with_policy(
    compiler,
    signatures,
    resolve,
    if budget is Some(n) {
      Fixed(n)
    } else {
      Baseline
    },
    function_names~,
    name_resolver~,
    resource_budget~,
  )
}

///|
/// Load Nova with an explicit policy. Only Adaptive permits one cost-based
/// budget extension after a return or tail call.
pub fn JITModule::load_nova_with_policy(
  compiler : @compiler.NovaCompiler,
  signatures : FixedArray[@types.FuncType],
  resolve : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  policy : NovaBudget,
  function_names~ : Array[String] = [],
  name_resolver~ : ((Int32) -> String?)? = None,
  resource_budget~ : @runtime.ResourceBudget? = None,
) -> JITModule raise Error {
  if policy.initial() is Some(n) && n <= 0 {
    fail("Nova tiering budget must be positive")
  }
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(
    compiler.runtime_entry_image(),
  )
  let jm = load_with_import_resolver_using_registrar(
    loaded,
    signatures,
    resolve,
    function_names,
    None,
    ctx => loaded.bind_safepoints(ctx.ctx),
    name_resolver~,
    resource_budget~,
    nova=Some((compiler, policy)),
  )
  // First entry always needs the resolver, even without host imports.
  jm.set_hostcall_frame_callback(_ => HostcallTrap(3))
  jm
}

///|
pub fn JITModule::open_tiered_cache(
  self : JITModule,
  caches : @wasmoon_jit.TieredCaches,
) -> Bool {
  guard self.nova is Some(state) && state.budget is Some(_) else {
    return false
  }
  state.cache = caches.open(state.compiler)
  state.cache is Some(_)
}

///|
pub fn JITModule::nova_counts(self : JITModule) -> (Int32, Int32) {
  guard self.nova is Some(state) else { return (0, 0) }
  (state.stats.baseline, state.stats.promoted)
}

///|
pub fn JITModule::nova_experimental_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.stats.experimental
}

///|
/// Count installed loop continuations separately from ordinary promotions.
pub fn JITModule::nova_osr_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.stats.osr
}

///|
fn JITModule::resolve_entry(
  self : JITModule,
  state : NovaState,
  frame : @wasmoon_jit.HostcallFrame,
  on_error : (@runtime.RuntimeError) -> Bool,
) -> @wasmoon_jit.NativeHostcallOutcome {
  let index = frame.argument(0).to_int()
  let ordinal = frame.argument(1).to_int()
  if ordinal != 0 && state.osr.get((index, ordinal)) is Some(entry) {
    frame.set_result(0, entry)
    return HostcallCompleted
  }
  guard state.resolving.insert_and_check(index) else { return HostcallTrap(8) }
  defer state.resolving.remove(index) |> ignore
  let entry = self.publish_entry(state, index, ordinal) catch {
    e => {
      let error : @runtime.RuntimeError = match e {
        @wasmoon_jit.JitInstallError::CodeQuotaExceeded =>
          ResourceLimitExceeded(CodeBytes)
        _ => LinkErrorDetail(e.to_string())
      }
      if !on_error(error) {
        state.standalone_error = Some(error)
      }
      return HostcallTrap(8)
    }
  }
  frame.set_result(0, entry)
  HostcallCompleted
}

///|
fn JITModule::publish_entry(
  self : JITModule,
  state : NovaState,
  index : Int32,
  ordinal : Int32,
) -> Int64 raise Error {
  guard state.entries.has_body(index) is Some(promote) else {
    fail("invalid Nova function index")
  }
  if ordinal == 0 && state.entries.is_final(index) {
    return state.entries.settle_final(index)
  }
  // Consume eligibility even on a backedge or failed promotion. A retry
  // must never postpone an OSR request or receive a second window.
  let refill = if promote && state.refills is Some(pending) {
    pending.remove_and_get(index)
  } else {
    None
  }
  let code_quota = state.resources.map(b => b.native_quota(CodeBytes))
  let resume_grace = if ordinal != 0 && promote {
    state.entries.begin_repeated_callee_promotion(index, state.budget)
  } else {
    None
  }
  let effective_ordinal = if resume_grace is Some(_) { 0 } else { ordinal }
  if effective_ordinal == 0 &&
    state.cache is Some(cache) &&
    cache.install_cached(state.entries, index, code_quota~) is Some(image) {
    let entry = self.publish_image(state, image, Cached, resume_grace~)
    return if resume_grace is Some(_) { 0L } else { entry }
  }
  if ordinal == 0 &&
    refill is Some(extra) &&
    state.entries.refill_after_return(index, extra) is Some(entry) {
    return entry
  }
  fn install(optimize : Bool) -> @wasmoon_jit.InstalledNovaBody raise Error {
    state.entries.install_single(
      state.compiler,
      index,
      budget=if optimize { None } else { state.budget },
      optimize~,
      osr_ordinal=effective_ordinal,
      cache=if promote { state.cache } else { None },
      compact_sources=true,
      code_quota~,
    )
  }
  // Only stack switching may skip the first tier. Never retry ordinary
  // compilation, linking or quota failures with a different compiler.
  let body = install(promote) catch {
    @compiler.JITCompileError::NovaExperimental(_, _) if !promote &&
      state.budget is Some(_) =>
      return self.publish_single_body(state, install(true), Experimental)
    e => raise e
  }
  let kind : NovaBodyKind = if effective_ordinal != 0 {
    Osr(effective_ordinal)
  } else if promote {
    Promoted
  } else {
    Baseline
  }
  let entry = self.publish_single_body(state, body, kind, resume_grace~)
  if resume_grace is Some(_) {
    0L
  } else {
    entry
  }
}

///|
priv enum NovaBodyKind {
  Baseline
  Promoted
  Experimental
  Cached
  Osr(Int32)
}

///|
fn JITModule::update_nova_coarse_range(
  self : JITModule,
  state : NovaState,
  context : JITContext,
  range_start : Int64,
  range_end : Int64,
  extend_existing~ : Bool,
) -> Unit {
  if extend_existing && self.cached_code_ranges is Some(flat) {
    for i, pair in state.coarse_ranges {
      if pair.0 == range_start {
        state.coarse_ranges[i] = (range_start, range_end)
        if 2 * i + 1 < flat.length() {
          flat[2 * i + 1] = range_end
          return
        }
        break
      }
    }
  }
  let mut pos = state.coarse_ranges.length()
  for i, pair in state.coarse_ranges {
    if pair.0 >= range_start {
      pos = i
      break
    }
  }
  if pos < state.coarse_ranges.length() &&
    state.coarse_ranges[pos].0 == range_start {
    state.coarse_ranges[pos] = (range_start, range_end)
  } else {
    state.coarse_ranges.insert(pos, (range_start, range_end))
  }
  self.cached_code_ranges = None
  let ranges = self.native_code_ranges()
  context.ctx.set_code_ranges(ranges)
  if self.linked_code is Some(code) {
    code.set_ranges(ranges)
  }
  if self.trap_code is Some(code) {
    code.set_ranges(ranges)
  }
}

///|
fn JITModule::record_nova_body_range_and_store(
  self : JITModule,
  index : Int32,
  code_address : Int64,
  code_size : Int32,
  sources : @wasmoon_jit.SourceMap,
  ordinary~ : Bool,
) -> Unit {
  self.address_ranges.append({
    sources: Some(sources),
    start: code_address,
    end: code_address + code_size.to_int64(),
    func_idx: index,
  })
  if ordinary {
    self.func_store.published_bodies[index] = (code_size, sources)
    if self.func_store.overrides.get(index) is Some(current) {
      self.func_store.overrides[index] = {
        ..current,
        code_size,
        source_ranges: sources,
        lazy_sources: None,
      }
    }
  }
}

///|
fn record_ordinary_nova_publication_stats(
  state : NovaState,
  kind : NovaBodyKind,
  count~ : Int32 = 1,
) -> Unit {
  match kind {
    Cached => state.stats.cached += count
    Promoted => state.stats.promoted += 1
    Experimental => state.stats.experimental += 1
    Baseline => state.stats.baseline += 1
    Osr(_) => ()
  }
}

///|
fn JITModule::publish_single_body(
  self : JITModule,
  state : NovaState,
  body : @wasmoon_jit.InstalledNovaBody,
  kind : NovaBodyKind,
  resume_grace~ : Int64? = None,
) -> Int64 raise Error {
  guard self.context is Some(context) else {
    state.entries.rollback_last_body(body)
    fail("missing Nova context")
  }
  let index = body.function_index
  // OSR continuations cannot allocate guest objects. Their private code
  // must not overwrite the ordinary entry's allocation stack maps.
  let ordinary = !(kind is Osr(_))
  if ordinary {
    guard context.ctx.register_safepoints(index, body.safepoints) else {
      state.entries.rollback_last_body(body)
      fail("Nova safepoint registration failed")
    }
  }
  self.record_nova_body_range_and_store(
    index,
    body.code_address,
    body.code_size,
    body.source_map,
    ordinary~,
  )
  self.update_nova_coarse_range(
    state,
    context,
    body.slab_base,
    body.slab_committed_end,
    extend_existing=!body.is_new_slab,
  )
  if kind is Osr(ordinal) {
    if state.entries.is_final(index) {
      state.entries.settle_final(index) |> ignore
    }
    state.osr[(index, ordinal)] = body.entry_address
    state.stats.osr += 1
    return body.entry_address
  }
  record_ordinary_nova_publication_stats(state, kind)
  let (budget, final_body) = if kind is Baseline {
    if body.refill_budget > 0L && state.refills is Some(pending) {
      pending[index] = body.refill_budget
    }
    (@wasmoon_jit.nova_initial_budget_cell(state.budget), state.budget is None)
  } else {
    (resume_grace.unwrap_or(-1L), true)
  }
  state.entries.publish(index, body.entry_address, budget, final_body~)
  body.entry_address
}

///|
fn JITModule::publish_image(
  self : JITModule,
  state : NovaState,
  image : @wasmoon_jit.InstalledCode,
  kind : NovaBodyKind,
  resume_grace~ : Int64? = None,
) -> Int64 raise Error {
  errdefer image.release()
  guard self.context is Some(context) else { fail("missing Nova context") }
  let bodies = image.functions_view()
  let root = bodies[0]
  // OSR continuations cannot allocate guest objects. Their private code
  // must not overwrite the ordinary entry's allocation stack maps.
  let ordinary = !(kind is Osr(_))
  if ordinary {
    for body in bodies {
      guard context.ctx.register_safepoints(
        body.function_index(),
        body.safepoints(),
      ) else {
        fail("Nova safepoint registration failed")
      }
    }
  }
  // Keep earlier versions alive across nested calls and suspended invocations.
  state.images.push(image)
  let mut batch_start = root.code_address()
  let mut batch_end = batch_start
  for body in bodies {
    let start = body.code_address()
    let end = start + body.code_size().to_int64()
    if start < batch_start {
      batch_start = start
    }
    if end > batch_end {
      batch_end = end
    }
    self.record_nova_body_range_and_store(
      body.function_index(),
      start,
      body.code_size(),
      Full(body.sources()),
      ordinary~,
    )
  }
  if batch_end > batch_start {
    self.update_nova_coarse_range(
      state,
      context,
      batch_start,
      batch_end,
      extend_existing=false,
    )
  }
  if kind is Osr(ordinal) {
    if state.entries.is_final(root.function_index()) {
      state.entries.settle_final(root.function_index()) |> ignore
    }
    state.osr[(root.function_index(), ordinal)] = root.entry_address()
    state.stats.osr += 1
    return root.entry_address()
  }
  record_ordinary_nova_publication_stats(state, kind, count=bodies.length())
  for body in bodies {
    let idx = body.function_index()
    if state.refills is Some(pending) {
      pending.remove(idx)
    }
    let (budget, final_body) = if kind is Baseline {
      (
        @wasmoon_jit.nova_initial_budget_cell(state.budget),
        state.budget is None,
      )
    } else if idx == root.function_index() {
      (resume_grace.unwrap_or(-1L), true)
    } else {
      (-1L, true)
    }
    state.entries.publish(idx, body.entry_address(), budget, final_body~)
  }
  root.entry_address()
}
