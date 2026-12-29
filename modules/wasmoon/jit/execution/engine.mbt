///|
#derive(Eq, Debug)
pub(all) enum Engine {
  Interp
  Eager
  Nova
  Tiered
}

///|
pub fn Engine::name(self : Engine) -> String {
  match self {
    Interp => "interp"
    Nova => "nova"
    Tiered => "tiered"
    Eager => "eager"
  }
}

///|
pub fn Engine::is_native(self : Engine) -> Bool {
  !(self is Interp)
}

///|
pub const DEFAULT_TIERED_BUDGET : Int32 = 32_000_000

///|
pub const TEST_TIERED_BUDGET : Int32 = 1

///|
/// Resolve a public `(use_jit, engine?)` pair with explicit `use_jit=false`
/// preserving compatibility as an interpreter override.
pub fn resolve_engine(
  use_jit~ : Bool = true,
  engine? : Engine,
  default_native~ : Engine = Tiered,
) -> Engine {
  if !use_jit {
    Interp
  } else {
    engine.unwrap_or(default_native)
  }
}

///|
/// Lowered module and compilation boundary derived from an unstarted instance.
pub struct PreparedNativeModule {
  lowered : @types.Module
  validated : @validator.ValidatedModule
  actual_memory_max : Int32?
  compile_roots : Array[Int32]
  local_compile_mask : Array[Bool]?
  instance_rewritten : Bool
}

///|
pub fn default_compile_roots(
  mod_ : @types.Module,
  entry : Int32?,
) -> Array[Int32] {
  match entry {
    Some(index) => [index]
    None => @compiler.export_compile_roots(mod_)
  }
}

///|
fn effective_indirect_policy(
  lowered : @types.Module,
  closed_store~ : Bool,
  closed_table~ : Bool?,
  force_subtype_indirect_check~ : Bool?,
) -> (Bool?, Bool) {
  let effective_force_subtype = match force_subtype_indirect_check {
    Some(flag) => Some(flag)
    None => if closed_store { None } else { Some(true) }
  }
  let effective_closed_table = match closed_table {
    Some(flag) => flag
    None => @compiler.use_closed_table(lowered, closed_store~)
  }
  (effective_force_subtype, effective_closed_table)
}

///|
pub fn prepare_native_module(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  prevalidated : @validator.ValidatedModule,
  source_module : Bytes?,
  entry~ : Int32? = None,
  compute_mask~ : Bool = false,
) -> PreparedNativeModule raise @runtime.RuntimeError {
  let lowered_mod = rewrite_module_alias_indices_for_jit(mod_, instance)
  let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
    let mem = store.get_mem(instance.mem_addrs[0]) catch {
      _ => raise LinkErrorDetail("JIT strict mode: memory not found")
    }
    let (_, max) = mem.get_limits()
    max
  } else {
    None
  }
  let rewritten = !physical_equal(mod_, lowered_mod)
  let validated = if !rewritten {
    prevalidated
  } else {
    @validator.ValidatedModule::new_with_context(
      lowered_mod,
      features=prevalidated.features(),
    ) catch {
      error => raise LinkErrorDetail("JIT strict mode: \{error}")
    }
  }
  let compile_roots = default_compile_roots(lowered_mod, entry)
  {
    lowered: lowered_mod,
    validated,
    actual_memory_max,
    compile_roots,
    local_compile_mask: if compute_mask {
      @compiler.build_compile_mask(lowered_mod, compile_roots)
    } else {
      None
    },
    instance_rewritten: source_module is Some(_) && rewritten,
  }
}

///|
/// Install a verified JIT artifact and bind its runtime state to `instance`.
pub fn bind_loaded_artifact(
  lowered_mod : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  loaded : @wasmoon_jit.LoadedArtifact,
  validated~ : @validator.ValidatedModule? = None,
  debug_db~ : @compiler.JITDebugDB? = None,
  load_error_prefix~ : String = "JIT strict mode: failed to create JIT module",
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = _ => false,
  on_loaded? : (Int32) -> Unit,
) -> JITModuleContext raise @runtime.RuntimeError {
  let readonly_signatures = match validated {
    Some(evidence) => build_validated_readonly_func_signatures(evidence)
    None => build_func_signatures(lowered_mod)
  }
  let name_resolver = match validated {
    Some(evidence) => Some(fn(idx) { evidence.jit_function_name_opt(idx) })
    None => {
      let explicit_names = @compiler.build_explicit_jit_function_names(
        lowered_mod,
      )
      Some(fn(idx) { explicit_names.get(idx) })
    }
  }
  let mask = instance.callable_function_mask()
  let resolve_import = jit_import_resolver(instance, store)
  let jm = @compiled_jit.JITModule::load_with_import_resolver(
    loaded,
    readonly_signatures,
    resolve_import,
    start=lowered_mod.start,
    debug_db~,
    name_resolver~,
    callable_mask=if mask.is_empty() { None } else { Some(mask) },
    resource_budget=store.resource_budget,
  ) catch {
    CodeQuotaExceeded | ArtifactInstallationFailed(cause=CodeQuotaExceeded) =>
      raise ResourceLimitExceeded(CodeBytes)
    ContextAllocationFailed(..)
    | ArtifactInstallationFailed(
      cause=AllocationFailed(_)
      | TrampolineAllocationFailed(_),
    ) => raise OutOfMemory
    err => raise LinkErrorDetail("\{load_error_prefix}: \{err}")
  }
  if on_loaded is Some(notify) {
    notify(loaded.verified().metadata.functions.length())
  }
  let (jit_ctx, _) = bind_owned_jit_module_context(
    lowered_mod,
    jm,
    instance,
    store,
    classify_suspension~,
    require_fiber_stack=true,
  ) catch {
    GlobalInit(error)
    | SegmentInit(error)
    | FuncrefRegistration(error)
    | MemoryInit(error)
    | TableInit(error)
    | HostcallDispatcher(error) => raise error
    FiberStackConfiguration =>
      raise LinkErrorDetail("JIT native fiber stack configuration failed")
  }
  jit_ctx
}

///|
/// Compile and bind an unstarted instance using the optimizing Eager JIT.
pub fn bind_eager(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  closed_store~ : Bool = false,
  closed_table~ : Bool? = None,
  force_subtype_indirect_check~ : Bool? = None,
  entry~ : Int32? = None,
  compute_mask~ : Bool = true,
  local_compile_mask~ : Array[Bool]? = None,
  debug~ : Bool = false,
  dump_on_trap~ : Bool = false,
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = _ => false,
  on_loaded? : (Int32) -> Unit,
) -> JITModuleContext raise @runtime.RuntimeError {
  if validated.declares_gc_objects() {
    store.enable_c_heap()
  }
  let input = prepare_native_module(
    validated.snapshot(),
    instance,
    store,
    validated,
    source_module,
    entry~,
    compute_mask~,
  )
  let (effective_force_subtype, effective_closed_table) = effective_indirect_policy(
    input.lowered,
    closed_store~,
    closed_table~,
    force_subtype_indirect_check~,
  )
  let (artifact, debug_db) = @wasmoon_jit.compile_validated_module_to_jit(
    input.validated,
    debug~,
    dump_on_trap~,
    actual_memory_max=input.actual_memory_max,
    local_compile_mask=match local_compile_mask {
      Some(_) as mask => mask
      None => input.local_compile_mask
    },
    force_subtype_indirect_check=effective_force_subtype,
    closed_table=effective_closed_table,
    formbt~,
    nan_canonicalization=store.nan_canonicalization,
    enable_cancellation~,
    source_module~,
    instruction_sources~,
    instance_rewritten=input.instance_rewritten,
  ) catch {
    err => raise LinkErrorDetail("JIT strict mode: compilation failed: \{err}")
  }
  let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact) catch {
    err =>
      raise LinkErrorDetail(
        "JIT strict mode: artifact verification failed: \{Repr(err)}",
      )
  }
  bind_loaded_artifact(
    input.lowered,
    instance,
    store,
    loaded,
    validated=Some(input.validated),
    debug_db~,
    classify_suspension~,
    on_loaded?,
  )
}

///|
/// Bind an unstarted instance to the selected Core execution engine.
/// Returns `None` for `Interp` and `Some(JITModuleContext)` for native engines.
/// Supplying a tier budget requests a fixed window even at the default value.
pub fn bind_engine(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  engine~ : Engine,
  tier_budget? : Int32,
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  closed_store~ : Bool = false,
  closed_table~ : Bool? = None,
  force_subtype_indirect_check~ : Bool? = None,
  entry~ : Int32? = None,
  compute_mask~ : Bool = true,
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = _ => false,
  on_loaded? : (Int32) -> Unit,
) -> JITModuleContext? raise @runtime.RuntimeError {
  match engine {
    Interp => None
    Nova =>
      Some(
        bind_nova(
          store,
          validated,
          instance,
          budget=None,
          enable_cancellation~,
          formbt=false,
          source_module~,
          instruction_sources~,
          closed_store~,
          closed_table~,
          force_subtype_indirect_check~,
          classify_suspension~,
        ),
      )
    Tiered =>
      Some(
        bind_nova(
          store,
          validated,
          instance,
          budget=Some(tier_budget.unwrap_or(DEFAULT_TIERED_BUDGET)),
          adaptive_budget=tier_budget is None,
          enable_cancellation~,
          formbt~,
          source_module~,
          instruction_sources~,
          closed_store~,
          closed_table~,
          force_subtype_indirect_check~,
          classify_suspension~,
        ),
      )
    Eager =>
      Some(
        bind_eager(
          store,
          validated,
          instance,
          enable_cancellation~,
          formbt~,
          source_module~,
          instruction_sources~,
          closed_store~,
          closed_table~,
          force_subtype_indirect_check~,
          entry~,
          compute_mask~,
          classify_suspension~,
          on_loaded?,
        ),
      )
  }
}

///|
/// Instantiate a validated Core module, bind the selected engine, and run `start`
/// on that same engine inside one Store instantiation transaction.
pub fn instantiate_engine(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  imports : @runtime.Imports,
  engine~ : Engine,
  tier_budget? : Int32,
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  closed_store~ : Bool = false,
  closed_table~ : Bool? = None,
  force_subtype_indirect_check~ : Bool? = None,
  entry~ : Int32? = None,
  compute_mask~ : Bool = true,
  lookup_owner~ : (@runtime.ModuleInstance) -> JITModuleContext? = _ => None,
  on_loaded? : (Int32) -> Unit,
) -> (@runtime.ModuleInstance, JITModuleContext?) raise @runtime.RuntimeError {
  if !engine.is_native() {
    return (
      @executor.instantiate_validated_module_with_imports(
        store, validated, imports,
      ),
      None,
    )
  }
  store.with_instantiation(fn() raise @runtime.RuntimeError {
    if validated.declares_gc_objects() {
      store.enable_c_heap()
    }
    let instance = @executor.instantiate_validated_module_with_imports_unstarted(
      store, validated, imports,
    )
    let ctx = bind_engine(
      store,
      validated,
      instance,
      engine~,
      tier_budget?,
      enable_cancellation~,
      formbt~,
      source_module~,
      instruction_sources~,
      closed_store~,
      closed_table~,
      force_subtype_indirect_check~,
      entry~,
      compute_mask~,
      on_loaded?,
    ).unwrap()
    errdefer ctx.close()
    ctx.run_start(store, instance, validated, lookup_owner~)
    (instance, Some(ctx))
  })
}

///|
/// Resolved execution target for a module-indexed function in native mode.
/// `WasmFunc` targets MUST dispatch to their defining native `JITModuleContext`
/// and never fall back to the interpreter; only genuine host functions return `Host`.
pub(all) enum ResolvedCoreCall {
  Native(@runtime.ModuleInstance, JITModuleContext, Int32)
  Host(@runtime.ModuleInstance, Int32)
}

///|
/// Resolve `func_idx` in `instance`'s function index space to either its defining
/// native `JITModuleContext` or a host import.
pub fn resolve_core_call(
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  jit : JITModuleContext?,
  func_idx : Int32,
  lookup_owner~ : (@runtime.ModuleInstance) -> JITModuleContext? = _ => None,
) -> ResolvedCoreCall raise @runtime.RuntimeError {
  if jit is Some(compiled) && compiled.jit_module.get_func(func_idx) is Some(_) {
    return Native(instance, compiled, func_idx)
  }
  guard func_idx >= 0 && func_idx < instance.func_addrs.length() else {
    raise UndefinedElement
  }
  let address = instance.func_addrs[func_idx]
  let function = store.get_func_inst(address)
  match function {
    HostFunc(_) | ThrowingHostFunc(_) | AsyncHostFunc(_) =>
      Host(instance, func_idx)
    WasmFunc(_) => {
      guard jit is Some(compiled) else {
        raise LinkErrorDetail("Wasm instance has no bound native JIT context")
      }
      guard store.get_func_owner(address) is Some(owner) else {
        raise LinkErrorDetail("imported function has no defining instance")
      }
      let owner_jit = if physical_equal(owner, instance) {
        Some(compiled)
      } else {
        lookup_owner(owner)
      }
      guard owner_jit is Some(candidate) else {
        raise LinkErrorDetail(
          "imported function has no compiled defining instance",
        )
      }
      for local_index, local_address in candidate.func_addrs {
        if local_address == address &&
          candidate.jit_module.get_func(local_index) is Some(_) {
          return Native(owner, candidate, local_index)
        }
      }
      raise LinkErrorDetail(
        "imported function is not compiled in its defining instance",
      )
    }
  }
}
