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
priv struct NovaState {
  compiler : @compiler.NovaCompiler
  entries : @wasmoon_jit.NativeEntryTable
  budget : Int32?
  resources : @runtime.ResourceBudget?
  images : Array[@wasmoon_jit.InstalledCode]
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
  budget : Int32?,
  resources : @runtime.ResourceBudget?,
) -> NovaState {
  {
    compiler,
    entries,
    budget,
    resources,
    images: [],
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
  self.osr.clear()
}

///|
/// Install stable instance entries before executing any Wasm, including start.
/// A missing budget requests baseline-only execution.
pub fn JITModule::load_nova(
  compiler : @compiler.NovaCompiler,
  signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])],
  resolve : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  function_names~ : Array[String] = [],
  resource_budget~ : @runtime.ResourceBudget? = None,
  budget~ : Int32? = None,
) -> JITModule raise Error {
  if budget is Some(n) && n <= 0 {
    fail("Nova tiering budget must be positive")
  }
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(compiler.entry_image())
  let jm = load_with_import_resolver_using_registrar(
    loaded,
    signatures,
    resolve,
    function_names,
    None,
    ctx => loaded.bind_safepoints(ctx.ctx),
    resource_budget~,
    nova=Some((compiler, budget)),
  )
  // First entry always needs the resolver, even without host imports.
  jm.set_hostcall_frame_callback(_ => HostcallTrap(3))
  jm
}

///|
pub fn JITModule::open_tiered_cache(
  self : JITModule,
  directory : String,
  caches : Map[String, @wasmoon_jit.TieredCache],
) -> Bool {
  guard self.nova is Some(state) && state.budget is Some(_) else {
    return false
  }
  state.cache = @wasmoon_jit.TieredCache::open(
    directory,
    state.compiler,
    caches,
  )
  state.cache is Some(_)
}

///|
pub fn JITModule::nova_cached_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.stats.cached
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
  let code_quota = state.resources.map(b => b.native_quota(CodeBytes))
  if !promote &&
    ordinal == 0 &&
    state.cache is Some(cache) &&
    cache.install_cached(state.entries, index, code_quota~) is Some(image) {
    return self.publish_image(state, image, Cached)
  }
  fn install(optimize : Bool) -> @wasmoon_jit.InstalledCode raise Error {
    state.entries.install(
      state.compiler,
      index,
      budget=if optimize { None } else { state.budget },
      optimize~,
      osr_ordinal=ordinal,
      cache=if promote { state.cache } else { None },
      code_quota~,
    )
  }
  // Only stack switching may skip the first tier. Never retry ordinary
  // compilation, linking or quota failures with a different compiler.
  let image = install(promote) catch {
    @compiler.JITCompileError::NovaExperimental(_, _) if !promote &&
      state.budget is Some(_) =>
      return self.publish_image(state, install(true), Experimental)
    e => raise e
  }
  let kind : NovaBodyKind = if ordinal != 0 {
    Osr(ordinal)
  } else if promote {
    Promoted
  } else {
    Baseline
  }
  self.publish_image(state, image, kind)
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
fn JITModule::publish_image(
  self : JITModule,
  state : NovaState,
  image : @wasmoon_jit.InstalledCode,
  kind : NovaBodyKind,
) -> Int64 raise Error {
  errdefer image.release()
  guard self.context is Some(context) else { fail("missing Nova context") }
  let bodies = image.functions_view()
  let root = bodies[0]
  // OSR continuations cannot allocate guest objects. Their private code
  // must not overwrite the ordinary entry's allocation stack maps.
  if !(kind is Osr(_)) {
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
  // The installer lays out bodies in order in a single allocation. Move the
  // suffix once and preserve the array shared with the trap reporter.
  let addresses = self.address_ranges
  let first = root.code_address()
  let position = match addresses.binary_search_by(r => r.start.compare(first)) {
    Ok(i) | Err(i) => i
  }
  for i, body in bodies {
    let index = body.function_index()
    let sources = body.sources()
    let start = body.code_address()
    let range = {
      sources: Some(sources),
      start,
      end: start + body.code_size().to_int64(),
      func_idx: index,
    }
    if i == 0 {
      let count = addresses.length()
      addresses.resize(count + bodies.length(), range)
      addresses[position:count].blit_to(
        addresses,
        dst_offset=position + bodies.length(),
      )
    }
    addresses[position + i] = range
    if !(kind is Osr(_)) && self.func_store.get(index) is Some(current) {
      self.func_store.overrides[index] = {
        ..current,
        code_size: body.code_size(),
        source_ranges: sources,
        lazy_sources: None,
      }
    }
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
  match kind {
    Osr(ordinal) => {
      state.osr[(root.function_index(), ordinal)] = root.entry_address()
      state.stats.osr += 1
      return root.entry_address()
    }
    Cached => state.stats.cached += bodies.length()
    Promoted => state.stats.promoted += 1
    Experimental => state.stats.experimental += 1
    Baseline => state.stats.baseline += 1
  }
  let budget = if kind is Baseline {
    state.budget.unwrap_or(-1).to_int64()
  } else {
    -1L
  }
  for body in bodies {
    state.entries.publish(body.function_index(), body.entry_address(), budget)
  }
  root.entry_address()
}
