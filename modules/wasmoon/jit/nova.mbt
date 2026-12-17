///|
priv struct NovaState {
  compiler : @compiler.NovaCompiler
  entries : @wasmoon_jit.NativeEntryTable
  budget : Int32?
  resources : @runtime.ResourceBudget?
  images : Array[@wasmoon_jit.InstalledCode]
  resolving : Set[Int32]
  mut standalone_error : @runtime.RuntimeError?
  mut promoted : Int32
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
    resolving: Set([]),
    standalone_error: None,
    promoted: 0,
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
pub fn JITModule::nova_counts(self : JITModule) -> (Int32, Int32) {
  guard self.nova is Some(state) else { return (0, 0) }
  (state.images.length() - state.promoted - state.experimental, state.promoted)
}

///|
pub fn JITModule::nova_experimental_count(self : JITModule) -> Int32 {
  guard self.nova is Some(state) else { return 0 }
  state.experimental
}

///|
fn JITModule::resolve_entry(
  self : JITModule,
  state : NovaState,
  index : Int32,
  on_error : (@runtime.RuntimeError) -> Bool,
) -> @wasmoon_jit.NativeHostcallOutcome {
  guard state.resolving.insert_and_check(index) else { return HostcallTrap(8) }
  defer state.resolving.remove(index) |> ignore
  self.publish_entry(state, index) catch {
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
  HostcallCompleted
}

///|
fn JITModule::publish_entry(
  self : JITModule,
  state : NovaState,
  index : Int32,
) -> Unit raise Error {
  guard self.context is Some(context) &&
    state.entries.has_body(index) is Some(promote) else {
    fail("invalid Nova function index")
  }
  fn install(optimize : Bool) -> @wasmoon_jit.InstalledCode raise Error {
    state.entries.install(
      state.compiler,
      index,
      budget=if optimize { None } else { state.budget },
      optimize~,
      code_quota=state.resources.map(b => b.native_quota(CodeBytes)),
    )
  }
  // Only stack switching may skip the first tier. Never retry ordinary
  // compilation, linking or quota failures with a different compiler.
  let (image, experimental) = (install(promote), false) catch {
    @compiler.JITCompileError::NovaExperimental(_, _) if !promote &&
      state.budget is Some(_) => (install(true), true)
    e => raise e
  }
  errdefer image.release()
  let body = image.functions()[0]
  let sources = body.sources()
  guard context.ctx.register_safepoints(index, body.safepoints()) else {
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
  if self.func_store.get(index) is Some(current) {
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
  if promote {
    state.promoted += 1
  } else if experimental {
    state.experimental += 1
  }
  state.entries.publish(
    index,
    body.entry_address(),
    if promote || experimental {
      -1L
    } else {
      state.budget.unwrap_or(-1).to_int64()
    },
  )
}
