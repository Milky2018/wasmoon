///|
/// Compile and bind a native module before it can be called or exported.
fn compile_native_module_context(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  opt_level : Int32,
  on_loaded : (Int32) -> Unit,
  formbt~ : Bool = false,
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
  prevalidated~ : @validator.ValidatedModule? = None,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  classify_suspension : (@runtime.RuntimeError) -> Bool,
) -> Result[@core_jit.JITModuleContext, String] {
  let lowered_mod = @core_jit.rewrite_module_alias_indices_for_jit(
    mod_, instance,
  )
  let local_compile_mask = build_export_compile_mask(lowered_mod)
  let actual_memory_max : Int32? = if instance.mem_addrs.length() > 0 {
    let mem = store.get_mem(instance.mem_addrs[0]) catch {
      _ => return Err("JIT strict mode: memory not found")
    }
    let (_, max) = mem.get_limits()
    max
  } else {
    None
  }
  let validated = match prevalidated {
    Some(evidence) if physical_equal(mod_, lowered_mod) => evidence
    _ =>
      validate_module_for_execution(lowered_mod, features~) catch {
        error => return Err("JIT strict mode: \{error}")
      }
  }
  let (artifact, _) = @wasmoon_jit.compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=false,
    actual_memory_max~,
    opt_level~,
    local_compile_mask~,
    force_subtype_indirect_check=Some(true),
    formbt~,
    nan_canonicalization=store.nan_canonicalization,
    enable_cancellation=true,
    source_module~,
    instruction_sources~,
    instance_rewritten=source_module is Some(_) &&
      !physical_equal(mod_, lowered_mod),
  ) catch {
    err => return Err("JIT strict mode: compilation failed: \{err}")
  }
  let func_signatures = @core_jit.build_func_signatures(lowered_mod)
  let external_imports = @core_jit.build_external_imports_for_jit(
    lowered_mod, instance, store,
  )
  let loaded = verify_compiled_jit_artifact(artifact) catch {
    err =>
      return Err("JIT strict mode: artifact verification failed: \{Repr(err)}")
  }
  let jm = @jit.JITModule::load_artifact_with_imports(
    loaded,
    func_signatures,
    external_imports,
    function_names=build_jit_function_names(lowered_mod),
    resource_budget=store.resource_budget,
  ) catch {
    err => return Err("JIT strict mode: failed to create JIT module: \{err}")
  }
  on_loaded(artifact.functions.length())
  let (jit_ctx, _) = @core_jit.bind_owned_jit_module_context(
    lowered_mod,
    jm,
    instance,
    store,
    classify_suspension~,
    require_fiber_stack=true,
  ) catch {
    FuncrefRegistration(error) | HostcallDispatcher(error) => {
      jm.close()
      return Err("JIT instance binding failed: \{error}")
    }
    FiberStackConfiguration => {
      jm.close()
      return Err("JIT native fiber stack configuration failed")
    }
    MemoryInit(error) =>
      return Err("JIT strict mode: memory initialization failed: \{error}")
    GlobalInit(error) | SegmentInit(error) =>
      return Err("JIT reference transfer failed: \{error}")
    TableInit(error) => return Err("JIT table preparation failed: \{error}")
  }
  Ok(jit_ctx)
}
