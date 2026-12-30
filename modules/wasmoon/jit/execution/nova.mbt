///|
/// Keep start, native registration and Store allocation in one transaction.
/// Closing the owner also releases its stable bindings on rollback.
/// Enable cancellation for execution limits or cooperative scheduling in both tiers.
pub fn instantiate_nova(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  imports : @runtime.Imports,
  budget~ : Int32? = None,
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  closed_store~ : Bool = false,
  closed_table~ : Bool? = None,
  force_subtype_indirect_check~ : Bool? = None,
) -> (@runtime.ModuleInstance, JITModuleContext) raise @runtime.RuntimeError {
  store.with_instantiation(fn() raise @runtime.RuntimeError {
    if validated.declares_gc_objects() {
      store.enable_c_heap()
    }
    let instance = @executor.instantiate_validated_module_with_imports_unstarted(
      store, validated, imports,
    )
    let ctx = bind_nova(
      store,
      validated,
      instance,
      budget~,
      enable_cancellation~,
      formbt~,
      source_module~,
      instruction_sources~,
      closed_store~,
      closed_table~,
      force_subtype_indirect_check~,
    )
    errdefer ctx.close()
    ctx.run_start(store, instance, validated)
    (instance, ctx)
  })
}

///|
/// Bind an unstarted instance after its imports have been resolved.
/// Automatically enables `store.enable_c_heap()` when `validated.declares_gc_objects()`;
/// two-step callers that evaluate WasmGC `global`/`table`/`elem` constant
/// initializers before binding must enable `c_heap` prior to unstarted
/// instantiation (or use `instantiate_nova`).
pub fn bind_nova(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  budget~ : Int32?,
  enable_cancellation~ : Bool = false,
  formbt~ : Bool = false,
  source_module~ : Bytes?,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
  closed_store~ : Bool = false,
  closed_table~ : Bool? = None,
  force_subtype_indirect_check~ : Bool? = None,
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = _ => false,
) -> JITModuleContext raise @runtime.RuntimeError {
  bind_nova_with_policy(
    store,
    validated,
    instance,
    if budget is Some(n) {
      Fixed(n)
    } else {
      Baseline
    },
    enable_cancellation~,
    formbt~,
    source_module~,
    instruction_sources~,
    closed_store~,
    closed_table~,
    force_subtype_indirect_check~,
    classify_suspension~,
  )
}

///|
fn bind_nova_with_policy(
  store : @runtime.Store,
  validated : @validator.ValidatedModule,
  instance : @runtime.ModuleInstance,
  policy : @compiled_jit.NovaBudget,
  enable_cancellation~ : Bool,
  formbt~ : Bool,
  source_module~ : Bytes?,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
  closed_store~ : Bool,
  closed_table~ : Bool?,
  force_subtype_indirect_check~ : Bool?,
  classify_suspension~ : (@runtime.RuntimeError) -> Bool,
) -> JITModuleContext raise @runtime.RuntimeError {
  if validated.declares_gc_objects() {
    store.enable_c_heap()
  }
  let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
    let (_, max) = store.get_mem(instance.mem_addrs[0]).get_limits()
    max
  } else {
    None
  }
  let header = validated.header_snapshot()
  let needs_alias_rewrite = has_aliased_mutable_globals_or_tags(
    header, instance,
  )
  try {
    let (lowered, unchanged, evidence, effective_sources) = if !needs_alias_rewrite {
      (header, true, validated, instruction_sources)
    } else {
      let mod_ = validated.snapshot()
      let rewritten = rewrite_module_alias_indices_for_jit(mod_, instance)
      let same = physical_equal(mod_, rewritten)
      let ev = if same {
        validated
      } else {
        @validator.ValidatedModule::new_with_context(
          rewritten,
          features=validated.features(),
        )
      }
      let sources = if !same &&
        instruction_sources.is_empty() &&
        validated.has_source_skeleton() {
        Array::makei(validated.local_function_count(), i => {
          let (_, src, _, _) = validated.function_with_sources_checked(i) catch {
            _ => return []
          }
          if src.is_empty() {
            []
          } else {
            src[:].to_owned()
          }
        })
      } else {
        instruction_sources
      }
      (rewritten, same, ev, sources)
    }
    let (effective_force_subtype, effective_closed_table) = effective_indirect_policy(
      lowered,
      closed_store~,
      closed_table~,
      force_subtype_indirect_check~,
    )
    let compiler = @compiler.NovaCompiler::prepare(
      evidence,
      @compiler.host_native_target(),
      source_module=if unchanged { source_module } else { None },
      instruction_sources=effective_sources,
      enable_cancellation~,
      nan_canonicalization=store.nan_canonicalization,
      formbt~,
      actual_memory_max~,
      force_subtype_indirect_check=effective_force_subtype,
      closed_table=effective_closed_table,
    )
    let readonly_signatures = build_validated_readonly_func_signatures(evidence)
    let resolve = jit_import_resolver(instance, store)
    let jm = @compiled_jit.JITModule::load_nova_with_policy(
      compiler,
      readonly_signatures,
      imp => {
        let binding = resolve(imp)
        if binding is HostImportFunctionAddr(addr) &&
          store.get_func_inst_opt(addr) is Some(WasmFunc(_)) {
          UnsupportedImportFunction
        } else {
          binding
        }
      },
      policy,
      name_resolver=Some(idx => evidence.jit_function_name_opt(idx)),
      resource_budget=store.resource_budget,
    )
    bind_owned_jit_module_context(
      lowered,
      jm,
      instance,
      store,
      classify_suspension~,
      require_fiber_stack=true,
    ).0
  } catch {
    @compiled_jit.JITModuleLoadError::CodeQuotaExceeded
    | @compiled_jit.JITModuleLoadError::ArtifactInstallationFailed(
      cause=CodeQuotaExceeded,
    ) => raise ResourceLimitExceeded(CodeBytes)
    @compiled_jit.JITModuleLoadError::ContextAllocationFailed(..)
    | @compiled_jit.JITModuleLoadError::ArtifactInstallationFailed(
      cause=AllocationFailed(_)
      | TrampolineAllocationFailed(_),
    ) => raise OutOfMemory
    JITInstanceBindError::GlobalInit(error)
    | JITInstanceBindError::SegmentInit(error)
    | JITInstanceBindError::FuncrefRegistration(error)
    | JITInstanceBindError::MemoryInit(error)
    | JITInstanceBindError::TableInit(error)
    | JITInstanceBindError::HostcallDispatcher(error) => raise error
    JITInstanceBindError::FiberStackConfiguration =>
      raise LinkErrorDetail("Nova: JIT native fiber stack configuration failed")
    e if @runtime.RuntimeError::from_error(e) is Some(error) => raise error
    e => raise LinkErrorDetail("Nova: \{e}")
  }
}

///|
/// Run the start function once, after binding the selected native engine.
pub fn JITModuleContext::run_start(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  validated : @validator.ValidatedModule,
  lookup_owner~ : (@runtime.ModuleInstance) -> JITModuleContext? = _ => None,
) -> Unit raise @runtime.RuntimeError {
  if validated.start() is Some(index) {
    match resolve_core_call(store, instance, Some(self), index, lookup_owner~) {
      Native(target_instance, target_jit, target_index) => {
        let _ = target_jit.call_core_func(
          store,
          target_instance,
          target_index,
          [],
        ) catch {
          Exit(status) => raise HostExit(status)
          HostInvocation(error) => raise error
          UncaughtException => raise UncaughtException
          Cancelled => raise ExecutionCancelled
          Trap(kind, message) => raise start_trap(kind, message)
          e => raise HostCallbackError(e.to_string())
        }
      }
      Host(target_instance, target_index) =>
        @executor.call_func_by_index(store, target_instance, target_index, [])
        |> ignore
    }
  }
}

///|
fn start_trap(
  kind : @wasmoon_jit.JITTrapKind,
  message : String,
) -> @runtime.RuntimeError {
  match kind {
    MemoryOutOfBounds => OutOfBoundsMemoryAccess
    StackExhaustion => CallStackExhausted
    Unreachable => Unreachable
    IndirectCallTypeMismatch => IndirectCallTypeMismatch
    InvalidConversionToInteger => InvalidConversion
    IntegerDivisionByZero => DivisionByZero
    IntegerOverflow => IntegerOverflow
    OutOfMemory => OutOfMemory
    InvocationCancelled => ExecutionCancelled
    UncaughtException => UncaughtException
    TableOutOfBounds => OutOfBoundsTableAccess
    NullReference => NullReference
    UnalignedAtomic => UnalignedAtomic
    CastFailure => CastFailure
    ArrayOutOfBounds => OutOfBoundsArrayAccess
    UninitializedElement => UninitializedElement
    UndefinedElement => UndefinedElement
    AllocationSizeTooLarge => AllocationTooLarge
    AtomicWaitNonSharedMemory => AtomicWaitNonSharedMemory
    AllocationFailed => TableAllocationFailed
    ContinuationConsumed => ContinuationAlreadyConsumed
    UnhandledSuspension => UnhandledSuspension
    _ => HostCallbackError(message)
  }
}
