///|
/// Per-component state shared by all section handlers during instantiation.
priv struct ComponentInstantiationFrame {
  linker : ComponentLinker
  component : Component
  evidence : @component_validator.ValidatedComponent
  overrides : Map[String, ComponentExtern]
  override_types : Array[TypeDef?]
  outer_stack : Array[ComponentInstance]
  state : BuildState
  entry_state : ComponentInstanceEntryState
  staged : Array[(String, ComponentInstance)]
}

///|
fn instantiate_component(
  linker : ComponentLinker,
  name : String,
  component : Component,
  evidence : @component_validator.ValidatedComponent,
  overrides : Map[String, ComponentExtern],
  override_types : Array[TypeDef?],
  outer_stack : Array[ComponentInstance],
  staged : Array[(String, ComponentInstance)],
) -> ComponentInstance raise ComponentRuntimeError {
  linker.get_store().reserve_retained_resource(Instances, 1L) catch {
    error => raise ComponentRuntimeError::from_core(error)
  }
  let stream_table = if outer_stack.length() > 0 {
    outer_stack[outer_stack.length() - 1].stream_table
  } else {
    linker.host_runtime_state().stream_table
  }
  let async_state = if outer_stack.length() > 0 {
    outer_stack[outer_stack.length() - 1].async_state
  } else {
    linker.host_runtime_state().async_state
  }
  let store = linker.get_store()
  let state = BuildState(name, store, stream_table, async_state)
  let declared_types = count_component_type_slots(component)
  for _ in 0..<declared_types {
    state.instance.types.push(None)
  }
  let entry_state = ComponentInstanceEntryState(poisoned=async_state.trapped)
  let frame : ComponentInstantiationFrame = {
    evidence,
    linker,
    component,
    overrides,
    override_types,
    outer_stack,
    state,
    entry_state,
    staged,
  }
  {
    errdefer state.release_aborted()
    run_component_sections(frame)
  }
  let instance = state.instance
  // Registration is transactional: the frame stages its instance, nested
  // frames included, and only the root commits the whole tree into the
  // linker once it succeeds on a still-open linker. Rollback releases every
  // staged graph, so a failed root leaves nothing observable behind.
  staged.push((name, instance))
  instance
}

///|
fn run_component_sections(
  frame : ComponentInstantiationFrame,
) -> Unit raise ComponentRuntimeError {
  let {
    evidence,
    linker,
    component,
    overrides,
    override_types,
    outer_stack,
    state: build,
    entry_state,
    staged,
  } = frame
  let state = build.instance
  let { name, store, async_state, .. } = state
  let mut next_core_rec_group_id = 1
  for section in component.binary.sections {
    match section.id {
      1 => {
        if @component.sniff_binary_kind(section.payload) != Some(CoreModule) {
          raise CoreModuleParseError("unknown binary version")
        }
        let core_module = linker
          .core_engine()
          .decode_module(store, section.payload)
          .with_validation(evidence)
        state.core_modules.push(core_module)
      }
      2 => {
        let core_instances = parse_core_instance_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        for inst in core_instances {
          match inst.expr {
            Instantiate(module_idx, args) => {
              if module_idx < 0 || module_idx >= state.core_modules.length() {
                raise InvalidCoreModuleIndex(module_idx)
              }
              let definition = state.core_modules[module_idx]
              let mod_ = definition.syntax()
              validate_core_import_args(mod_, args, state)
              let imports = core_imports_from_args(args, state, store)
              let may_suspend = core_args_may_suspend(args, state)
              let native_eligible = core_args_native_eligible(args, state)
              let module_name = "\{name}::coreinst\{state.core_instances.length()}"
              clear_canon_trap_message()
              // Core module instantiation can execute start functions that call
              // canonical host imports. Give start its own task-scoped borrow,
              // cancellation, and continuation state.
              let inst_task_id = alloc_task_id(async_state)
              async_state.tasks.write_core_start_tasks(inst_task_id, ())
              // Core start runs during instantiation and must not block.
              push_task(async_state, inst_task_id, false)
              let instance = try {
                match definition.validation() {
                  Some(validated) =>
                    @executor.instantiate_validated_module_with_imports(
                      store, validated, imports,
                    )
                  None =>
                    @executor.instantiate_module_with_imports(
                      store, mod_, imports,
                    )
                }
              } catch {
                e => {
                  pop_task(async_state)
                  retire_task(async_state, inst_task_id)
                  if @core.host_exit_status() is Some(status) {
                    raise HostExit(status)
                  }
                  match @core.trap_message() {
                    Some(msg) => raise CoreModuleInstantiateError(msg)
                    None => raise ComponentRuntimeError::from_core(e)
                  }
                }
              }
              pop_task(async_state)
              retire_task(async_state, inst_task_id)
              linker.core_linker.register(module_name, instance) catch {
                error => raise ComponentRuntimeError::from_core(error)
              }
              linker
              .core_engine()
              .register_definition(store, definition, instance)
              state.core_instances.push(
                core_instance_from_module(
                  instance,
                  linker.core_engine(),
                  module_name,
                  may_suspend~,
                  native_eligible~,
                ),
              )
            }
            InlineExports(exports) =>
              state.core_instances.push(
                build_inline_core_instance(exports, state),
              )
          }
        }
      }
      3 => {
        // Core type section payload is a vec of core typedefs; store each
        // typedef's raw bytes so core:typeidx references work correctly.
        let reader = Reader(section.payload)
        let n = reader.read_leb_u32() catch {
          e => raise ComponentParseError(e.to_string())
        }
        for _i in 0..<n {
          let start = reader.pos
          if start < section.payload.length() &&
            section.payload[start] == b'\x4e' {
            reader.read_u8() |> ignore
            let count = reader.read_leb_u32() catch {
              e => raise ComponentParseError(e.to_string())
            }
            let rg_id = next_core_rec_group_id
            next_core_rec_group_id += 1
            for _ in 0..<count {
              let sub_start = reader.pos
              skip_core_subtype_after_op(reader, reader.read_u8()) catch {
                e => raise ComponentParseError(e.to_string())
              }
              let sub_end = reader.pos
              let slice = bytes_sub(section.payload, sub_start, sub_end)
              state.core_types.push(tag_rec_group_member_bytes(slice, rg_id))
            }
          } else {
            skip_core_typedef(reader) catch {
              e => raise ComponentParseError(e.to_string())
            }
            let end = reader.pos
            state.core_types.push(bytes_sub(section.payload, start, end))
          }
        }
        if !reader.is_eof() {
          raise ComponentParseError("invalid core type section")
        }
      }
      4 => {
        let nested = parse_component(section.payload) catch {
          e => raise ComponentParseError(e.to_string())
        }
        let env = state.environment()
        state.components.push({
          component: nested,
          evidence,
          outer_stack: extend_outer_stack(outer_stack, env),
        })
      }
      5 => {
        let instances = parse_instance_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        for inst in instances {
          match inst.expr {
            Instantiate(component_idx, args) => {
              if component_idx < 0 || component_idx >= state.components.length() {
                raise InvalidComponentIndex(component_idx)
              }
              let closure = state.components[component_idx]
              let overrides_for_child : Map[String, ComponentExtern] = Map([])
              for arg in args {
                let ext = resolve_sortidx(arg.sortidx, state)
                overrides_for_child.set(arg.name, ext)
              }
              let nested = instantiate_component(
                linker,
                "\{name}::component\{component_idx}",
                closure.component,
                closure.evidence,
                overrides_for_child,
                state.types,
                closure.outer_stack,
                staged,
              )
              state.instances.push(nested)
            }
            InlineExports(exports) => {
              let export_map : Map[String, ComponentExtern] = Map([])
              for ex in exports {
                let ext = resolve_sortidx(ex.sortidx, state)
                export_map.set(ex.name, ext)
              }
              let inline_inst : ComponentInstance = {
                name: "\{name}::inline\{state.instances.length()}",
                types: state.types,
                funcs: state.funcs,
                values: state.values,
                components: state.components,
                instances: [],
                resource_table: state.resource_table,
                stream_table: state.stream_table,
                async_state: state.async_state,
                core_modules: state.core_modules,
                core_instances: state.core_instances,
                core_funcs: state.core_funcs,
                core_types: state.core_types,
                core_tables: state.core_tables,
                core_mems: state.core_mems,
                core_globals: state.core_globals,
                core_tags: state.core_tags,
                exports: export_map,
                store,
              }
              state.instances.push(inline_inst)
            }
          }
        }
      }
      6 => {
        let aliases = parse_alias_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        for alias_decl in aliases {
          let ext = match alias_decl.target {
            Export(instance_idx, name) => {
              if instance_idx < 0 || instance_idx >= state.instances.length() {
                raise InvalidInstanceIndex(instance_idx)
              }
              match state.instances[instance_idx].exports.get(name) {
                Some(Type(type_def)) =>
                  Type(
                    clone_materialized_optional_type(
                      type_def,
                      state.instances[instance_idx].types,
                      state.types,
                    ),
                  )
                Some(v) => v
                None => raise UnknownExport(name)
              }
            }
            CoreExport(core_inst_idx, name) => {
              if core_inst_idx < 0 ||
                core_inst_idx >= state.core_instances.length() {
                raise InvalidCoreInstanceIndex(core_inst_idx)
              }
              let core_inst = state.core_instances[core_inst_idx]
              match alias_decl.sort {
                Core(0x00) =>
                  match core_inst.funcs.get(name) {
                    Some(v) => CoreFunc(v)
                    None => raise UnknownExport(name)
                  }
                Core(0x01) =>
                  match core_inst.tables.get(name) {
                    Some(v) => CoreTable(v)
                    None => raise UnknownExport(name)
                  }
                Core(0x02) =>
                  match core_inst.memories.get(name) {
                    Some(v) => CoreMemory(v)
                    None => raise UnknownExport(name)
                  }
                Core(0x03) =>
                  match core_inst.globals.get(name) {
                    Some(v) => CoreGlobal(v)
                    None => raise UnknownExport(name)
                  }
                Core(0x04) =>
                  match core_inst.tags.get(name) {
                    Some(v) => CoreTag(v)
                    None => raise UnknownExport(name)
                  }
                _ => raise AliasTargetMismatch("core export sort")
              }
            }
            Outer(ct, idx) => {
              let stack = extend_outer_stack(outer_stack, state.environment())
              let ext = resolve_outer_alias(stack, ct, alias_decl.sort, idx)
              let target_inst = stack[stack.length() - 1 - ct]
              match ext {
                Type(type_def) =>
                  Type(
                    clone_materialized_optional_type(
                      type_def,
                      target_inst.types,
                      state.types,
                    ),
                  )
                CoreType(_) if ct > 0 =>
                  CoreType(
                    bundle_outer_core_type_closure(target_inst.core_types, idx),
                  )
                _ => ext
              }
            }
          }
          append_alias(alias_decl.sort, ext, build)
        }
      }
      7 => {
        let types = parse_type_section(section.payload) catch {
          e => raise ComponentParseError(e.to_string())
        }
        for t in types {
          let t2 = match t {
            ResourceType(id, rep, dtor, kind) =>
              if id < 0 {
                TypeDef::ResourceType(
                  linker.alloc_resource_id(),
                  rep,
                  dtor,
                  kind,
                )
              } else {
                t
              }
            _ => t
          }
          build.append_declared_type(Some(t2))
        }
      }
      8 => process_canon_section(section.payload, state, store, entry_state)
      9 => {
        let start = parse_start_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        if start.func_idx < 0 || start.func_idx >= state.funcs.length() {
          raise InvalidFuncIndex(start.func_idx)
        }
        let args : Array[ComponentValue] = []
        for idx in start.args {
          if idx < 0 || idx >= state.values.length() {
            raise InvalidValueIndex(idx)
          }
          args.push(state.values[idx])
        }
        let results = call_component_func(
          state.funcs[start.func_idx],
          args,
          store,
          state.resource_table,
          state.async_state,
        )
        if results.length() != start.results {
          raise InvalidStartResultCount(results.length())
        }
        state.values.append(results)
      }
      10 => {
        let imports = parse_import_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        let import_outer_stack = extend_outer_stack(
          outer_stack,
          state.environment(),
        )
        for imp in imports {
          let ext = resolve_import(
            linker,
            overrides,
            import_outer_stack,
            imp.name,
            imp.desc,
            state.types,
            state.core_types,
            store,
          )
          match imp.desc {
            CoreModuleType(_) =>
              match ext.core_module_definition() {
                Some(definition) => state.core_modules.push(definition)
                None => raise UnknownImport(decode_import_name(imp.name))
              }
            FuncType(_) =>
              match ext {
                Func(f) => state.funcs.push(f)
                _ => raise UnknownImport(decode_import_name(imp.name))
              }
            Value(_) =>
              match ext {
                Value(v) => state.values.push(v)
                _ => raise UnknownImport(decode_import_name(imp.name))
              }
            Type(_) =>
              match ext {
                Type(t) => {
                  let imported = if overrides.contains(
                      decode_import_name(imp.name),
                    ) {
                    clone_materialized_optional_type(
                      t,
                      override_types,
                      state.types,
                    )
                  } else {
                    t
                  }
                  build.append_declared_type(imported)
                }
                _ => raise UnknownImport(decode_import_name(imp.name))
              }
            ComponentType(_) =>
              match ext {
                Component(c) => state.components.push(c)
                _ => raise UnknownImport(decode_import_name(imp.name))
              }
            InstanceType(_) =>
              match ext {
                Instance(i) => state.instances.push(i)
                _ => raise UnknownImport(decode_import_name(imp.name))
              }
          }
        }
      }
      11 => {
        let exports = parse_export_section(section.payload) catch {
          e => raise CoreModuleInstantiateError(e.to_string())
        }
        for exp in exports {
          let name = decode_export_name(exp.name)
          let ext = resolve_sortidx(exp.sortidx, state)
          state.exports.set(name, ext)
          append_alias(exp.sortidx.sort, ext, build)
        }
      }
      _ => ()
    }
  }
}
