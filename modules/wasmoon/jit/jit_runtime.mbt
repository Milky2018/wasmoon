///|
/// JIT Execution Runtime
/// Loads and executes verified JIT artifacts.

///|
/// JIT-compiled function ready for execution
pub struct JITFunction {
  func_idx : Int32
  name : String
  priv func_ptr : Int64
  priv code_size : Int32
  priv mut source_ranges : Array[@artifact.SourceSite]
  priv mut lazy_sources : (() -> Array[@artifact.SourceSite])?
  param_types : ReadOnlyArray[@types.ValueType] // Parameter types for proper register allocation
  result_types : ReadOnlyArray[@types.ValueType] // Return types (empty = void, 1 = single, 2+ = multi-value)
}

///|
/// Error when loading a precompiled JIT module
#derive(Debug)
pub suberror JITModuleLoadError {
  ContextAllocationFailed(total_funcs~ : Int32)
  UnsupportedImport(
    import_idx~ : Int32,
    module_name~ : String,
    func_name~ : String,
  )
  ImportTrampolineCompilationFailed(
    import_idx~ : Int32,
    module_name~ : String,
    func_name~ : String,
    message~ : String,
  )
  ArtifactInstallationFailed(cause~ : @wasmoon_jit.JitInstallError)
  CodeQuotaExceeded
  FunctionMetadataRegistrationFailed(func_idx~ : Int32, message~ : String)
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for JITModuleLoadError with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
fn JITFunction::JITFunction(
  func_idx : Int32,
  name : String,
  func_ptr : Int64,
  code_size : Int32,
  param_types : ReadOnlyArray[@types.ValueType],
  result_types : ReadOnlyArray[@types.ValueType],
  source_ranges : Array[@artifact.SourceSite],
  lazy_sources~ : (() -> Array[@artifact.SourceSite])? = None,
) -> JITFunction {
  {
    func_idx,
    name,
    func_ptr,
    code_size,
    param_types,
    result_types,
    source_ranges,
    lazy_sources,
  }
}

///|
/// Resolve a function-relative native byte displacement (as returned by
/// find_func_by_pc) to an original module-byte position. Synthetic/gap bytes
/// return None; retaining this function keeps its source positions owned.
pub fn JITFunction::wasm_offset(
  self : JITFunction,
  native_offset : Int32,
) -> Int64? {
  self.source_site(native_offset).bind(site => site.source.byte_offset)
}

///|
fn JITFunction::source_site(
  self : JITFunction,
  native_offset : Int32,
) -> @artifact.SourceSite? {
  if self.lazy_sources is Some(load) {
    self.source_ranges = load()
    self.lazy_sources = None
  }
  let mut lo = 0
  let mut hi = self.source_ranges.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    if self.source_ranges[mid].offset <= native_offset {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo == 0 {
    return None
  }
  let site = self.source_ranges[lo - 1]
  if native_offset < site.offset + site.length {
    Some(site)
  } else {
    None
  }
}

///|
/// Address range for PC-to-function mapping (sorted by start address)
#derive(Debug)
struct AddressRange {
  sources : Array[@artifact.SourceSite]?
  start : Int64 // Function start address
  end : Int64 // Function end address (start + code_size)
  func_idx : Int32 // Wasm function index
}

///|
/// Shared lazy metadata store for materializing `JITFunction` descriptors and
/// name indices on demand without O(N_funcs) eager map population.
priv struct JITFunctionStore {
  overrides : Map[Int32, JITFunction]
  mut installed : @wasmoon_jit.CompiledImageLease?
  mut nova_callables : @wasmoon_jit.NativeCallableBatch?
  mut readonly_signatures : FixedArray[@types.FuncType]?
  mut legacy_signatures : Array[
    (Array[@types.ValueType], Array[@types.ValueType]),
  ]
  mut function_names : Array[String]
  mut name_resolver : ((Int32) -> String?)?
  mut total_funcs : Int32
  by_name : Map[String, Int32]
  mut by_name_ready : Bool
}

///|
fn JITFunctionStore::new() -> JITFunctionStore {
  {
    overrides: Map([]),
    installed: None,
    nova_callables: None,
    readonly_signatures: None,
    legacy_signatures: [],
    function_names: [],
    name_resolver: None,
    total_funcs: 0,
    by_name: Map([]),
    by_name_ready: false,
  }
}

///|
fn JITFunctionStore::clear(self : JITFunctionStore) -> Unit {
  self.overrides.clear()
  self.installed = None
  self.nova_callables = None
  self.readonly_signatures = None
  self.legacy_signatures = []
  self.function_names = []
  self.name_resolver = None
  self.total_funcs = 0
  self.by_name.clear()
  self.by_name_ready = false
}

///|
fn JITFunctionStore::has_signature(
  self : JITFunctionStore,
  index : Int32,
) -> Bool {
  if self.readonly_signatures is Some(sigs) {
    index >= 0 && index < sigs.length()
  } else {
    index >= 0 && index < self.legacy_signatures.length()
  }
}

///|
fn JITFunctionStore::signature(
  self : JITFunctionStore,
  index : Int32,
) -> (ReadOnlyArray[@types.ValueType], ReadOnlyArray[@types.ValueType]) {
  if self.readonly_signatures is Some(sigs) {
    if index >= 0 && index < sigs.length() {
      let ft = sigs[index]
      return (ft.params, ft.results)
    }
    return ([], [])
  }
  if index >= 0 && index < self.legacy_signatures.length() {
    let (params, results) = self.legacy_signatures[index]
    (ReadOnlyArray::from_array(params), ReadOnlyArray::from_array(results))
  } else {
    ([], [])
  }
}

///|
fn JITFunctionStore::name(self : JITFunctionStore, index : Int32) -> String {
  if self.overrides.get(index) is Some(f) {
    return f.name
  }
  if self.name_resolver is Some(resolve) &&
    resolve(index) is Some(name) &&
    !name.is_empty() {
    return name
  }
  artifact_function_name(index, self.function_names)
}

///|
fn JITFunctionStore::get(
  self : JITFunctionStore,
  func_idx : Int32,
) -> JITFunction? {
  if self.overrides.get(func_idx) is Some(f) {
    return Some(f)
  }
  if self.installed is Some(lease) &&
    lease.function_by_wasm_index(func_idx) is Some(function) {
    let (params, results) = self.signature(func_idx)
    let name = self.name(func_idx)
    let jf = JITFunction(
      func_idx,
      name,
      function.entry_address(),
      function.code_size(),
      params,
      results,
      [],
      lazy_sources=Some(() => function.filtered_sources()),
    )
    self.overrides[func_idx] = jf
    return Some(jf)
  }
  if self.nova_callables is Some(callables) &&
    func_idx >= 0 &&
    func_idx < self.total_funcs &&
    self.has_signature(func_idx) {
    let entry = callables.entry_address(func_idx)
    if entry != 0L {
      let (params, results) = self.signature(func_idx)
      let name = self.name(func_idx)
      let jf = JITFunction(func_idx, name, entry, 0, params, results, [])
      self.overrides[func_idx] = jf
      return Some(jf)
    }
  }
  None
}

///|
fn JITFunctionStore::ensure_by_name(
  self : JITFunctionStore,
) -> Map[String, Int32] {
  if !self.by_name_ready {
    if self.installed is Some(lease) {
      for function in lease.functions_view() {
        let idx = function.function_index()
        self.by_name[self.name(idx)] = idx
      }
    }
    if self.nova_callables is Some(callables) {
      for idx in 0..<self.total_funcs {
        if self.has_signature(idx) && callables.entry_address(idx) != 0L {
          self.by_name[self.name(idx)] = idx
        }
      }
    }
    self.by_name_ready = true
  }
  self.by_name
}

///|
/// Loaded precompiled module with executable functions
struct JITModule {
  mut nova : NovaState?
  func_store : JITFunctionStore
  mut callables : @wasmoon_jit.NativeCallableBatch?
  lazy_callables : Map[Int32, @wasmoon_jit.NativeCallable]
  mut callable_mask : ReadOnlyArray[Bool]?
  mut resource_budget : @runtime.ResourceBudget?
  mut store_bindings : Array[@runtime.StoreJITBinding]
  mut callable_owners : Int32
  mut close_requested : Bool
  mut address_ranges : Array[AddressRange] // Sorted by start address for binary search
  mut cached_code_ranges : FixedArray[Int64]?
  mut context : JITContext?
  mut debug_db : @wasmoon_jit.JITDebugDB?
  mut last_trap_report : @wasmoon_jit.TrapReport?
  mut linked_code : @wasmoon_jit.NativeTrapCode?
  mut trap_code : @wasmoon_jit.NativeTrapCode?
  // Keep generated process-local import trampolines alive.
  mut import_batch : @wasmoon_jit.InstalledTrampoline?
  // Keep the transactionally installed artifact alive.
  mut installed_code : @wasmoon_jit.CompiledImageLease?
  mut store_functions : Array[Int32]
  mut cancellation_safepoints : Bool
}

///|
pub fn JITModule::JITModule() -> JITModule {
  {
    nova: None,
    func_store: JITFunctionStore::new(),
    callables: None,
    lazy_callables: Map([]),
    callable_mask: None,
    resource_budget: None,
    callable_owners: 0,
    store_bindings: [],
    close_requested: false,
    address_ranges: [],
    cached_code_ranges: None,
    context: None,
    debug_db: None,
    last_trap_report: None,
    linked_code: None,
    trap_code: None,
    import_batch: None,
    installed_code: None,
    store_functions: [],
    cancellation_safepoints: false,
  }
}

///|
fn artifact_function_name(
  function_index : Int32,
  function_names : Array[String],
) -> String {
  if function_index >= 0 &&
    function_index < function_names.length() &&
    !function_names[function_index].is_empty() {
    function_names[function_index]
  } else {
    "func_\{function_index}"
  }
}

///|
fn module_install_error(
  cause : @wasmoon_jit.JitInstallError,
) -> JITModuleLoadError {
  match cause {
    CodeQuotaExceeded => CodeQuotaExceeded
    _ => ArtifactInstallationFailed(cause~)
  }
}

///|
fn stage_artifact_imports(
  imports : Array[@artifact.ImportIdentity],
  target : @wasmoon_jit.NativeTarget,
  func_signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])],
  external_imports : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  resource_budget : @runtime.ResourceBudget?,
  readonly_signatures~ : FixedArray[@types.FuncType]? = None,
) -> (Map[String, Int64], @wasmoon_jit.InstalledTrampoline?) raise JITModuleLoadError {
  let targets : Map[String, Int64] = Map([])
  let offsets : Map[String, Int32] = Map([])
  let staging = @wasmoon_jit.TrampolineBatch(
    resource_budget.map(budget => budget.native_quota(CodeBytes)),
  )
  for import_ in imports {
    let name = import_.symbol.name
    let index = import_.function_index
    match external_imports(import_) {
      DirectImportFunction(pointer) if pointer != 0L => targets[name] = pointer
      HostImportFunctionAddr(address) => {
        let (params, results) = match readonly_signatures {
          Some(sigs) =>
            if index >= 0 && index < sigs.length() {
              let ft = sigs[index]
              (ft.params[:].to_owned(), ft.results[:].to_owned())
            } else {
              ([], [])
            }
          None =>
            if index >= 0 && index < func_signatures.length() {
              func_signatures[index]
            } else {
              ([], [])
            }
        }
        let code = @wasmoon_jit.build_hostcall_import_bytes(
          params, results, address, target,
        ) catch {
          error =>
            raise ImportTrampolineCompilationFailed(
              import_idx=index,
              module_name=import_.module_name,
              func_name=import_.function_name,
              message=error.to_string(),
            )
        }
        offsets[name] = staging.append_bytes(code) catch {
          cause => raise module_install_error(cause)
        }
      }
      _ =>
        raise UnsupportedImport(
          import_idx=index,
          module_name=import_.module_name,
          func_name=import_.function_name,
        )
    }
  }
  if offsets.is_empty() {
    return (targets, None)
  }
  let batch = staging.install() catch {
    error => raise module_install_error(error)
  }
  for name, offset in offsets {
    targets[name] = batch.entry_address() + offset.to_int64()
  }
  (targets, Some(batch))
}

///|
/// Load a verified artifact without exposing any partially initialized
/// context, function table, executable mapping, or metadata registration.
pub fn JITModule::load_artifact(
  loaded : @wasmoon_jit.LoadedArtifact,
  func_signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])],
  function_names~ : Array[String] = [],
  name_resolver~ : ((Int32) -> String?)? = None,
  readonly_signatures~ : FixedArray[@types.FuncType]? = None,
  callable_mask~ : ReadOnlyArray[Bool]? = None,
  debug_db~ : @wasmoon_jit.JITDebugDB? = None,
  resource_budget~ : @runtime.ResourceBudget? = None,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache = loaded.entry_trampolines(),
) -> JITModule raise JITModuleLoadError {
  JITModule::load_with_import_resolver(
    loaded,
    func_signatures,
    fn(_) { UnsupportedImportFunction },
    function_names~,
    name_resolver~,
    readonly_signatures~,
    callable_mask~,
    debug_db~,
    resource_budget~,
    entry_cache~,
  )
}

///|
/// Load a verified artifact with typed import resolution.
/// Function bodies and host entries are shared. Imports belong to this instance.
/// Pass the validated start index when this module will run its own start.
pub fn JITModule::load_with_import_resolver(
  loaded : @wasmoon_jit.LoadedArtifact,
  func_signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])],
  resolve_import : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  start~ : Int32? = None,
  function_names~ : Array[String] = [],
  name_resolver~ : ((Int32) -> String?)? = None,
  readonly_signatures~ : FixedArray[@types.FuncType]? = None,
  callable_mask~ : ReadOnlyArray[Bool]? = None,
  debug_db~ : @wasmoon_jit.JITDebugDB? = None,
  resource_budget~ : @runtime.ResourceBudget? = None,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache = loaded.entry_trampolines(),
) -> JITModule raise JITModuleLoadError {
  load_with_import_resolver_using_registrar(
    loaded,
    func_signatures,
    resolve_import,
    function_names,
    debug_db,
    fn(context) { loaded.bind_safepoints(context.ctx) },
    name_resolver~,
    readonly_signatures~,
    callable_mask~,
    start~,
    resource_budget~,
    entry_cache~,
  )
}

///|
fn load_with_import_resolver_using_registrar(
  loaded : @wasmoon_jit.LoadedArtifact,
  func_signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])],
  resolve_import : (@artifact.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution,
  function_names : Array[String],
  debug_db : @wasmoon_jit.JITDebugDB?,
  register_safepoints : (JITContext) -> Bool,
  name_resolver~ : ((Int32) -> String?)? = None,
  readonly_signatures~ : FixedArray[@types.FuncType]? = None,
  callable_mask~ : ReadOnlyArray[Bool]? = None,
  nova~ : (@compiler.NovaCompiler, Int32?)? = None,
  start~ : Int32? = None,
  resource_budget~ : @runtime.ResourceBudget? = None,
  entry_cache~ : @wasmoon_jit.EntryTrampolineCache = loaded.entry_trampolines(),
) -> JITModule raise JITModuleLoadError {
  let artifact = loaded.instance_metadata()
  let sig_len = match readonly_signatures {
    Some(sigs) => sigs.length()
    None => func_signatures.length()
  }
  let total_funcs = artifact.function_count.max(sig_len)
  guard JITContext::try_alloc(
      total_funcs,
      loaded,
      resource_budget~,
      entry_cache~,
    )
    is Some(ctx) else {
    raise ContextAllocationFailed(total_funcs~)
  }
  errdefer ctx.close()
  if !register_safepoints(ctx) {
    raise FunctionMetadataRegistrationFailed(
      func_idx=0,
      message="failed to register GC safepoints",
    )
  }
  let jit_module = JITModule()
  errdefer jit_module.close()
  let (import_targets, batch) = stage_artifact_imports(
    artifact.imports,
    artifact.target,
    func_signatures,
    resolve_import,
    resource_budget,
    readonly_signatures~,
  )
  jit_module.import_batch = batch
  let installed = loaded.acquire_image(
    code_quota=resource_budget.map(budget => budget.native_quota(CodeBytes)),
  ) catch {
    error => raise module_install_error(error)
  }
  errdefer installed.release()
  let func_count = ctx.ctx.func_count()
  let raw_targets = Array::make(func_count, 0L)
  for import_ in artifact.imports {
    let idx = import_.function_index
    if idx >= 0 && idx < func_count {
      raw_targets[idx] = import_targets[import_.symbol.name]
    }
  }
  let installed_funcs = installed.functions_view()
  let mut monotonic = true
  let mut prev_start = -1L
  jit_module.address_ranges = Array::makei(installed_funcs.length(), i => {
    let function = installed_funcs[i]
    let function_index = function.function_index()
    if function_index >= 0 && function_index < func_count {
      raw_targets[function_index] = function.entry_address()
    }
    let range_start = function.code_address()
    if range_start < prev_start {
      monotonic = false
    }
    prev_start = range_start
    {
      sources: None,
      start: range_start,
      end: range_start + function.code_size().to_int64(),
      func_idx: function_index,
    }
  })
  if !monotonic {
    jit_module.address_ranges.sort_by(fn(a, b) { a.start.compare(b.start) })
  }
  let ranges = jit_module.native_code_ranges()
  ctx.ctx.set_code_ranges(ranges)
  if nova is Some((compiler, budget)) {
    let entries = @wasmoon_jit.NativeEntryTable::new(
      artifact.imports.length(),
      total_funcs,
      code_quota=resource_budget.map(b => b.native_quota(CodeBytes)),
    ) catch {
      cause => raise module_install_error(cause)
    }
    jit_module.nova = Some(
      NovaState::new(compiler, entries, budget, resource_budget),
    )
  }
  let callables = ctx.ctx.bind_callables(
    raw_targets,
    entries=jit_module.nova.map(n => n.entries),
    callable_mask~,
    code_quota=resource_budget.map(budget => budget.native_quota(CodeBytes)),
  ) catch {
    cause => raise module_install_error(cause)
  }
  jit_module.callable_mask = callable_mask
  jit_module.resource_budget = resource_budget
  jit_module.func_store.installed = Some(installed)
  jit_module.func_store.readonly_signatures = readonly_signatures
  jit_module.func_store.legacy_signatures = func_signatures
  jit_module.func_store.function_names = function_names
  jit_module.func_store.name_resolver = name_resolver
  jit_module.func_store.total_funcs = func_count
  if nova is Some(_) {
    jit_module.func_store.nova_callables = Some(callables)
  }
  for index in 0..<func_count {
    let entry = callables.entry_address(index)
    if entry != 0L {
      ctx.set_func(index, entry)
    }
  }
  // An imported start has a bound entry but no body in the installed image.
  // Other imports stay with their defining module for owner-based dispatch.
  if nova is None &&
    start is Some(i) &&
    i >= 0 &&
    i < func_count &&
    jit_module.func_store.has_signature(i) &&
    installed.function_by_wasm_index(i) is None {
    let entry = callables.entry_address(i)
    if entry != 0L {
      let (params, results) = jit_module.func_store.signature(i)
      let name = jit_module.func_store.name(i)
      jit_module.func_store.overrides[i] = JITFunction(
        i,
        name,
        entry,
        0,
        params,
        results,
        [],
      )
    }
  }
  jit_module.callables = Some(callables)
  jit_module.context = Some(ctx)
  jit_module.debug_db = debug_db
  let code = callables.register_linked_code(
    ranges,
    import_targets.values().collect(),
  )
  code.set_symbols(ModuleSymbols(jit_module.trap_symbols()))
  jit_module.linked_code = Some(code)
  jit_module.installed_code = Some(installed)
  jit_module.cancellation_safepoints = artifact.cancellation_safepoints
  jit_module
}

///|
/// Close this module. Once the last callable owner is gone, release its
/// executable code, entry pins and budget leases. Shared entries
/// stay mapped while another context or an entry cache holds them.
///
/// The module is terminal after this call. The caller must first finish or
/// cancel every invocation and continuation that can enter its code.
pub fn JITModule::close(self : JITModule) -> Unit {
  self.close_requested = true
  if self.callable_owners == 0 {
    self.release_code()
  } else {
    for binding in self.store_bindings {
      binding.close()
    }
  }
}

///|
/// Attach a successful registration to the Store's binding lifetime.
pub fn JITModule::own_store_registration(
  self : JITModule,
  store : @runtime.Store,
  registration : @runtime.StoreFuncrefRegistration,
) -> Unit {
  let release = self.retain_callable_owner()
  let binding = store.own_jit_binding(registration, fn() {
    self.close_requested = true
    release()
  })
  self.store_bindings.push(binding)
}

///|
/// Retain executable state until the Store containing its references closes.
/// Releasing the capability twice is harmless.
pub fn JITModule::retain_callable_owner(self : JITModule) -> () -> Unit {
  self.callable_owners += 1
  let active = Ref(true)
  fn() {
    if active.val {
      active.val = false
      self.callable_owners -= 1
      if self.callable_owners == 0 && self.close_requested {
        self.release_code()
      }
    }
  }
}

///|
fn JITModule::release_code(self : JITModule) -> Unit {
  self.store_bindings = []
  if self.linked_code is Some(code) {
    code.unregister()
  }
  if self.trap_code is Some(code) {
    code.unregister()
  }
  self.linked_code = None
  self.trap_code = None
  if self.context is Some(context) {
    context.close()
  }
  self.context = None
  if self.callables is Some(callables) {
    callables.release()
  }
  self.callables = None
  for _, callable in self.lazy_callables {
    callable.release()
  }
  self.lazy_callables.clear()
  if self.import_batch is Some(batch) {
    batch.release()
  }
  self.import_batch = None
  if self.installed_code is Some(installed) {
    installed.release()
  }
  self.installed_code = None
  if self.nova is Some(state) {
    state.release()
  }
  self.nova = None
  self.callable_mask = None
  self.resource_budget = None
  self.func_store.clear()
  self.address_ranges.clear()
  self.cached_code_ranges = None
}

///|
/// Get the number of functions in the function table
/// Returns 0 if no context is available
pub fn JITModule::get_func_count(self : JITModule) -> Int32 {
  match self.context {
    Some(context) => context.ctx.func_count()
    None => 0
  }
}

///|
/// Refresh one Store-owned table from the context that borrowed it.
pub fn JITModule::refresh_table_layout(
  self : JITModule,
  table_idx : Int32,
) -> Bool {
  match self.context {
    Some(context) => context.refresh_table_layout(table_idx)
    None => false
  }
}

///|
/// Get a function by index
pub fn JITModule::get_func(self : JITModule, func_idx : Int32) -> JITFunction? {
  self.func_store.get(func_idx)
}

///|
/// Get a function by name
pub fn JITModule::get_func_by_name(
  self : JITModule,
  name : String,
) -> JITFunction? {
  match self.func_store.ensure_by_name().get(name) {
    Some(idx) => self.func_store.get(idx)
    None => None
  }
}

///|
/// Get function pointer by function index (for indirect table initialization)
/// Returns the executable code pointer for the function, or 0 if not found
pub fn JITModule::get_func_ptr(self : JITModule, func_idx : Int32) -> Int64 {
  if self.lazy_callables.get(func_idx) is Some(lazy_callable) {
    return lazy_callable.entry_address()
  }
  if self.callables is Some(callables) {
    let address = callables.entry_address(func_idx)
    if address != 0L {
      return address
    }
    if self.callable_mask is Some(mask) &&
      func_idx >= 0 &&
      func_idx < mask.length() &&
      !mask[func_idx] {
      return 0L
    }
  }
  // Keep transaction-owned mappings reachable while returning their address.
  self.installed_code |> ignore
  match self.func_store.get(func_idx) {
    Some(f) => f.func_ptr
    None =>
      match self.context {
        Some(context) => context.ctx.func_ptr(func_idx)
        None => 0L
      }
  }
}

///|
/// Bind and publish a context-bound callable entry on demand when a host API
/// dynamically materializes a `FuncRef` for an unexported local function.
pub fn JITModule::ensure_callable_ptr(
  self : JITModule,
  func_idx : Int32,
) -> Int64 {
  let existing = self.get_func_ptr(func_idx)
  if existing != 0L {
    return existing
  }
  guard self.context is Some(ctx) &&
    self.installed_code is Some(lease) &&
    lease.function_by_wasm_index(func_idx) is Some(function) else {
    return 0L
  }
  let bound = ctx.ctx.bind_callable(
    function.entry_address(),
    code_quota=self.resource_budget.map(budget => budget.native_quota(CodeBytes)),
  ) catch {
    _ => return 0L
  }
  let entry = bound.entry_address()
  if entry == 0L {
    bound.release()
    return 0L
  }
  self.lazy_callables[func_idx] = bound
  ctx.set_func(func_idx, entry)
  entry
}

///|
/// Find the compiled wasm function that contains `pc` (best-effort), returning:
/// (func_idx, function, native_offset_in_function_bytes). The displacement is
/// never an original input-module byte offset.
/// Uses binary search on sorted address_ranges for O(log n) lookup.
pub fn JITModule::find_func_by_pc(
  self : JITModule,
  pc : Int64,
) -> (Int32, JITFunction, Int32)? {
  find_code_function(self.address_ranges, self.func_store, pc)
}

///|
fn find_code_function(
  ranges : Array[AddressRange],
  functions : JITFunctionStore,
  pc : Int64,
) -> (Int32, JITFunction, Int32)? {
  if pc == 0L || ranges.is_empty() {
    return None
  }
  // Binary search: find the last range where start <= pc
  let mut lo = 0
  let mut hi = ranges.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    if ranges[mid].start <= pc {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  // lo-1 is the last index where start <= pc
  if lo == 0 {
    return None
  }
  let range = ranges[lo - 1]
  if pc < range.end {
    let offset = (pc - range.start).to_int()
    match functions.get(range.func_idx) {
      Some(f) => {
        let version = if range.sources is Some(sources) {
          { ..f, source_ranges: sources, lazy_sources: None, }
        } else {
          f
        }
        Some((range.func_idx, version, offset))
      }
      None => None
    }
  } else {
    None // PC is not within any known function range
  }
}

///|
/// Get function pointer by name
/// Returns the executable code pointer for the function, or 0 if not found
pub fn JITModule::get_func_ptr_by_name(
  self : JITModule,
  name : String,
) -> Int64 {
  match self.func_store.ensure_by_name().get(name) {
    Some(index) => self.get_func_ptr(index)
    None => 0L
  }
}

///|
/// Export all function pointers as a map from name to function pointer
/// Used for cross-module imports
pub fn JITModule::export_functions(self : JITModule) -> Map[String, Int64] {
  let exports : Map[String, Int64] = Map([])
  for name, idx in self.func_store.ensure_by_name() {
    let ptr = self.get_func_ptr(idx)
    if ptr != 0L {
      exports.set(name, ptr)
    }
  }
  exports
}

///|
/// Returns the last structured trap report from `call_with_context`.
/// Returns `None` if no trap has been observed on this module.
pub fn JITModule::get_last_trap_report(
  self : JITModule,
) -> @wasmoon_jit.TrapReport? {
  self.last_trap_report
}

///|
/// Call a function using the JIT context (for functions that need to call other functions)
/// Returns Array[Int64] where each element corresponds to a return value:
/// - For I32/I64: the value is directly in Int64
/// - For F32/F64: the value is the bits of a f64 (Double) reinterpreted as Int64
///   (JIT internally promotes f32 to f64)
pub fn JITModule::call_with_context(
  self : JITModule,
  func : JITFunction,
  args : Array[Int64],
  capture_exceptions~ : Bool = false,
) -> Array[Int64] raise JITTrap {
  match self.context {
    Some(ctx) => {
      self.last_trap_report = None
      if self.nova is Some(state) {
        state.standalone_error = None
      }
      // Calculate number of result slots (V128 needs 2 slots, others need 1)
      let mut num_result_slots = 0
      for result_type in func.result_types {
        if result_type is V128 {
          num_result_slots = num_result_slots + 2
        } else {
          num_result_slots = num_result_slots + 1
        }
      }
      let results : Array[Int64] = Array::make(num_result_slots, 0L)
      let mut call_error : JITTrap? = None
      let frame_roots = @wasmoon_jit.collect_gc_root_args(
        args,
        func.param_types,
      )
      self.begin_call_gc(func.func_idx, frame_roots)
      ctx.call_multi_return(
        func.func_ptr,
        args,
        func.param_types,
        results,
        func.result_types,
        capture_exceptions~,
      ) catch {
        e => call_error = Some(e)
      }
      self.gc_end_frame()
      self.gc_use_func_safepoints(-1)
      self.gc_set_root_scratch([]) |> ignore
      if call_error is Some(error) {
        self.raise_call_error(error)
      }
      results
    }
    None => [] // No context, cannot call
  }
}

///|
/// Result of advancing a stackful native JIT call.
pub(all) enum JITContinuationOutcome {
  JITReturned(Array[Int64])
  JITSuspended(@wasmoon_jit.NativeSuspensionReason, JITCallContinuation)
}

///|
/// One stackful native JIT call parked at an imported hostcall.
///
/// The continuation retains its installed code, argument/result buffer, trap
/// activation, and GC metadata until it returns or is cancelled.
struct JITCallContinuation {
  jit_module : JITModule
  func : JITFunction
  call : JITContextContinuation
  entry_roots : Array[Int64]
  first_entry : Array[Bool]
  gc_frame_active : Array[Bool]
  active : Array[Bool]
}

///|
priv enum JITContinuationFrameDisposition {
  // The native activation restored the frame to the JIT context.
  AttachedFrame
  // Cancelling a parked activation released its detached frame chain.
  DetachedFrameReleased
}

///|
fn JITCallContinuation::finish(
  self : JITCallContinuation,
  frame_disposition : JITContinuationFrameDisposition,
) -> Unit {
  self.active[0] = false
  if self.gc_frame_active[0] {
    self.gc_frame_active[0] = false
    if frame_disposition is AttachedFrame {
      self.jit_module.gc_end_frame()
    }
  }
  self.jit_module.gc_use_func_safepoints(-1)
  self.jit_module.gc_set_root_scratch([]) |> ignore
}

///|
fn JITModule::raise_call_error(
  self : JITModule,
  error : JITTrap,
) -> Unit raise JITTrap {
  match error {
    JITUncaughtException(exception) => raise JITUncaughtException(exception)
    JITTrap(BackendFailure, _) if self.nova is Some(state) &&
      state.standalone_error is Some(cause) => {
      state.standalone_error = None
      match cause {
        ResourceLimitExceeded(kind) => raise JITResourceLimit(kind)
        _ => raise JITTrap(BackendFailure, cause.to_string())
      }
    }
    JITTrap(kind, msg) => {
      let report = self.build_trap_report(kind, msg)
      self.last_trap_report = Some(report)
      raise JITTrap(kind, @wasmoon_jit.format_trap_report_message(report))
    }
    JITNativeFiberFailure(message) => raise JITNativeFiberFailure(message)
    JITExit(code) => raise JITExit(code)
    JITResourceLimit(kind) => raise JITResourceLimit(kind)
    JITCancelled => raise JITCancelled
  }
}

///|
fn JITCallContinuation::advance(
  self : JITCallContinuation,
  retry_hostcall : Bool,
) -> JITContinuationOutcome raise JITTrap {
  if !self.active[0] {
    raise JITTrap(BackendFailure, "native JIT continuation is no longer active")
  }
  if self.first_entry[0] {
    self.jit_module.begin_call_gc(self.func.func_idx, self.entry_roots)
    self.gc_frame_active[0] = true
    self.first_entry[0] = false
  }
  let mut call_error : JITTrap? = None
  if self.jit_module.nova is Some(state) {
    state.standalone_error = None
  }
  let event = self.call.advance(retry_hostcall) catch {
    error => {
      call_error = Some(error)
      Suspended(HostCall)
    }
  }
  self.jit_module.gc_use_func_safepoints(-1)
  self.jit_module.gc_set_root_scratch([]) |> ignore
  if self.jit_module.context is None {
    match (call_error, event) {
      (Some(_), _) | (None, Returned(_)) => self.finish(AttachedFrame)
      (None, Suspended(_)) => {
        self.call.cancel()
        self.finish(DetachedFrameReleased)
      }
    }
    raise JITTrap(
      BackendFailure,
      "native JIT context disappeared while suspended",
    )
  }
  if call_error is Some(error) {
    self.finish(AttachedFrame)
    self.jit_module.raise_call_error(error)
  }
  match event {
    Suspended(reason) => JITSuspended(reason, self)
    Returned(results) => {
      self.finish(AttachedFrame)
      JITReturned(results)
    }
  }
}

///|
/// Enter a native JIT function on a resumable fiber.
pub fn JITModule::start_continuation_call(
  self : JITModule,
  func : JITFunction,
  args : Array[Int64],
  capture_exceptions~ : Bool = false,
) -> JITContinuationOutcome raise JITTrap {
  guard self.context is Some(ctx) else { return JITReturned([]) }
  self.last_trap_report = None
  let call = ctx.start_continuation(
    func.func_ptr,
    args,
    func.param_types,
    func.result_types,
    capture_exceptions~,
  )
  let continuation : JITCallContinuation = {
    jit_module: self,
    func,
    call,
    entry_roots: @wasmoon_jit.collect_gc_root_args(args, func.param_types),
    first_entry: [true],
    gc_frame_active: [false],
    active: [true],
  }
  continuation.advance(false)
}

///|
/// Resume after the component scheduler has made the suspended host operation
/// runnable. Only that hostcall is retried; the guest frame itself is retained.
pub fn JITCallContinuation::continue_execution(
  self : JITCallContinuation,
) -> JITContinuationOutcome raise JITTrap {
  self.advance(true)
}

///|
/// Release a parked native JIT call without resuming it.
pub fn JITCallContinuation::cancel(
  self : JITCallContinuation,
) -> Unit raise JITTrap {
  if !self.active[0] {
    return
  }
  self.call.cancel()
  self.finish(DetachedFrameReleased)
}

///|
/// Structured result for a cooperative JIT invocation.
#derive(Debug)
pub(all) enum JITCallResult {
  Completed(Array[Int64])
  Cancelled
  Failed(JITTrap)
  UnsupportedCancellation
  TimedOut
  InvalidTimeout
}

///|
/// Invoke JIT code with an invocation-local cooperative cancellation callback.
/// Instrumented code polls at Wasm function entries and loop headers. Blocking
/// host functions are not interrupted while they run.
pub fn JITModule::call_with_context_controlled(
  self : JITModule,
  func : JITFunction,
  args : Array[Int64],
  cancel~ : (() -> Bool)? = None,
  timeout_ms~ : Int32? = None,
) -> JITCallResult {
  guard @control.InvocationControl::new(timeout_ms, cancel) is Some(control) else {
    return InvalidTimeout
  }
  let controlled = cancel is Some(_) || timeout_ms is Some(_)
  if controlled && !self.cancellation_safepoints {
    return UnsupportedCancellation
  }
  if control.poll() {
    return if control.expired() { TimedOut } else { Cancelled }
  }
  match self.context {
    None => Completed([])
    Some(ctx) => {
      if controlled {
        ctx.set_cancellation_callback(() => control.poll())
      }
      defer (if controlled { ctx.clear_cancellation_callback() })
      try self.call_with_context(func, args) catch {
        JITCancelled => if control.expired() { TimedOut } else { Cancelled }
        error => Failed(error)
      } noraise {
        values => if control.expired() { TimedOut } else { Completed(values) }
      }
    }
  }
}

///|
priv struct TrapCodeOwner {
  functions : JITFunctionStore
  ranges : Array[AddressRange]
  debug_db : @wasmoon_jit.JITDebugDB?
}

///|
fn JITModule::trap_symbols(self : JITModule) -> TrapCodeOwner {
  {
    functions: self.func_store,
    ranges: self.address_ranges,
    debug_db: self.debug_db,
  }
}

///|
priv extenum @wasmoon_jit.TrapSymbols += {
  ModuleSymbols(TrapCodeOwner)
}

///|
fn find_trap_symbols(
  code : @wasmoon_jit.NativeTrapCode,
  pc : Int64,
) -> TrapCodeOwner? {
  match code.find_symbols(pc) {
    Some(ModuleSymbols(owner)) => Some(owner)
    _ => None
  }
}

///|
fn JITModule::trap_code_owner(
  self : JITModule,
  pc : Int64,
) -> (TrapCodeOwner, Int32, JITFunction, Int32)? {
  if self.find_func_by_pc(pc) is Some((index, f, offset)) {
    return Some((self.trap_symbols(), index, f, offset))
  }
  for registration in [self.trap_code, self.linked_code] {
    if registration is Some(code) &&
      find_trap_symbols(code, pc) is Some(owner) &&
      find_code_function(owner.ranges, owner.functions, pc)
      is Some((index, f, offset)) {
      return Some((owner, index, f, offset))
    }
  }
  None
}

///|
fn JITModule::build_trap_report(
  self : JITModule,
  kind : @wasmoon_jit.JITTrapKind,
  msg : String,
) -> @wasmoon_jit.TrapReport {
  let details = @wasmoon_jit.get_last_trap_details()
  let mut wasm_func_idx : Int32? = None
  let mut wasm_func_name : String? = None
  let mut wasm_offset : Int64? = None
  let mut native_offset : Int64? = None
  let mut inline_frame : @wasmoon_jit.WasmTrapFrame? = None
  let wasm_frames : Array[@wasmoon_jit.WasmTrapFrame] = []
  let signal_name = if details.signal != 0 {
    @wasmoon_jit.format_signal_name(details.signal)
  } else {
    ""
  }

  fn add_unique_frame(
    frames : Array[@wasmoon_jit.WasmTrapFrame],
    frame : @wasmoon_jit.WasmTrapFrame,
  ) -> Unit {
    for existing in frames {
      if existing.func_idx == frame.func_idx &&
        existing.pc == frame.pc &&
        existing.wasm_offset == frame.wasm_offset {
        return
      }
    }
    frames.push(frame)
  }

  fn add_inline_frames(
    owner : TrapCodeOwner,
    site : @artifact.SourceSite,
    pc : Int64,
  ) -> Unit {
    let mut frame = site.source.inline_origin
    while frame is Some(origin) {
      wasm_frames.push({
        pc,
        func_idx: origin.function_index,
        func_name: owner.functions
        .get(origin.function_index)
        .map(f => f.name)
        .unwrap_or("func_\{origin.function_index}"),
        wasm_offset: origin.byte_offset,
        native_offset: None,
      })
      frame = origin.caller
    }
  }
  let mut fault_owner = self.trap_symbols()
  match self.trap_code_owner(details.pc) {
    Some((owner, func_idx, f, offset)) => {
      fault_owner = owner
      wasm_func_idx = Some(func_idx)
      wasm_func_name = Some(f.name)
      let site = f.source_site(offset)
      wasm_offset = site.bind(s => s.source.byte_offset)
      native_offset = Some(offset.to_int64())
      if site is Some(site) {
        add_inline_frames(owner, site, details.pc)
        inline_frame = wasm_frames.get(0)
      }
      add_unique_frame(wasm_frames, {
        pc: details.pc,
        func_idx,
        func_name: f.name,
        wasm_offset,
        native_offset,
      })
    }
    None =>
      if details.func_idx >= 0 {
        wasm_func_idx = Some(details.func_idx)
        let name = match self.func_store.get(details.func_idx) {
          Some(f) => f.name
          None => "func_\{details.func_idx}"
        }
        wasm_func_name = Some(name)
        wasm_offset = None
        if details.pc != 0L {
          add_unique_frame(wasm_frames, {
            pc: details.pc,
            func_idx: details.func_idx,
            func_name: name,
            wasm_offset: None,
            native_offset: None,
          })
        }
      }
  }

  let mut physical_caller = None
  let captured = @wasmoon_jit.get_last_trap_pcs()
  for i in 1..<captured.length() {
    // A return PC may equal a range's end. The preceding byte belongs to the
    // call instruction on both supported targets. Preserve recursive repeats.
    let pc = captured[i] - 1L
    if self.trap_code_owner(pc) is Some((owner, func_idx, function_, offset)) {
      if physical_caller is None {
        physical_caller = Some((owner, func_idx, pc))
      }
      if function_.source_site(offset) is Some(site) {
        add_inline_frames(owner, site, pc)
      }
      wasm_frames.push({
        pc,
        func_idx,
        func_name: function_.name,
        wasm_offset: function_.wasm_offset(offset),
        native_offset: Some(offset.to_int64()),
      })
    }
  }

  let mut dump : @wasmoon_jit.TrapDump? = None
  if wasm_func_idx is Some(func_idx) &&
    fault_owner.debug_db is Some(db) &&
    db.get(func_idx) is Some(dbg) {
    let name = match fault_owner.functions.get(func_idx) {
      Some(f) => f.name
      None => "func\{func_idx}"
    }
    let path = "jit-trap-\{func_idx}-\{@wasmoon_jit.sanitize_debug_filename(name)}.log"
    let registers = details.registers
      .map(pair => "\{pair.0}: \{@wasmoon_jit.format_u64_hex(pair.1)}")
      .join("\n")
    let content =
      $|func_idx: \{func_idx}
      $|name: \{name}
      $|signal: \{details.signal}
      $|pc: \{@wasmoon_jit.format_u64_hex(details.pc)}
      $|link_register: \{@wasmoon_jit.format_u64_hex(details.link_register)}
      $|frame_return_address: \{@wasmoon_jit.format_u64_hex(details.frame_return_address)}
      $|fault_addr: \{@wasmoon_jit.format_u64_hex(details.fault_addr)}
      $|trap_immediate: \{details.trap_immediate}
      #|
      $|\{registers}
      #|
      #|== MilkIR ==
      $|\{dbg.ir}
      #|
      #|== Target VCode ==
      $|\{dbg.target_vcode}
      #|
      #|== Allocated Target VCode ==
      $|\{dbg.allocated_vcode}
      #|
      #|== Machine Code ==
      $|\{dbg.machine_code}
      #|
    let content = match physical_caller {
      Some((owner, caller_idx, caller_pc)) =>
        match owner.debug_db.bind(db => db.get(caller_idx)) {
          Some(cdbg) => {
            let caller_name = match owner.functions.get(caller_idx) {
              Some(f) => f.name
              None => "func_\{caller_idx}"
            }
            content +
            (
              #|
              #|== Caller ==
              $|caller_func_idx: \{caller_idx}
              $|caller_name: \{caller_name}
              $|caller_pc: \{@wasmoon_jit.format_u64_hex(caller_pc)}
              #|
              #|== Caller MilkIR ==
              $|\{cdbg.ir}
              #|
              #|== Caller Target VCode ==
              $|\{cdbg.target_vcode}
              #|
              #|== Caller Allocated Target VCode ==
              $|\{cdbg.allocated_vcode}
              #|
              #|== Caller Machine Code ==
              $|\{cdbg.machine_code}
              #|
            )
          }
          None => content
        }
      None => content
    }
    dump = Some({ filename: path, contents: content, })
  }

  // Dumps use physical code ownership. The public report starts at the
  // logical trapping instruction, including an inlined leaf when present.
  if inline_frame is Some(top) {
    wasm_func_idx = Some(top.func_idx)
    wasm_func_name = Some(top.func_name)
    wasm_offset = top.wasm_offset
    native_offset = top.native_offset
  }
  {
    trap_kind: kind,
    message: msg,
    signal: details.signal,
    signal_name,
    pc: details.pc,
    link_register: details.link_register,
    fp: details.fp,
    frame_return_address: details.frame_return_address,
    fault_addr: details.fault_addr,
    trap_immediate: details.trap_immediate,
    wasm_func_idx,
    wasm_func_name,
    wasm_offset,
    native_offset,
    wasm_frames,
    host_frames: [],
    dump,
  }
}

///|
/// Set memory0 for the JIT context
pub fn JITModule::set_memory(
  self : JITModule,
  mem0_ptr : @wasmoon_jit.MemoryDescriptor,
) -> Unit {
  if self.context is Some(ctx) {
    ctx.set_memory(mem0_ptr)
  }
}

///|
/// Get current memory base pointer for memidx
pub fn JITModule::get_memory_ptr(self : JITModule, memidx : Int32) -> Int64 {
  match self.context {
    Some(ctx) => ctx.get_memory_ptr(memidx)
    None => 0L
  }
}

///|
/// Get current memory size in bytes for memidx
pub fn JITModule::get_memory_size(self : JITModule, memidx : Int32) -> Int64 {
  match self.context {
    Some(ctx) => ctx.get_memory_size(memidx)
    None => 0L
  }
}

///|
/// Install a private table of borrowed runtime global-cell addresses.
pub fn JITModule::bind_globals(
  self : JITModule,
  globals : FixedArray[Int64],
  owners~ : Array[FixedArray[Int64]] = [],
) -> Int64 {
  match self.context {
    Some(ctx) => ctx.ctx.bind_globals(globals, owners~)
    None => 0L
  }
}

///|
/// Set GC heap in the JIT context for inline allocation
/// This enables fast-path bump-pointer allocation in JIT-compiled code
pub fn JITModule::set_gc_heap(
  self : JITModule,
  heap_ptr : @wasmoon_jit.GCHeapHandle,
) -> Unit {
  if self.context is Some(context) {
    context.ctx.set_gc_heap_ptr(heap_ptr)
  }
}

///|
/// Push a GC frame node in current JIT context.
pub fn JITModule::gc_begin_frame(
  self : JITModule,
  frame_id : Int64,
) -> Unit raise JITTrap {
  guard self.context is Some(context) else {
    raise JITTrap(BackendFailure, "missing JIT context")
  }
  context.ctx.gc_begin_frame(frame_id) catch {
    _ => raise JITTrap(OutOfMemory, "out of memory")
  }
}

///|
fn JITModule::begin_call_gc(
  self : JITModule,
  function : Int32,
  roots : Array[Int64],
) -> Unit raise JITTrap {
  guard self.gc_set_root_scratch(roots) else {
    raise JITTrap(OutOfMemory, "out of memory")
  }
  errdefer {
    self.gc_use_func_safepoints(-1)
    self.gc_set_root_scratch([]) |> ignore
  }
  self.gc_use_func_safepoints(function)
  self.gc_begin_frame(function.to_int64())
}

///|
/// Pop a GC frame node in current JIT context.
pub fn JITModule::gc_end_frame(self : JITModule) -> Unit {
  if self.context is Some(context) {
    context.ctx.gc_end_frame()
  }
}

///|
/// Set context-local scratch roots for allocation retry collections.
pub fn JITModule::gc_set_root_scratch(
  self : JITModule,
  roots : Array[Int64],
) -> Bool {
  match self.context {
    Some(context) => context.ctx.gc_set_root_scratch(roots)
    None => false
  }
}

///|
/// Set safepoint metadata table pointer for current context.
pub fn JITModule::gc_set_safepoint_table(
  self : JITModule,
  table_ptr : Int64,
) -> Unit {
  if self.context is Some(context) {
    context.ctx.gc_set_safepoint_table(table_ptr)
  }
}

///|
/// Select currently active function safepoint table (`func_idx < 0` clears).
pub fn JITModule::gc_use_func_safepoints(
  self : JITModule,
  func_idx : Int32,
) -> Unit {
  if self.context is Some(context) {
    context.ctx.gc_use_func_safepoints(func_idx)
  }
}

///|
pub fn JITModule::throw_exception_tag(
  self : JITModule,
  tag_addr : Int32,
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(context) else {
    raise InvalidBinding("missing JIT context")
  }
  context.ctx.throw_exception_tag(tag_addr)
}

///|
pub fn JITModule::throw_exception_values(
  self : JITModule,
  tag_addr : Int32,
  values : Array[Int64],
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(context) else {
    raise InvalidBinding("missing JIT context")
  }
  context.ctx.throw_exception_values(tag_addr, values)
}

///|
pub fn JITModule::throw_store_exception_values(
  self : JITModule,
  tag_addr : Int32,
  values : Array[Int64],
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(context) else {
    raise InvalidBinding("missing JIT context")
  }
  context.ctx.throw_store_exception_values(tag_addr, values)
}

///|
pub fn JITModule::setup_reference_metadata(
  self : JITModule,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
) -> Unit raise @wasmoon_jit.GCSetupError {
  guard self.context is Some(context) else { raise MissingJITContext }
  context.ctx.setup_reference_metadata(
    types, canonical_indices, func_type_indices,
  )
}

///|
pub fn JITModule::setup_gc(
  self : JITModule,
  heap : @wasmoon_jit.CHeap,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
) -> Unit raise @wasmoon_jit.GCSetupError {
  guard self.context is Some(context) else { raise MissingJITContext }
  context.ctx.setup_gc(heap, types, canonical_indices, func_type_indices)
}

///|
pub fn JITModule::setup_gc_with_func_table(
  self : JITModule,
  heap : @wasmoon_jit.CHeap,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
  func_table_ptr : Int64,
  num_funcs : Int32,
) -> Unit raise @wasmoon_jit.GCSetupError {
  guard self.context is Some(context) else { raise MissingJITContext }
  context.ctx.setup_gc_with_func_table(
    heap, types, canonical_indices, func_type_indices, func_table_ptr, num_funcs,
  )
}

///|
/// Prepare immutable metadata after this module's function addresses are installed.
pub fn JITModule::prepare_gc_environment(
  self : JITModule,
  types : ArrayView[@types.SubType],
  canonical_indices : ArrayView[Int32],
  func_type_indices : ArrayView[Int32],
) -> @wasmoon_jit.PreparedGCEnvironment raise @wasmoon_jit.GCSetupError {
  guard self.context is Some(context) else { raise MissingJITContext }
  context.ctx.prepare_gc_environment(
    types, canonical_indices, func_type_indices,
  )
}

///|
/// Rebind a prepared environment while retaining live-module/context checks.
pub fn JITModule::setup_gc_environment(
  self : JITModule,
  heap : @wasmoon_jit.CHeap,
  environment : @wasmoon_jit.PreparedGCEnvironment,
) -> Unit raise @wasmoon_jit.GCSetupError {
  guard self.context is Some(context) else { raise MissingJITContext }
  context.ctx.setup_gc_environment(heap, environment)
}

///|
pub fn JITModule::teardown_gc(self : JITModule) -> Unit {
  if self.context is Some(context) {
    context.ctx.teardown_gc()
  }
}

///|
pub fn JITModule::gc_environment_is_clear(self : JITModule) -> Bool {
  match self.context {
    Some(context) => context.ctx.gc_environment_is_clear()
    None => true
  }
}

///|
/// Allocate guarded memory with mmap for bounds check elimination
/// Memory is allocated with guard pages (PROT_NONE) after the accessible region
/// Access to guard pages triggers SIGSEGV which is caught and converted to a trap
/// This enables eliminating explicit bounds checks in JIT-compiled code
///
/// Parameters:
///   initial_pages: Initial memory size in WASM pages (64KB each)
///   max_pages: Maximum memory size in WASM pages (None = default 4GB reservation)
///
/// Returns: memory pointer on success, 0 on failure
pub fn JITModule::alloc_guarded_memory(
  self : JITModule,
  initial_pages : Int32,
  max_pages : Int32?,
) -> @wasmoon_jit.MemoryDescriptor {
  match self.context {
    Some(ctx) => ctx.alloc_guarded_memory(initial_pages, max_pages)
    None => @wasmoon_jit.MemoryDescriptor::null()
  }
}

///|
/// Set multiple memories for the JIT context (multi-memory support)
pub fn JITModule::set_memory_pointers(
  self : JITModule,
  memories : Array[@wasmoon_jit.MemoryInfo],
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(ctx) else {
    raise InvalidBinding("missing JIT context")
  }
  ctx.set_memory_pointers(memories)
}

///|
/// Configure the guarded native-fiber stack used by JIT calls.
/// This records the size used by later invocations; allocation is deferred
/// until a native continuation starts. JIT-compiled Wasm code runs on a
/// separate stack,
/// providing controlled stack overflow behavior:
/// - Stack overflows hit a guard page and trigger "call stack exhausted" trap
/// - Host stack is protected from runaway WASM recursion
/// - Cross-platform consistent behavior
///
/// Parameters:
///   stack_size: Size of the stack in bytes (default: 1MB = 1048576)
///
/// Returns: true when the configuration was accepted.
pub fn JITModule::configure_native_fiber_stack_size(
  self : JITModule,
  stack_size : Int64,
) -> Bool {
  match self.context {
    Some(ctx) => ctx.configure_native_fiber_stack_size(stack_size)
    None => false
  }
}

///|
/// Check if a native-fiber stack size has been configured.
pub fn JITModule::has_configured_native_fiber_stack_size(
  self : JITModule,
) -> Bool {
  match self.context {
    Some(ctx) => ctx.has_configured_native_fiber_stack_size()
    None => false
  }
}

///|
/// Set the hostcall callback used for JIT -> host bridging.
pub fn JITModule::set_hostcall_frame_callback(
  self : JITModule,
  callback : (@wasmoon_jit.HostcallFrame) -> @wasmoon_jit.NativeHostcallOutcome,
  on_nova_error~ : (@runtime.RuntimeError) -> Bool = _ => false,
) -> Unit {
  if self.context is Some(context) {
    if self.nova is Some(state) {
      context.ctx.set_hostcall_frame_callback(frame => {
        if frame.function == @wasmoon_jit.NOVA_RESOLVE {
          self.resolve_entry(state, frame.argument(0).to_int(), on_nova_error)
        } else {
          callback(frame)
        }
      })
    } else {
      context.ctx.set_hostcall_frame_callback(callback)
    }
  }
}

///|
pub fn JITModule::clear_hostcall_callback(self : JITModule) -> Unit {
  if self.nova is Some(_) {
    self.set_hostcall_frame_callback(_ => HostcallTrap(3))
  } else if self.context is Some(ctx) {
    ctx.clear_hostcall_callback()
  }
}

///|
/// Initialize indirect table for call_indirect.
/// table_size: number of table elements
/// elem_init: array of (table_idx, func_idx, type_idx) triples
pub fn JITModule::init_indirect_table(
  self : JITModule,
  table_size : Int32,
  elem_init : Array[(Int32, Int32, Int32)],
) -> Unit {
  if self.context is Some(ctx) && ctx.alloc_indirect_table(table_size) {
    for (table_idx, func_idx, type_idx) in elem_init {
      ctx.set_indirect(table_idx, func_idx, type_idx)
    }
  }
}

// ============ Segment Setup/Teardown ============
// For memory.init, data.drop, table.init, elem.drop instructions

///|
/// Initialize per-context segment state for bulk memory/table and GC segment ops.
/// This persists with the JIT context until it is freed (wasmtime-style).
///
/// - data_dropped/elem_dropped: optional initial dropped flags (default false).
/// - elem_segments: each segment is a flattened Int64 array of pairs:
///     [val0, ty0, val1, ty1, ...] (len must be even).
pub fn JITModule::setup_segments(
  self : JITModule,
  datas : Array[@types.Data],
  elem_segments : Array[Array[Int64]],
  data_dropped~ : Array[Bool] = [],
  elem_dropped~ : Array[Bool] = [],
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(ctx) else {
    raise InvalidBinding("missing JIT context")
  }
  ctx.ctx.setup_segments(datas, elem_segments, data_dropped~, elem_dropped~)
}

///|
/// Clear per-context segment state (frees owned segment buffers).
pub fn JITModule::clear_segments(self : JITModule) -> Unit {
  if self.context is Some(ctx) {
    ctx.ctx.clear_segments()
  }
}

///|
/// Initialize shared tables from Store (for multi-table support with table imports/exports).
/// jit_tables: Array of JITTable from Store (one per runtime table)
/// elem_init: Array of (table_idx, elem_idx, func_idx?, type_hash) tuples
pub fn JITModule::init_shared_tables(
  self : JITModule,
  jit_tables : Array[@wasmoon_jit.JITTable?],
  elem_init : Array[(Int32, Int32, Int32?, Int32)],
) -> Unit raise @wasmoon_jit.NativeSetupError {
  guard self.context is Some(ctx) else {
    raise InvalidBinding("missing JIT context")
  }
  // Validate all Store identities before publishing any initializer.
  let writes : Array[(@wasmoon_jit.JITTable, Int32, Int64, Int32)] = []
  for (table_idx, elem_idx, func_idx, type_hash) in elem_init {
    if table_idx < 0 || table_idx >= jit_tables.length() {
      continue
    }
    guard jit_tables[table_idx] is Some(table) else { continue }
    let value = match func_idx {
      None => @wasm_milkir.NULL_REF
      Some(index) =>
        if table.raw_ptr().uses_store_references() {
          guard index >= 0 &&
            index < self.store_functions.length() &&
            self.store_functions[index] >= 0 else {
            raise InvalidBinding("missing Store function identity")
          }
          @wasmoon_jit.encode_store_funcref(self.store_functions[index])
        } else {
          let pointer = self.get_func_ptr(index)
          if pointer == 0L {
            @wasmoon_jit.encode_funcref_idx(index)
          } else {
            @wasmoon_jit.tag_funcref_ptr(pointer)
          }
        }
    }
    writes.push((table, elem_idx, value, type_hash))
  }
  ctx.set_table_pointers(jit_tables)
  for (table, index, value, type_hash) in writes {
    table.set(index, value, type_hash)
  }
}

///|
/// Register DWARF debug info with the debugger (LLDB/GDB)
/// This enables stack traces to show WebAssembly function names
/// Retain the returned owner while debug metadata is needed.
/// Dropping its last reference unregisters it; destroy() closes it early.
/// verbose: if true, print debug info to stderr
pub fn JITModule::register_dwarf(
  self : JITModule,
  verbose~ : Bool = false,
) -> @wasmoon_jit.DWARFBuilder raise @wasmoon_jit.NativeSetupError {
  let dwarf = @wasmoon_jit.DWARFBuilder()
  for range in self.address_ranges {
    if self.func_store.get(range.func_idx) is Some(func) {
      dwarf.add_function(func.name, range.start, func.code_size, range.func_idx)
    }
  }
  if !self.address_ranges.is_empty() && !dwarf.register(verbose~) {
    raise DebugRegistrationFailed
  }
  dwarf
}

///|
pub fn JITModule::set_callable_types(
  self : JITModule,
  local_types : Array[Int32],
  parents : Array[Int32],
  entries : Array[(Int64, Int32)],
  tags : Array[Int32],
) -> Unit {
  if self.context is Some(context) {
    if self.trap_code is Some(code) {
      code.unregister()
    }
    self.trap_code = None
    context.ctx.set_callable_types(local_types, parents, entries, tags)
  }
}

///|
fn JITModule::native_code_ranges(self : JITModule) -> FixedArray[Int64] {
  if self.cached_code_ranges is Some(ranges) {
    return ranges
  }
  // Body ranges are already sorted. Merge the one import batch directly
  // into the flat native representation on each lazy publication.
  let code = self.address_ranges
  let extra = if self.import_batch is Some(_) { 2 } else { 0 }
  let ranges = FixedArray::make(code.length() * 2 + extra, 0L)
  let mut split = code.length()
  if self.import_batch is Some(batch) {
    let start = batch.entry_address()
    split = match code.binary_search_by(r => r.start.compare(start)) {
      Ok(i) | Err(i) => i
    }
    ranges[2 * split] = start
    ranges[2 * split + 1] = start + batch.code_size().to_int64()
  }
  for i, range in code {
    let at = 2 * (if i < split { i } else { i + 1 })
    ranges[at] = range.start
    ranges[at + 1] = range.end
  }
  self.cached_code_ranges = Some(ranges)
  ranges
}

///|
pub fn JITModule::bind_callable_registry(
  self : JITModule,
  registry : @wasmoon_jit.NativeCallableRegistry,
  local_types : Array[Int32],
  tags : Array[Int32],
  functions~ : Array[Int32] = [],
) -> Unit {
  self.store_functions = functions.copy()
  if self.context is Some(context) {
    context.ctx.bind_callable_registry(registry, local_types, tags, functions~)
    let ranges = self.native_code_ranges()
    let code = context.ctx.register_trap_code(registry, ranges)
    code.set_symbols(ModuleSymbols(self.trap_symbols()))
    if self.trap_code is Some(previous) {
      previous.unregister()
    }
    self.trap_code = Some(code)
  }
}

///|
pub fn JITModule::has_callable_metadata(self : JITModule) -> Bool {
  match self.context {
    Some(context) => context.ctx.has_callable_metadata()
    None => false
  }
}

///|
/// Scheduling requires guest safepoints in the compiled artifact.
pub fn JITModule::set_cooperative_scheduling(
  self : JITModule,
  enabled : Bool,
  quantum~ : Int32 = 1024,
) -> Bool {
  if enabled && !self.cancellation_safepoints {
    return false
  }
  guard self.context is Some(context) else { return false }
  context.set_cooperative_scheduling(enabled, quantum)
}

///|
pub fn JITModule::set_exception_arena(
  self : JITModule,
  arena : @wasmoon_jit.NativeExceptionArena,
) -> Unit {
  if self.context is Some(context) {
    context.ctx.set_exception_arena(arena)
  }
}

///|
pub fn JITModule::prepare_continuations(
  self : JITModule,
  types : Array[@types.SubType],
  state : @wasmoon_jit.NativeExecutionState,
) -> Unit raise JITTrap {
  if self.context is Some(context) {
    context.ctx.set_continuation_arena(state.continuations())
    for index, type_ in types {
      if type_.composite is Cont(function_index) {
        guard types[function_index].composite is Func(signature) else {
          raise JITTrap(BackendFailure, "invalid continuation signature")
        }
        let trampoline = context.entry_trampoline(
          signature.params,
          signature.results,
        )
        if !context.ctx.define_continuation_type(
            index,
            trampoline,
            signature.params,
            signature.results,
          ) {
          raise JITTrap(
            AllocationFailed,
            "continuation signature allocation failed",
          )
        }
      }
    }
  }
}

///|
priv struct NativeSegmentDropAdapter(@wasmoon_jit.NativeJITContext)

///|
impl @runtime.SegmentDropBinding for NativeSegmentDropAdapter with fn bind_segment_drop_flags(
  self,
  data,
  elements,
) {
  self.0.bind_segment_drop_flags(data, elements)
}

///|
pub fn JITModule::bind_segment_drop_flags(
  self : JITModule,
  instance : @runtime.ModuleInstance,
) -> Unit {
  guard self.context is Some(ctx) else { return }
  instance.bind_native_segments(NativeSegmentDropAdapter(ctx.ctx))
}

///|
/// Install the captured Store policy for the next activation. Native activations
/// retain their own callback snapshot across parking and nested invocations.
pub fn JITModule::set_execution_scope(
  self : JITModule,
  scope : @runtime.ExecutionScope?,
) -> Bool {
  if scope is Some(_) && !self.cancellation_safepoints {
    return false
  }
  if self.context is Some(context) {
    match scope {
      Some(scope) => context.set_cancellation_callback(() => scope.poll())
      None => context.clear_cancellation_callback()
    }
  }
  true
}
