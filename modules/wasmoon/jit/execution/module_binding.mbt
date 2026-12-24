///|
fn remap_alias_index(
  index : Int32,
  aliases : Map[Int32, Int32],
  changed : Ref[Bool],
) -> Int32 {
  if aliases.get(index) is Some(canonical) {
    changed.val = true
    return canonical
  }
  index
}

///|
fn build_address_alias_map(addresses : ArrayView[Int32]) -> Map[Int32, Int32] {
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
fn rewrite_alias_instr_indices(
  instructions : ArrayView[@types.Instruction],
  global_aliases : Map[Int32, Int32],
  tag_aliases : Map[Int32, Int32],
  changed : Ref[Bool],
) -> ReadOnlyArray[@types.Instruction] {
  let rewritten : Array[@types.Instruction] = []
  for instruction in instructions {
    match instruction {
      GlobalGet(index) =>
        rewritten.push(
          GlobalGet(remap_alias_index(index, global_aliases, changed)),
        )
      GlobalSet(index) =>
        rewritten.push(
          GlobalSet(remap_alias_index(index, global_aliases, changed)),
        )
      Throw(index) =>
        rewritten.push(Throw(remap_alias_index(index, tag_aliases, changed)))
      TryTable(block_type, handlers, body) => {
        let rewritten_handlers : Array[@types.CatchHandler] = []
        for handler in handlers {
          rewritten_handlers.push(
            match handler {
              Catch(tag_index, label_index) =>
                Catch(
                  remap_alias_index(tag_index, tag_aliases, changed),
                  label_index,
                )
              CatchRef(tag_index, label_index) =>
                CatchRef(
                  remap_alias_index(tag_index, tag_aliases, changed),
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
            rewrite_alias_instr_indices(
              body, global_aliases, tag_aliases, changed,
            ),
          ),
        )
      }
      Block(block_type, body) =>
        rewritten.push(
          Block(
            block_type,
            rewrite_alias_instr_indices(
              body, global_aliases, tag_aliases, changed,
            ),
          ),
        )
      Loop(block_type, body) =>
        rewritten.push(
          Loop(
            block_type,
            rewrite_alias_instr_indices(
              body, global_aliases, tag_aliases, changed,
            ),
          ),
        )
      If(block_type, then_body, else_body) =>
        rewritten.push(
          If(
            block_type,
            rewrite_alias_instr_indices(
              then_body, global_aliases, tag_aliases, changed,
            ),
            rewrite_alias_instr_indices(
              else_body, global_aliases, tag_aliases, changed,
            ),
          ),
        )
      _ => rewritten.push(instruction)
    }
  }
  ReadOnlyArray::from_array(rewritten)
}

///|
fn collect_jit_import_alias_maps(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> (Map[Int32, Int32], Map[Int32, Int32]) {
  let global_aliases = build_address_alias_map(instance.global_addrs)
  // Immutable imports may expose one address at different reference supertypes.
  // Only mutable globals need a common index for reads following writes.
  if !global_aliases.is_empty() {
    let mut index = 0
    for import_ in module_.imports {
      if import_.desc is Global(ty) {
        if !ty.mutable {
          global_aliases.remove(index)
        }
        index += 1
      }
    }
  }
  let tag_aliases = build_address_alias_map(instance.tag_addrs)
  (global_aliases, tag_aliases)
}

///|
/// Return true when `instance` aliases two mutable global or tag slots to the
/// same underlying store address so JIT lowering must rewrite indices.
pub fn has_aliased_mutable_globals_or_tags(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> Bool {
  let (global_aliases, tag_aliases) = collect_jit_import_alias_maps(
    module_, instance,
  )
  !global_aliases.is_empty() || !tag_aliases.is_empty()
}

///|
/// Canonicalize duplicate imported/aliased global and tag indices before JIT compilation.
pub fn rewrite_module_alias_indices_for_jit(
  module_ : @types.Module,
  instance : @runtime.ModuleInstance,
) -> @types.Module {
  let (global_aliases, tag_aliases) = collect_jit_import_alias_maps(
    module_, instance,
  )
  if global_aliases.is_empty() && tag_aliases.is_empty() {
    return module_
  }
  let changed = Ref(false)
  let codes : Array[@types.FunctionCode] = []
  for code in module_.codes {
    codes.push({
      locals: code.locals,
      body: rewrite_alias_instr_indices(
        code.body,
        global_aliases,
        tag_aliases,
        changed,
      ),
    })
  }
  let globals : Array[@types.Global] = []
  for global in module_.globals {
    globals.push({
      type_: global.type_,
      init: rewrite_alias_instr_indices(
        global.init,
        global_aliases,
        tag_aliases,
        changed,
      ),
    })
  }
  let elements : Array[@types.Element] = []
  for element in module_.elems {
    let mode = match element.mode {
      Active(table_index, offset) =>
        @types.ElemMode::Active(
          table_index,
          rewrite_alias_instr_indices(
            offset, global_aliases, tag_aliases, changed,
          ),
        )
      Passive => Passive
      Declarative => Declarative
    }
    elements.push({
      mode,
      type_: element.type_,
      init: element.init.map(fn(expr) {
        rewrite_alias_instr_indices(expr, global_aliases, tag_aliases, changed)
      }),
    })
  }
  let data : Array[@types.Data] = []
  for segment in module_.datas {
    data.push({
      ..segment,
      offset: rewrite_alias_instr_indices(
        segment.offset,
        global_aliases,
        tag_aliases,
        changed,
      ),
    })
  }
  if !changed.val {
    return module_
  }
  { ..module_, globals, elems: elements, codes, datas: data, }
}

///|
#derive(Debug)
pub(all) suberror JITInstanceBindError {
  FuncrefRegistration(@runtime.RuntimeError)
  FiberStackConfiguration
  MemoryInit(@runtime.RuntimeError)
  GlobalInit(@runtime.RuntimeError)
  TableInit(@runtime.RuntimeError)
  SegmentInit(@runtime.RuntimeError)
  HostcallDispatcher(@runtime.RuntimeError)
}

///|
/// Bind an installed `JITModule` to a `Store` and `ModuleInstance` for Core or Component execution.
pub fn bind_owned_jit_module_context(
  lowered_module : @types.Module,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = _ => false,
  require_fiber_stack~ : Bool = false,
) -> (JITModuleContext, FuncrefRegistration) raise JITInstanceBindError {
  errdefer jit_module.close()
  let funcrefs = register_pending_funcrefs(jit_module, instance, store) catch {
    error => raise FuncrefRegistration(error)
  }
  errdefer funcrefs.release()
  let stack_configured = jit_module.configure_native_fiber_stack_size(
    16L * 1024L * 1024L,
  )
  if require_fiber_stack && !stack_configured {
    raise FiberStackConfiguration
  }
  let _ = init_jit_memories_from_store(instance, store, jit_module) catch {
    error => raise MemoryInit(error)
  }
  let pending = Map([])
  errdefer discard_global_bindings(pending)
  let _ = prepare_jit_globals(instance, store, jit_module, pending) catch {
    error => raise GlobalInit(error)
  }
  bind_instance_tables(instance, store, jit_module) catch {
    error => raise TableInit(error)
  }
  init_bulk_segments(lowered_module, jit_module, instance, store) catch {
    error => raise SegmentInit(error)
  }
  let context = JITModuleContext(
    jit_module,
    instance.global_addrs,
    instance.table_addrs,
    instance.func_addrs,
    instance.func_type_indices,
    instance.canonical_type_indices,
    lowered_module.types,
  )
  context.install_hostcall_dispatcher(store, instance, classify_suspension~) catch {
    error => raise HostcallDispatcher(error)
  }
  store.native_callable_registry() |> ignore
  store.check_instance(instance) catch {
    error => raise FuncrefRegistration(error)
  }
  jit_module.own_store_registration(store, funcrefs.lease)
  publish_global_bindings(pending)
  (context, funcrefs)
}
