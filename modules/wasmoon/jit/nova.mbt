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
  mut promoted : Int32
  mut cache : @wasmoon_jit.TieredCache?
  mut cached : Int32
  mut experimental : Int32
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
    promoted: 0,
    cache: None,
    cached: 0,
    experimental: 0,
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
  state.cached
}

///|
pub fn JITModule::nova_counts(self : JITModule) -> (Int32, Int32) {
  guard self.nova is Some(state) else { return (0, 0) }
  (
    state.images.length() -
    state.promoted -
    state.cached -
    state.experimental -
    state.osr.length(),
    state.promoted,
  )
}

///|
pub fn JITModule::nova_experimental_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.experimental
}

///|
/// Count installed loop continuations separately from ordinary promotions.
pub fn JITModule::nova_osr_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.osr.length()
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
    cache.install_cached(state.entries, index, code_quota~, (i, image) => {
      self.publish_body(state, i, image, Cached)
    })
    is Some(entry) {
    return entry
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
      return self.publish_body(state, index, install(true), Experimental)
    e => raise e
  }
  let kind : NovaBodyKind = if ordinal != 0 {
    Osr(ordinal)
  } else if promote {
    Promoted
  } else {
    Baseline
  }
  self.publish_body(state, index, image, kind)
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
fn JITModule::publish_body(
  self : JITModule,
  state : NovaState,
  index : Int32,
  image : @wasmoon_jit.InstalledCode,
  kind : NovaBodyKind,
) -> Int64 raise Error {
  errdefer image.release()
  guard self.context is Some(context) else { fail("missing Nova context") }
  let body = image.functions()[0]
  let sources = body.sources()
  // OSR continuations cannot allocate guest objects. Their private code
  // must not overwrite the ordinary entry's allocation stack maps.
  guard kind is Osr(_) ||
    context.ctx.register_safepoints(index, body.safepoints()) else {
    fail("Nova safepoint registration failed")
  }
  // Keep earlier versions alive across nested calls and suspended invocations.
  state.images.push(image)
  let start = body.code_address()
  let position = match
    self.address_ranges.binary_search_by(r => r.start.compare(start)) {
    Ok(i) | Err(i) => i
  }
  self.address_ranges.insert(position, {
    sources: Some(sources),
    start,
    end: body.code_address() + body.code_size().to_int64(),
    func_idx: index,
  })
  self.cached_code_ranges = None
  if !(kind is Osr(_)) && self.func_store.get(index) is Some(current) {
    self.func_store.overrides[index] = {
      ..current,
      code_size: body.code_size(),
      source_ranges: sources,
      lazy_sources: None,
    }
  }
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
      state.osr[(index, ordinal)] = body.entry_address()
      return body.entry_address()
    }
    Cached => state.cached += 1
    Promoted => state.promoted += 1
    Experimental => state.experimental += 1
    Baseline => ()
  }
  state.entries.publish(
    index,
    body.entry_address(),
    if kind is Baseline {
      state.budget.unwrap_or(-1).to_int64()
    } else {
      -1L
    },
  )
  body.entry_address()
}
