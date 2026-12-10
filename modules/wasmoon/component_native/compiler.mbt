///|
fn remap_component_index(index : Int32, aliases : Map[Int32, Int32]) -> Int32 {
  aliases.get(index).unwrap_or(index)
}

///|
fn component_alias_map(addresses : ArrayView[Int32]) -> Map[Int32, Int32] {
  let first_by_address : Map[Int32, Int32] = Map([])
  let aliases : Map[Int32, Int32] = Map([])
  for index, address in addresses {
    match first_by_address.get(address) {
      Some(first) => if first != index { aliases[index] = first }
      None => first_by_address[address] = index
    }
  }
  aliases
}

///|
fn rewrite_component_instr_indices(
  instructions : ArrayView[@types.Instruction],
  global_aliases : Map[Int32, Int32],
  tag_aliases : Map[Int32, Int32],
) -> ReadOnlyArray[@types.Instruction] {
  let rewritten : Array[@types.Instruction] = []
  for instruction in instructions {
    match instruction {
      GlobalGet(index) =>
        rewritten.push(GlobalGet(remap_component_index(index, global_aliases)))
      GlobalSet(index) =>
        rewritten.push(GlobalSet(remap_component_index(index, global_aliases)))
      Throw(index) =>
        rewritten.push(Throw(remap_component_index(index, tag_aliases)))
      TryTable(block_type, handlers, body) => {
        let rewritten_handlers : Array[@types.CatchHandler] = []
        for handler in handlers {
          rewritten_handlers.push(
            match handler {
              Catch(tag_index, label_index) =>
                Catch(
                  remap_component_index(tag_index, tag_aliases),
                  label_index,
                )
              CatchRef(tag_index, label_index) =>
                CatchRef(
                  remap_component_index(tag_index, tag_aliases),
                  label_index,
                )
              CatchAll(label_index) => CatchAll(label_index)
              CatchAllRef(label_index) => CatchAllRef(label_index)
            },
          )
        }
        rewritten.push(
          TryTable(
            block_type,
            ReadOnlyArray::from_array(rewritten_handlers),
            rewrite_component_instr_indices(body, global_aliases, tag_aliases),
          ),
        )
      }
      Block(block_type, body) =>
        rewritten.push(
          Block(
            block_type,
            rewrite_component_instr_indices(body, global_aliases, tag_aliases),
          ),
        )
      Loop(block_type, body) =>
        rewritten.push(
          Loop(
            block_type,
            rewrite_component_instr_indices(body, global_aliases, tag_aliases),
          ),
        )
      If(block_type, then_body, else_body) =>
        rewritten.push(
          If(
            block_type,
            rewrite_component_instr_indices(
              then_body, global_aliases, tag_aliases,
            ),
            rewrite_component_instr_indices(
              else_body, global_aliases, tag_aliases,
            ),
          ),
        )
      _ => rewritten.push(instruction)
    }
  }
  ReadOnlyArray::from_array(rewritten)
}

///|
fn rewrite_component_alias_indices(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> @types.Module {
  let global_aliases = component_alias_map(instance.global_addrs)
  let tag_aliases = component_alias_map(instance.tag_addrs)
  if global_aliases.is_empty() && tag_aliases.is_empty() {
    return module_
  }
  let codes : Array[@types.FunctionCode] = []
  for code in module_.codes {
    codes.push({
      locals: code.locals,
      body: rewrite_component_instr_indices(
        code.body,
        global_aliases,
        tag_aliases,
      ),
    })
  }
  let globals : Array[@types.Global] = []
  for global in module_.globals {
    globals.push({
      type_: global.type_,
      init: rewrite_component_instr_indices(
        global.init,
        global_aliases,
        tag_aliases,
      ),
    })
  }
  let elements : Array[@types.Element] = []
  for element in module_.elems {
    let mode = match element.mode {
      Active(table_index, offset) =>
        @types.ElemMode::Active(
          table_index,
          rewrite_component_instr_indices(offset, global_aliases, tag_aliases),
        )
      Passive => Passive
      Declarative => Declarative
    }
    elements.push({
      mode,
      type_: element.type_,
      init: element.init.map(fn(expr) {
        rewrite_component_instr_indices(expr, global_aliases, tag_aliases)
      }),
    })
  }
  let data : Array[@types.Data] = []
  for segment in module_.datas {
    data.push({
      ..segment,
      offset: rewrite_component_instr_indices(
        segment.offset,
        global_aliases,
        tag_aliases,
      ),
    })
  }
  { ..module_, globals, elems: elements, codes, datas: data, }
}

///|
fn component_function_name(module_ : @types.Module, index : Int32) -> String {
  for export_ in module_.exports {
    if export_.desc is Func(exported) && exported == index {
      return export_.name
    }
  }
  "func_\{index}"
}

///|
fn component_artifact_optimization_level(
  level : Int32,
) -> @artifact.OptimizationLevel {
  match level {
    0 => O0
    1 => O1
    2 => O2
    _ => O3
  }
}

///|
fn append_component_i64(bytes : Array[Byte], value : Int64) -> Unit {
  for shift in 0..<8 {
    bytes.push((value >> (shift * 8)).to_byte())
  }
}

///|
fn component_semantic_features(
  actual_memory_max : Int32?,
  formbt : Bool,
  rewritten_binary : Bytes?,
) -> Bytes {
  let bytes : Array[Byte] = [1, 1]
  match actual_memory_max {
    Some(max) => {
      bytes.push(1)
      append_component_i64(bytes, max.to_int64())
    }
    None => bytes.push(0)
  }
  if formbt {
    bytes.push(2) // Two-stage loop inlining profile.
  }
  if rewritten_binary is Some(binary) {
    bytes.push(3) // Instance-specific global or tag aliases.
    bytes.append(binary.to_array())
  }
  Bytes::from_array(bytes)
}

///|
fn compile_component_artifact(
  module_ : @types.Module,
  target : @wasmoon_jit.NativeTarget,
  actual_memory_max : Int32?,
  opt_level : Int32,
  source_bytes~ : Bytes,
  rewritten_binary~ : Bytes? = None,
  instruction_sources~ : Array[Array[@types.InstructionSource]],
  formbt~ : Bool = false,
  checkpoint~ : () -> Unit raise @runtime_impl.ComponentRuntimeError,
) -> @artifact.Artifact raise @runtime_impl.ComponentRuntimeError {
  checkpoint()
  @validator.validate_module(module_) catch {
    error =>
      raise NativeCompilationFailed("core module validation failed: \{error}")
  }
  let translation_context = @wasm_frontend.translation_context_from_module(
    module_,
    @wasmoon.wasm_frontend_embedding_environment(
      context_shape=@wasmoon_jit.context_shape(module_),
      cancellation_safepoints=true,
    ),
    memory_max_override=actual_memory_max,
  )
  let validation_context = @wasm_frontend.wasm_validation_context(
    translation_context,
  )
  let scalar_callees = if opt_level >= 2 || formbt {
    @wasm_frontend.scalar_callees(
      translation_context,
      module_,
      instruction_sources~,
      include_void_leaves=formbt && opt_level >= 2,
    )
  } else {
    Map([])
  }
  let imports : Array[@artifact.ImportIdentity] = []
  let mut imported_function_index = 0
  for import_ in module_.imports {
    if import_.desc is Func(type_index) {
      imports.push(
        @wasmoon_jit.wasm_import_identity(
          imported_function_index,
          import_.mod_name,
          import_.name,
          module_.validated_func_type_at(type_index),
        ),
      )
      imported_function_index = imported_function_index + 1
    }
  }
  let functions : Array[@artifact.FunctionCode] = []
  let policy : @artifact.CompilationPolicy = {
    optimization_level: component_artifact_optimization_level(opt_level),
    code_model: Small,
    call_binding: DirectBody,
    nan_canonicalization: false,
    cancellation_safepoints: true,
    debug_info: false,
  }
  let manifest = @wasmoon_jit.build_artifact_manifest(
    target,
    @wasmoon_jit.host_operating_system_abi(),
    module_identity=@wasmoon_jit.artifact_module_identity(
      "component-core-module",
      source_bytes,
      component_semantic_features(actual_memory_max, formbt, rewritten_binary),
    ),
    policy~,
    required_cpu_features=@wasmoon_jit.wasm_host_cpu_requirements(module_),
    context_shape=@wasmoon_jit.context_shape(module_),
  ) catch {
    error => raise NativeCompilationFailed("artifact manifest failed: \{error}")
  }
  let native_compiler = @wasmoon_jit.NativeCompiler::for_manifest(manifest)
  let order = native_compiler.countdown_compile_order(
    module_,
    enabled=formbt && opt_level >= 2,
  )
  for pos in 0..<module_.codes.length() {
    let local_index = if order is Some(indices) { indices[pos] } else { pos }
    let code = module_.codes[local_index]
    checkpoint()
    let function_index = imported_function_index + local_index
    let function_type = module_.validated_func_type_at(
      module_.funcs[local_index],
    )
    let milkir = @wasm_frontend.translate_function_body(
      translation_context,
      component_function_name(module_, function_index),
      function_type,
      code.locals,
      code.body,
      instruction_sources=instruction_sources.get(local_index).unwrap_or([]),
    )
    let _ = @wasm_optimize.optimize_with_level(
      milkir,
      validation_context,
      @optimize.OptLevel::from_int(opt_level),
      scalar_callees~,
      expand_checked_leaves=formbt,
    ) catch {
      error =>
        raise NativeCompilationFailed(
          "core function \{function_index} optimization failed: \{error}",
        )
    }
    let compiled = native_compiler.compile_wasm_body_artifact_function(
      milkir,
      validation_context,
      function_index~,
      signature=@wasmoon_jit.wasm_function_signature(function_type),
    ) catch {
      error =>
        raise NativeCompilationFailed(
          "core function \{function_index} compilation failed: \{error}",
        )
    }
    checkpoint()
    functions.push(compiled)
  }
  if order is Some(_) {
    functions.sort_by((a, b) => {
      a.identity.function_index.compare(b.identity.function_index)
    })
  }
  { manifest, imports, functions, }
}

///|
fn load_component_jit_context(
  definition : @runtime_impl.CoreModuleDefinition,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  contexts : Map[Int32, ComponentJITContext],
  target : @wasmoon_jit.NativeTarget,
  opt_level : Int32,
  classify_suspension : (@runtime.RuntimeError) -> Bool,
  formbt~ : Bool = false,
  prepared_code~ : NativeComponentCode? = None,
  on_compile~ : () -> Unit = fn() { () },
) -> (@core_jit.JITModuleContext, @core_jit.FuncrefRegistration) raise @runtime_impl.ComponentRuntimeError {
  // Checkpoints and compile hooks may reenter caller code. Keep effect proofs,
  // compiled bodies and the later installation metadata on the same snapshot.
  let (module_, source_bytes) = match definition {
    HostModule(m) => (m.snapshot(), None)
    BinaryModule(decoded) => (definition.syntax(), Some(decoded.bytes()))
  }
  store.check_instance(instance) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  let lowered_module = rewrite_component_alias_indices(module_, instance)
  let actual_memory_max = if instance.mem_addrs.length() > 0 {
    let memory = store.get_mem(instance.mem_addrs[0]) catch {
      error =>
        raise NativeCompilationFailed(
          "cannot inspect component memory limits: \{error}",
        )
    }
    memory.get_limits().1
  } else {
    None
  }
  fn checkpoint() -> Unit raise @runtime_impl.ComponentRuntimeError {
    if store.execution_scope() is Some(scope) {
      scope.check() catch {
        error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
      }
    }
  }
  checkpoint()
  let rewritten_binary = if physical_equal(lowered_module, module_) {
    None
  } else {
    let binary = @encoder.encode_bytes(lowered_module)
    if binary == @encoder.encode_bytes(module_) {
      None
    } else {
      Some(binary)
    }
  }
  let prepared = match (prepared_code, source_bytes) {
    (Some(code), Some(bytes)) if code.target == target &&
      code.opt_level == opt_level &&
      code.formbt == formbt &&
      rewritten_binary is None => code.artifacts.get((bytes, actual_memory_max))
    _ => None
  }
  let artifact = match prepared {
    Some(artifact) => artifact
    None => {
      on_compile()
      let instruction_sources = match definition {
        BinaryModule(decoded) => decoded.instruction_sources()
        HostModule(_) => []
      }
      compile_component_artifact(
        lowered_module,
        target,
        actual_memory_max,
        opt_level,
        source_bytes=source_bytes.unwrap_or_else(() => {
          @encoder.encode_bytes(module_)
        }),
        rewritten_binary~,
        instruction_sources~,
        checkpoint~,
        formbt~,
      )
    }
  }
  let compatibility = @wasmoon_jit.artifact_compatibility(
    artifact.manifest,
    available_cpu_features=if artifact.manifest.required_cpu_features.is_empty() {
      []
    } else {
      @wasmoon_jit.host_cpu_features()
    },
    runtime_symbols=@wasmoon_jit.wasmoon_runtime_external_symbols(),
    data_symbols=[],
  )
  let loaded = @wasmoon_jit.verify_artifact(artifact, compatibility) catch {
    error =>
      raise NativeCompilationFailed(
        "compiled artifact verification failed: \{Repr(error)}",
      )
  }
  let providers = []
  let owners : Set[Int32] = Set([])
  let import_count = @core_jit.count_func_imports(lowered_module.imports)
  for i in 0..<import_count {
    let owner = store.get_func_owner_idx(instance.func_addrs[i])
    if !owners.contains(owner) && contexts.get(owner) is Some(provider) {
      owners.insert(owner)
      providers.push(provider.core.jit_module)
    }
  }
  let jit_module = @jit.JITModule::load_artifact_with_imports(
    loaded,
    @core_jit.build_func_signatures(lowered_module),
    @core_jit.build_external_imports_for_jit(lowered_module, instance, store),
    linked_modules=providers,
    resource_budget=store.resource_budget,
    function_names=Array::makei(import_count + lowered_module.funcs.length(), fn(
      index,
    ) {
      component_function_name(lowered_module, index)
    }),
  ) catch {
    CodeQuotaExceeded => raise ResourceLimitExceeded(CodeBytes)
    ContextAllocationFailed(..)
    | ImportTrampolineAllocationFailed(..) as error =>
      raise ResourceExhausted(error.to_string())
    ArtifactInstallationFailed(cause~) as error =>
      match cause {
        CodeQuotaExceeded => raise ResourceLimitExceeded(CodeBytes)
        AllocationFailed(_) | TrampolineAllocationFailed(_) =>
          raise ResourceExhausted(error.to_string())
        _ =>
          raise NativeCompilationFailed(
            "artifact installation failed: \{error}",
          )
      }
    error =>
      raise NativeCompilationFailed("artifact installation failed: \{error}")
  }
  errdefer jit_module.close()
  let funcrefs = @core_jit.register_owned_instance_funcrefs_for_jit(
    jit_module, instance, store,
  ) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  errdefer funcrefs.release()
  jit_module.configure_native_fiber_stack_size(16L * 1024L * 1024L) |> ignore
  let _ = @core_jit.init_jit_memories_from_store(instance, store, jit_module) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  let globals_pointer = @core_jit.init_jit_globals_from_store(
    instance, store, jit_module,
  ) catch {
    error =>
      raise NativeCompilationFailed("reference transfer failed: \{error}")
  }
  @core_jit.bind_instance_tables(instance, store, jit_module) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  @core_jit.init_bulk_segments(lowered_module, jit_module, instance, store) catch {
    error =>
      raise NativeCompilationFailed("reference transfer failed: \{error}")
  }
  let context = @core_jit.JITModuleContext(
    jit_module,
    globals_pointer,
    instance.global_addrs,
    instance.table_addrs,
    instance.func_addrs,
    instance.func_type_indices,
    instance.canonical_type_indices,
    lowered_module.types,
    lowered_module.type_rec_groups,
    true,
  )
  context.install_hostcall_dispatcher(store, instance, classify_suspension~) catch {
    error => raise @runtime_impl.ComponentRuntimeError::from_core(error)
  }
  (context, funcrefs)
}
