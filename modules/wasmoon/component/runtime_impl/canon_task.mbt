///|
/// Canonical section instantiation helpers.
/// (group: task)

///|
fn lift_task_return_value(
  result : ValType,
  args : Array[@types.Value],
  resources : CanonResources,
  types : Array[TypeDef?],
  resource_table : ResourceTable,
  store : @runtime.Store,
  core_instance? : @runtime.ModuleInstance,
  expected_core_types? : ArrayView[@types.ValueType],
) -> ComponentValue raise ComponentRuntimeError {
  let result_param : @component.Param = { label: "", ty: result, }
  match
    core_args_to_component(
      args,
      [result_param],
      types,
      resources,
      store,
      resource_table,
      16,
      "task.return result",
      core_instance?,
      expected_core_types?,
    ) {
    [value] => value
    _ => raise HostCallError("task.return argument type mismatch")
  }
}

///|
fn instantiate_canon_task_return(
  result : ValType?,
  opts : Array[CanonOpt],
  state : ComponentInstance,
  store : @runtime.Store,
) -> Unit raise ComponentRuntimeError {
  for opt in opts {
    match opt {
      Async =>
        raise ImportTypeMismatch(
          "cannot specify `async` option on `task.return`",
        )
      Callback(_) =>
        raise ImportTypeMismatch("cannot specify callback without async")
      PostReturn(_) =>
        raise ImportTypeMismatch(
          "cannot specify `post-return` option on `task.return`",
        )
      Realloc(_) =>
        raise ImportTypeMismatch(
          "cannot specify `realloc` option on `task.return`",
        )
      _ => ()
    }
  }
  let resources = resolve_canon_resources(opts, state)
  let mem_is_64 = match resources.mem_addr {
    Some(addr) => {
      let mem = store.get_mem(addr) catch {
        error => raise CanonCallError(error.to_string())
      }
      mem.is_memory64()
    }
    None => false
  }
  let mut gc_core_type_info : (Int32, Array[@types.SubType], Array[Int32])? = None
  let core_type : @types.FuncType = if resources.gc_abi {
    let mut explicit_core_tyidx : Int32? = None
    for opt in opts {
      if opt is CoreType(idx) {
        explicit_core_tyidx = Some(idx)
        break
      }
    }
    guard explicit_core_tyidx is Some(core_tyidx) &&
      core_tyidx >= 0 &&
      core_tyidx < state.core_types.length() else {
      raise InvalidTypeDef(-1)
    }
    let (subtypes, rec_groups, resolved_tyidx) = parse_runtime_core_subtypes_for_entry(
      state.core_types,
      core_tyidx,
    )
    guard subtypes[resolved_tyidx].composite is Func(ft) else {
      raise InvalidTypeDef(core_tyidx)
    }
    gc_core_type_info = Some((resolved_tyidx, subtypes, rec_groups))
    ft
  } else {
    let core_params : Array[@types.ValueType] = match result {
      Some(vt) => {
        let flat = core_types_for_valtype(vt, state.types, mem_is_64)
        if flat.length() > 16 {
          if mem_is_64 {
            [I64]
          } else {
            [I32]
          }
        } else {
          flat
        }
      }
      None => []
    }
    { params: ReadOnlyArray::from_array(core_params), results: [], }
  }
  let async_state = state.async_state
  let owner_component_id = state.resource_table.id
  let types = state.types
  let host_instance_ref : Ref[@runtime.ModuleInstance?] = Ref(None)
  let host = fn(
    args : Array[@types.Value],
  ) -> Array[@types.Value] raise @runtime.RuntimeError {
    if !canon_may_leave.val {
      trap_canon("cannot leave component instance")
    }
    let (_, _, task_id, _) = current_thread_info(
      async_state, owner_component_id,
    ) catch {
      e => trap_canon(canon_err_message(e))
    }
    guard async_state.tasks.read_task_return_contracts(task_id)
      is Some(contract) &&
      contract.owner_component_id == owner_component_id &&
      optional_val_types_match(
        contract.result,
        contract.types,
        result,
        types,
        0,
      ) &&
      (
        resources.mem_addr is None ||
        contract.resources.mem_addr == resources.mem_addr
      ) &&
      contract.resources.gc_abi == resources.gc_abi &&
      contract.resources.encoding == resources.encoding else {
      trap_canon(
        "invalid `task.return` signature and/or options for current task",
      )
    }
    if async_state.tasks.read_task_borrows(task_id) is Some(count) && count > 0 {
      trap_canon("borrow handles still remain at the end of the call")
    }
    if async_state.tasks.read_task_returned(task_id) is Some(_) {
      trap_canon("task.return called more than once")
    }
    async_state.tasks.write_task_returned(task_id, true)
    let vals : Array[ComponentValue] = match result {
      None => []
      Some(vt) => {
        let v = lift_task_return_value(
          vt,
          args,
          resources,
          types,
          state.resource_table,
          store,
          core_instance?=host_instance_ref.val,
          expected_core_types=core_type.params[:],
        ) catch {
          e => trap_canon(canon_err_message(e))
        }
        // `canon task.return` lifts core values into the component result; apply the
        // same stream/future handle validation as `canon lift`.
        validate_lifted_stream_future(
          vt, v, types, async_state, owner_component_id,
        ) catch {
          e => trap_canon(canon_err_message(e))
        }
        [v]
      }
    }
    set_task_result(async_state, task_id, owner_component_id, vals)
    []
  }
  // Stash as a core func.
  match gc_core_type_info {
    Some((core_tyidx, subtypes, rec_groups)) => {
      let func_addr = store.alloc_host_func(
        host,
        func_type=core_type,
        type_idx=core_tyidx,
      ) catch {
        error => raise ComponentRuntimeError::from_core(error)
      }
      let instance = store.host_call_instance(
        func_addr,
        types=ReadOnlyArray::from_array(subtypes),
        type_rec_groups=ReadOnlyArray::from_array(rec_groups),
        type_idx=core_tyidx,
      ) catch {
        error => raise ComponentRuntimeError::from_core(error)
      }
      host_instance_ref.val = Some(instance)
      state.core_funcs.push({
        instance,
        func_idx: 0,
        engine: interpreter_core_execution_engine(),
        debug_name: None,
        may_suspend: false,
        native_eligible: true,
      })
    }
    None =>
      state.core_funcs.push(
        alloc_component_host_core_func(store, core_type, host),
      )
  }
}

///|
fn instantiate_canon_task_cancel(
  state : ComponentInstance,
  store : @runtime.Store,
) -> Unit raise ComponentRuntimeError {
  let core_type : @types.FuncType = { params: [], results: [], }
  let async_state = state.async_state
  let owner_component_id = state.resource_table.id
  let host = fn(
    _args : Array[@types.Value],
  ) -> Array[@types.Value] raise @runtime.RuntimeError {
    if !canon_may_leave.val {
      trap_canon("cannot leave component instance")
    }
    let (_, _, task_id, _) = current_thread_info(
      async_state, owner_component_id,
    ) catch {
      e => trap_canon(canon_err_message(e))
    }
    if async_state.tasks.read_task_borrows(task_id) is Some(count) && count > 0 {
      trap_canon("borrow handles still remain at the end of the call")
    }
    async_state.tasks.write_task_self_cancelled(task_id, true)
    async_state.tasks.write_task_cancelled(task_id, true)
    async_state.tasks.write_task_returned(task_id, true)
    set_task_result(async_state, task_id, owner_component_id, [])
    []
  }
  state.core_funcs.push(alloc_component_host_core_func(store, core_type, host))
}
