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
  source_module~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
) -> (@runtime.ModuleInstance, JITModuleContext) raise @runtime.RuntimeError {
  store.with_instantiation(fn() raise @runtime.RuntimeError {
    let instance = @executor.instantiate_validated_module_with_imports_unstarted(
      store, validated, imports,
    )
    let mod_ = validated.snapshot()
    let lowered = rewrite_module_alias_indices_for_jit(mod_, instance)
    let ctx = try {
      let unchanged = physical_equal(mod_, lowered)
      let evidence = if unchanged {
        validated
      } else {
        @validator.ValidatedModule::new_with_context(
          lowered,
          features=validated.features(),
        )
      }
      let compiler = @compiler.NovaCompiler::prepare(
        evidence,
        @compiler.host_native_target(),
        source_module=if unchanged { source_module } else { None },
        instruction_sources~,
        enable_cancellation~,
        nan_canonicalization=store.nan_canonicalization,
      )
      let resolve = jit_import_resolver(instance, store)
      let jm = @compiled_jit.JITModule::load_nova(
        compiler,
        build_func_signatures(lowered),
        imp => {
          let binding = resolve(imp)
          if binding is HostImportFunctionAddr(addr) &&
            store.get_func_inst_opt(addr) is Some(WasmFunc(_)) {
            UnsupportedImportFunction
          } else {
            binding
          }
        },
        budget~,
        function_names=@wasmoon_jit.build_jit_function_names(lowered),
        resource_budget=store.resource_budget,
      )
      bind_owned_jit_module_context(
        lowered,
        jm,
        instance,
        store,
        classify_suspension=_ => false,
        require_fiber_stack=true,
      ).0
    } catch {
      e => raise LinkErrorDetail("Nova: \{e}")
    }
    errdefer ctx.close()
    if validated.start() is Some(index) {
      let _ = ctx.call_core_func(store, instance, index, []) catch {
        Exit(status) => raise HostExit(status)
        HostInvocation(error) => raise error
        e =>
          raise HostCallbackError(
            ctx.jit_module.nova_error().unwrap_or(e.to_string()),
          )
      }
    }
    (instance, ctx)
  })
}
