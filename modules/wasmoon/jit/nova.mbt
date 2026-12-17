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
  (state.images.length() - state.promoted, state.promoted)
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
  let image = state.entries.install(
    state.compiler,
    index,
    budget=if promote { None } else { state.budget },
    optimize=promote,
    code_quota=state.resources.map(b => b.native_quota(CodeBytes)),
  )
  errdefer image.release()
  let body = image.functions()[0]
  let sources = body.sources()
  guard context.ctx.register_safepoints(index, body.safepoints()) else {
    fail("Nova safepoint registration failed")
  }
  // Keep earlier versions alive across nested calls and suspended invocations.
  state.images.push(image)
  self.address_ranges.push({
    sources: Some(sources),
    start: body.code_address(),
    end: body.code_address() + body.code_size().to_int64(),
    func_idx: index,
  })
  self.address_ranges.sort_by((a, b) => a.start.compare(b.start))
  self.functions[index] = {
    ..self.functions[index],
    code_size: body.code_size(),
    source_ranges: sources,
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
  }
  state.entries.publish(
    index,
    body.entry_address(),
    if promote {
      -1L
    } else {
      state.budget.unwrap_or(-1).to_int64()
    },
  )
}
