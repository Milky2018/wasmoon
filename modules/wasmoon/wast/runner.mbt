// WAST Runner - Execute WAST test scripts

///|
/// Native compilation/binding counters recorded by a `WastContext` session.
pub struct WastNativeStats {
  mut attempts : Int32
  mut compiled_modules : Int32
  mut compiled_functions : Int32
}

///|
pub fn WastNativeStats::new() -> WastNativeStats {
  { attempts: 0, compiled_modules: 0, compiled_functions: 0, }
}

///|
/// WAST execution context
pub struct WastContext {
  priv mut closed : Bool
  priv mut cooperative : Bool
  priv compiled_modules : Array[@core_jit.JITModuleContext]
  priv jit_by_instance : Map[Int32, @core_jit.JITModuleContext]
  store : @runtime.Store
  modules : @core_wast.WastModules
  engine : @core_jit.Engine
  formbt : Bool
  tier_budget : Int32
  features : @validator.WasmFeatures
  register_named_modules : Bool
  priv wasmtime_validation : Bool
  stats : WastNativeStats
  priv on_module_bound : ((@core_jit.JITModuleContext, @runtime.Store) -> Unit)?
  // WASI context (for WASI function support in tests)
  wasi_ctx : @wasi.WasiContext
}

///|
pub fn WastContext::WastContext(
  engine~ : @core_jit.Engine = Tiered,
  formbt~ : Bool = false,
  tier_budget~ : Int32 = @core_jit.TEST_TIERED_BUDGET,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  nan_canonicalization~ : Bool = false,
  register_named_modules~ : Bool = false,
  wasmtime_validation~ : Bool = false,
  stats~ : WastNativeStats = WastNativeStats::new(),
  on_module_bound~ : ((@core_jit.JITModuleContext, @runtime.Store) -> Unit)? = None,
) -> WastContext raise @runtime.RuntimeError {
  // Enable native C-heap up front when running on any native engine so later
  // WasmGC modules in the same WAST script share one heap representation.
  let store = if engine.is_native() {
    @runtime.Store::with_c_heap(nan_canonicalization~)
  } else {
    Store(nan_canonicalization~)
  }

  // Create WASI context with default configuration for tests
  let wasi_builder = @wasi.WasiContextBuilder()
  wasi_builder.inherit_stdin() |> ignore
  wasi_builder.inherit_stdout() |> ignore
  wasi_builder.inherit_stderr() |> ignore
  let wasi_ctx = wasi_builder.build()

  // Create spectest module with standard test functions/values
  let spectest_instance = try! create_spectest_module(store)

  // Create WASI module using Linker (to reuse wasi::register_wasi)
  let linker = @runtime.Linker::with_store(store)
  // Register spectest with linker so WASI functions can use it if needed
  try! linker.register("spectest", spectest_instance)
  // Register all WASI functions - this creates the wasi_snapshot_preview1 module
  try! @wasi.register_wasi(linker, wasi_ctx)
  // Get the WASI module instance that was created by register_wasi
  let wasi_instance = match linker.get_module("wasi_snapshot_preview1") {
    Some(instance) => instance
    None => ModuleInstance() // Fallback: shouldn't happen
  }
  try! linker.add_host_func("wasmtime", "gc", fn(_args) {
    store.collect_garbage() |> ignore
    []
  })
  let registered_modules : Map[String, @runtime.ModuleInstance] = Map([])
  registered_modules.set("wasmtime", linker.get_module("wasmtime").unwrap())
  registered_modules.set("spectest", spectest_instance)
  registered_modules.set("wasi_snapshot_preview1", wasi_instance)
  {
    closed: false,
    cooperative: false,
    compiled_modules: [],
    jit_by_instance: Map([]),
    store,
    modules: WastModules(registered_modules),
    engine,
    formbt,
    tier_budget,
    features,
    register_named_modules,
    wasmtime_validation,
    stats,
    on_module_bound,
    wasi_ctx,
  }
}

///|
/// Release a script's resources after every command and invocation has ended.
/// Repeated close is harmless; the context cannot execute further commands.
pub fn WastContext::close(self : WastContext) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  self.store.native_execution.retire_continuations()
  // Track compilation ownership separately from names: rebinding a name or
  // replacing the current module must not orphan its executable mappings.
  for context in self.compiled_modules {
    context.close()
  }
  self.compiled_modules.clear()
  self.jit_by_instance.clear()
  self.modules.clear()
  // Store funcref leases keep code alive until the last callable is removed.
  self.store.close()
  for _, file in self.wasi_ctx.open_files {
    @host_io.native_close(file.native_fd) |> ignore
  }
  self.wasi_ctx.open_files.clear()
}

///|
fn WastContext::jit_for_instance(
  self : WastContext,
  instance : @runtime.ModuleInstance,
) -> @core_jit.JITModuleContext? {
  self.jit_by_instance.get(instance.store_index())
}

///|
/// Bind an unstarted instance to `self.engine`, retaining ownership in `self`.
fn WastContext::bind_instance_engine(
  self : WastContext,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  cooperative~ : Bool = false,
) -> Result[@core_jit.JITModuleContext?, String] {
  if !self.engine.is_native() {
    return Ok(None)
  }
  self.stats.attempts += 1
  let mut loaded_functions = 0
  let bound = @core_jit.bind_engine(
    self.store,
    validated,
    instance,
    engine=self.engine,
    tier_budget=self.tier_budget,
    enable_cancellation=true,
    formbt=self.engine is (Eager | Tiered) && self.formbt,
    on_loaded=count => loaded_functions = count,
  ) catch {
    error => return Err("WAST \{self.engine.name()}: \{error}")
  }
  guard bound is Some(context) else { return Ok(None) }
  self.compiled_modules.push(context)
  self.jit_by_instance.set(instance.store_index(), context)
  self.stats.compiled_modules += 1
  self.stats.compiled_functions += loaded_functions
  if self.on_module_bound is Some(notify) {
    notify(context, self.store)
  }
  if (self.cooperative || cooperative) &&
    !context.jit_module.set_cooperative_scheduling(true) {
    return Err("WAST scheduling requires instrumented JIT code")
  }
  Ok(Some(context))
}

///|
pub fn WastContext::build_imports(self : WastContext) -> @runtime.Imports {
  self.modules.build_imports(self.store)
}

///|
/// Run WAST script commands
pub fn run_wast_commands(
  script : @wat.WastScript,
  engine~ : @core_jit.Engine = Tiered,
  formbt~ : Bool = false,
  tier_budget~ : Int32 = @core_jit.TEST_TIERED_BUDGET,
  show_success~ : Bool = false,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  nan_canonicalization~ : Bool = false,
  register_named_modules~ : Bool = false,
  wasmtime_validation~ : Bool = false,
  stats~ : WastNativeStats = WastNativeStats::new(),
  on_module_bound~ : ((@core_jit.JITModuleContext, @runtime.Store) -> Unit)? = None,
) -> WastResult {
  let result = WastResult()
  let ctx = WastContext(
    engine~,
    formbt~,
    tier_budget~,
    features~,
    nan_canonicalization~,
    register_named_modules~,
    wasmtime_validation~,
    stats~,
    on_module_bound~,
  ) catch {
    error => {
      result.record_failure("WAST context initialization failed: \{error}")
      return result
    }
  }
  defer ctx.close()
  if script.commands.any(item => {
      match item.0 {
        Thread(_, _, _) | Wait(_) => true
        _ => false
      }
    }) {
    run_threaded_wast(ctx, script, result, show_success)
    return result
  }
  for (cmd, line) in script.commands {
    run_wast_command(ctx, cmd, line, result, show_success)
  }
  result
}

///|
pub fn run_wast_command(
  ctx : WastContext,
  command : @wat.WastCommand,
  line : Int32,
  result : WastResult,
  show_success : Bool,
) -> Unit {
  @core_wast.execute_command(ctx, command, line, result, show_success)
}

///|
impl @core_wast.WastEngine for WastContext with fn modules(self) {
  self.modules
}

///|
impl @core_wast.WastEngine for WastContext with fn store(self) {
  self.store
}

///|
impl @core_wast.WastEngine for WastContext with fn closed(self) {
  self.closed
}

///|
impl @core_wast.WastEngine for WastContext with fn validate(self, module_) {
  self.validate_module_for_wast(module_)
}

///|
impl @core_wast.WastEngine for WastContext with fn instantiate_validated(
  self,
  validated,
  name,
) {
  instantiate_validated_script_module(self, validated, name)
}

///|
impl @core_wast.WastEngine for WastContext with fn source_is_invalid(
  self,
  source,
  expected,
) {
  self.native_source_is_invalid(source, expected)
}

///|
impl @core_wast.WastEngine for WastContext with fn source_traps(
  self,
  source,
  expected,
) {
  try_instantiate_source_traps(self, source, expected)
}

///|
impl @core_wast.WastEngine for WastContext with fn source_links(
  self,
  source,
  track_unsupported,
) {
  try_instantiate_source_links(self, source, track_unsupported)
}

///|
impl @core_wast.WastEngine for WastContext with fn invoke(self, action) {
  invoke_action(self, action)
}

///|
pub fn invoke_action(
  ctx : WastContext,
  action : @wat.WastAction,
) -> Array[@types.Value] raise WastRunnerError {
  if !ctx.engine.is_native() {
    return @core_wast.invoke_script_action(ctx.store, ctx.modules, action)
  }
  @core_wast.invoke_script_action(ctx.store, ctx.modules, action, invoke_native=(
    instance,
    index,
    args,
  ) => invoke_wast_native_func(ctx, instance, index, args))
}

///|
fn WastContext::native_source_is_invalid(
  self : WastContext,
  source : @wat.WastModuleSource,
  expected : String,
) -> Bool raise WastRunnerError {
  let valid_module = @core_wast.validate_module_source(
    source,
    features=self.features,
  )
  guard valid_module is Some(module_) else { return true }
  if !self.wasmtime_validation {
    return false
  }
  // Wasmtime's assert_invalid also includes engine build restrictions. Keep
  // this explicit profile separate from Core validity and arbitrary failures.
  try @executor.validate_continuation_gc_storage(module_) catch {
    error =>
      if error is UnsupportedGcContinuationStorage {
        wast_trap_message_matches(error.to_string(), expected)
      } else {
        raise RuntimeError("engine capability check failed: \{error}")
      }
  } noraise {
    _ => false
  }
}

///|
/// Try to instantiate a module source on the active engine and check if it traps.
fn try_instantiate_source_traps(
  ctx : WastContext,
  source : @wat.WastModuleSource,
  expected_msg : String,
) -> Bool {
  let mod_ = @core_wast.parse_module_source(source) catch { _ => return false }
  let validated = ctx.validate_module_for_wast(mod_) catch { _ => return false }
  match instantiate_ephemeral_wast_module(ctx, validated) {
    Ok(_) => false
    Err(JitBuildFailure(_)) => false
    Err(ExecutionFailure(GuestTrap(message) | GuestExhaustion(message))) =>
      wast_trap_message_matches(message, expected_msg)
    Err(ExecutionFailure(_)) => false
  }
}

///|
/// Try to link and instantiate a module source on the active engine for `assert_unlinkable`.
/// Parse, validation, and JIT compilation failures raise `WastRunnerError` rather than
/// masquerading as unlinkable modules.
fn try_instantiate_source_links(
  ctx : WastContext,
  source : @wat.WastModuleSource,
  track_unsupported : Bool,
) -> Bool raise WastRunnerError {
  let mod_ = @core_wast.parse_module_source(source)
  let validated = ctx.validate_module_for_wast(mod_) catch {
    error => raise RuntimeError("module validation failed: \{error}")
  }
  match instantiate_ephemeral_wast_module(ctx, validated) {
    Ok(_) => true
    Err(JitBuildFailure(message)) =>
      raise RuntimeError("JIT module compile failed: \{message}")
    Err(ExecutionFailure(UnsupportedCapability(detail))) if track_unsupported =>
      raise UnsupportedCapability(detail)
    Err(ExecutionFailure(_)) => false
  }
}

///|
fn WastContext::validate_module_for_wast(
  self : WastContext,
  module_ : @types.Module,
) -> @validator.ValidatedModule raise {
  let validated = if self.engine.is_native() {
    @validator.ValidatedModule::new_with_context(
      module_,
      features=self.features,
    )
  } else {
    @validator.ValidatedModule::new(module_, features=self.features)
  }
  if validated.uses_continuation_gc_storage() {
    raise @runtime.RuntimeError::UnsupportedGcContinuationStorage
  }
  validated
}

///|
pub using @core_wast {
  type WastRunnerError,
  wast_value_to_runtime,
  values_match,
  wast_trap_message_matches,
  classify_runtime_failure,
}

///|
pub using @core_wast {type WastResult}
