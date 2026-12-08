///|
fn core_valtypes_for_component_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Array[@types.ValueType]? {
  match @component.canonical_abi_plan(ty, type_table, false, max_flat=17) {
    Some(plan) => if plan.contains_memory { None } else { Some(plan.flat) }
    None => None
  }
}

///|
fn core_functype_for_task_return(
  result : @component.ValType?,
  type_table : Array[@component.TypeDef?],
  pointer_type : @types.ValueType,
) -> @types.FuncType? {
  let params : Array[@types.ValueType] = []
  match result {
    None => ()
    Some(vt) =>
      match
        @component.canonical_flat_types(
          vt,
          type_table,
          pointer_type,
          max_flat=17,
        ) {
        Some(ts) =>
          if ts.length() > 16 {
            params.push(pointer_type)
          } else {
            for t in ts {
              params.push(t)
            }
          }
        None => return None
      }
  }
  Some({ params: ReadOnlyArray::from_array(params), results: [], })
}

///|
fn core_functype_for_canon(
  c : @component.Canon,
  type_table : Array[@component.TypeDef?],
  core_memory_types : Array[@types.MemoryType?],
) -> @types.FuncType? {
  match c {
    BackpressureInc | BackpressureDec | TaskCancel =>
      Some({ params: [], results: [], })
    TaskReturn(result, opts) =>
      core_functype_for_task_return(
        result,
        type_table,
        canon_address_type(opts, core_memory_types),
      )
    WaitableSetNew => Some({ params: [], results: [I32], })
    WaitableSetWait(_, _) | WaitableSetPoll(_, _) =>
      Some({ params: [I32, I32], results: [I32], })
    WaitableSetDrop => Some({ params: [I32], results: [], })
    WaitableJoin => Some({ params: [I32, I32], results: [], })
    SubtaskDrop => Some({ params: [I32], results: [], })
    SubtaskCancel(_) => Some({ params: [I32], results: [I32], })
    ThreadYield(_) => Some({ params: [], results: [I32], })
    ThreadSuspendThenResume(_)
    | ThreadYieldThenResume(_)
    | ThreadSuspendThenPromote(_)
    | ThreadYieldThenPromote(_) => Some({ params: [I32], results: [I32], })
    ContextGet(vt, _) => Some({ params: [], results: [vt], })
    ContextSet(vt, _) => Some({ params: [vt], results: [], })
    _ => None
  }
}

///|
fn canon_address_type(
  opts : Array[@component.CanonOpt],
  core_memory_types : Array[@types.MemoryType?],
) -> @types.ValueType {
  for opt in opts {
    if opt is Memory(idx) {
      return core_memory_address_type(Some(idx), core_memory_types)
    }
  }
  I32
}

///|
fn core_memory_address_type(
  memory : Int32?,
  core_memory_types : Array[@types.MemoryType?],
) -> @types.ValueType {
  if memory is Some(idx) && core_memory_types[idx] is Some(mt) && mt.is_memory64 {
    I64
  } else {
    I32
  }
}

///|
priv struct CheckedCanonOptions {
  memory : Int32?
  realloc : Int32?
  post_return : Int32?
  callback : Int32?
  is_async : Bool
}

///|
fn check_canon_options(
  opts : Array[@component.CanonOpt],
) -> CheckedCanonOptions raise ComponentValidationError {
  let mut seen = 0
  let mut memory = None
  let mut realloc = None
  let mut post_return = None
  let mut callback = None
  let mut is_async = false
  for opt in opts {
    let (kind, name) = match opt {
      StringEncoding(_) => (0, "string-encoding")
      Memory(idx) => {
        memory = Some(idx)
        (1, "memory")
      }
      Realloc(idx) => {
        realloc = Some(idx)
        (2, "realloc")
      }
      PostReturn(idx) => {
        post_return = Some(idx)
        (3, "post-return")
      }
      CoreType(_) => (4, "core-type")
      Gc => (5, "gc")
      Callback(idx) => {
        callback = Some(idx)
        (6, "callback")
      }
      Async => {
        is_async = true
        (7, "async")
      }
    }
    let bit = 1 << kind
    if (seen & bit) != 0 {
      raise DuplicateCanonOption(name)
    }
    seen = seen | bit
  }
  { memory, realloc, post_return, callback, is_async, }
}

///|
fn CheckedCanonOptions::validate_indices(
  self : CheckedCanonOptions,
  memory_count : Int32,
  function_count : Int32,
) -> Unit raise ComponentValidationError {
  if self.memory is Some(idx) && (idx < 0 || idx >= memory_count) {
    raise InvalidCoreMemoryIndex(idx)
  }
  if self.realloc is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
  if self.post_return is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
  if self.callback is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
}

///|
fn CheckedCanonOptions::validate_realloc(
  self : CheckedCanonOptions,
  core_memory_types : Array[@types.MemoryType?],
  core_func_types : Array[@types.FuncType?],
) -> Unit raise ComponentValidationError {
  if self.realloc is Some(idx) {
    guard self.memory is Some(_) else { raise MissingCanonOption("memory") }
    if core_func_types[idx] is Some(core_ft) {
      let addr = core_memory_address_type(self.memory, core_memory_types)
      let expected : @types.FuncType = {
        params: [addr, addr, addr, addr],
        results: [addr],
      }
      if core_ft != expected {
        raise CanonCoreFuncTypeMismatch(
          "canonical option `realloc` uses a core function with an incorrect signature",
        )
      }
    }
  }
}

///|
fn validate_canon(
  c : @component.Canon,
  type_table : Array[@component.TypeDef?],
  local_resource_types : Array[Bool],
  type_bound : Int32,
  core_memory_types : Array[@types.MemoryType?],
  core_func_types : Array[@types.FuncType?],
  func_types : Array[@component.FuncType?],
  counts~ : Counts = Counts(),
) -> Unit raise ComponentValidationError {
  match c {
    Lift(core_func_idx, opts, tyidx) => {
      let options = check_canon_options(opts)
      if options.callback is Some(_) && !options.is_async {
        raise CanonOptionNotAllowed("callback")
      }
      options.validate_indices(
        core_memory_types.length(),
        core_func_types.length(),
      )
      if core_func_idx < 0 || core_func_idx >= core_func_types.length() {
        raise InvalidCoreFuncIndex(core_func_idx)
      }
      check_typeidx(tyidx, type_bound)
      let td = type_table[tyidx]
      match td {
        Some(FuncType(ft)) => {
          if options.is_async && !ft.is_async {
            raise CanonAsyncTypeMismatch(tyidx)
          }
          options.validate_realloc(core_memory_types, core_func_types)
          match options.post_return {
            Some(idx) =>
              match (core_func_types[core_func_idx], core_func_types[idx]) {
                (Some(lifted_ft), Some(post_ft)) => {
                  let expected : @types.FuncType = {
                    params: lifted_ft.results,
                    results: [],
                  }
                  if post_ft != expected {
                    raise CanonCoreFuncTypeMismatch(
                      "canonical option `post-return` uses a core function with an incorrect signature",
                    )
                  }
                }
                _ => ()
              }
            None => ()
          }
          let needs_memory = if options.is_async {
            functype_async_lift_needs_memory(ft, type_table)
          } else {
            functype_needs_memory(ft, type_table)
          }
          if needs_memory && options.memory is None {
            raise MissingCanonOption("memory")
          }
          if functype_needs_realloc_for_lift(ft, type_table) &&
            options.realloc is None {
            raise MissingCanonOption("realloc")
          }
          // Async-lifted functions use a callback/event-code ABI and do not
          // match the direct lowering signature.
          if !options.is_async {
            match
              (
                core_func_types[core_func_idx],
                @component.canonical_lift_core_func_type(
                  ft,
                  type_table,
                  core_memory_address_type(options.memory, core_memory_types),
                ),
              ) {
              (Some(core_ft), Some(expected_core_ft)) =>
                if core_ft != expected_core_ft {
                  raise CanonCoreFuncTypeMismatch(
                    "canon lift core signature mismatch",
                  )
                }
              _ => ()
            }
          }
        }
        None => ()
        _ => raise CanonExpectedFuncType(tyidx)
      }
    }
    Lower(func_idx, opts) => {
      let options = check_canon_options(opts)
      if options.post_return is Some(_) {
        raise CanonOptionNotAllowed("post-return")
      }
      if options.callback is Some(_) {
        raise CanonOptionNotAllowed("callback")
      }
      options.validate_indices(
        core_memory_types.length(),
        core_func_types.length(),
      )
      if func_idx < 0 || func_idx >= func_types.length() {
        raise InvalidFuncIndex(func_idx)
      }
      match func_types[func_idx] {
        Some(ft) => {
          if options.is_async && !ft.is_async {
            raise CanonAsyncTypeMismatch(func_idx)
          }
          options.validate_realloc(core_memory_types, core_func_types)
          if functype_needs_memory(ft, type_table) && options.memory is None {
            raise MissingCanonOption("memory")
          }
          if functype_needs_realloc_for_lower(ft, type_table) &&
            options.realloc is None {
            raise MissingCanonOption("realloc")
          }
        }
        None => ()
      }
    }
    ResourceNew(tyidx) | ResourceRep(tyidx) => {
      if tyidx < 0 || tyidx >= type_bound {
        raise SectionParseError(8, "type index out of bounds")
      }
      // These operations require a resource defined in this concrete component.
      if tyidx < 0 || tyidx >= type_table.length() {
        raise SectionParseError(8, "type index out of bounds")
      }
      if tyidx < 0 ||
        tyidx >= local_resource_types.length() ||
        !local_resource_types[tyidx] {
        raise SectionParseError(8, "not a local resource")
      }
      match type_table[tyidx] {
        Some(ResourceType(_, _, _, _)) => ()
        _ => raise SectionParseError(8, "not a resource type")
      }
    }
    ResourceDrop(tyidx) => {
      if tyidx < 0 || tyidx >= type_bound || tyidx >= type_table.length() {
        raise SectionParseError(8, "type index out of bounds")
      }
      // `resource.drop` is allowed for both local resource types and imported
      // `(sub resource)` types (which we currently model as None).
      match type_table[tyidx] {
        Some(ResourceType(_, _, _, _)) => ()
        None => ()
        Some(_) => raise SectionParseError(8, "not a resource type")
      }
    }
    TaskReturn(result, opts) => {
      let options = check_canon_options(opts)
      if result is Some(ty) {
        validate_valtype(ty, type_table)
      }
      if options.memory is Some(memory) {
        if memory < 0 || memory >= core_memory_types.length() {
          raise InvalidCoreMemoryIndex(memory)
        }
      } else if functype_async_lift_needs_memory(
          { is_async: true, params: [], result, },
          type_table,
        ) {
        raise MissingCanonOption("memory")
      }
      for opt in opts {
        match opt {
          Async => raise CanonOptionNotAllowed("async")
          Callback(_) => raise CanonOptionNotAllowed("callback")
          PostReturn(_) => raise CanonOptionNotAllowed("post-return")
          Realloc(_) => raise CanonOptionNotAllowed("realloc")
          _ => ()
        }
      }
    }
    WaitableSetWait(_, mem) | WaitableSetPoll(_, mem) =>
      if mem < 0 || mem >= counts.core_memory {
        raise InvalidCoreMemoryIndex(mem)
      }
    ThreadNewIndirect(ty, tbl) => {
      if ty < 0 || ty >= counts.core_type {
        raise InvalidCoreTypeIndex(ty)
      }
      if tbl < 0 || tbl >= counts.core_table {
        raise InvalidCoreTableIndex(tbl)
      }
    }
    ErrorContextNew(opts) | ErrorContextDebugMessage(opts) => {
      let options = check_canon_options(opts)
      options.validate_indices(
        core_memory_types.length(),
        core_func_types.length(),
      )
    }
    StreamNew(ty)
    | StreamDropReadable(ty)
    | StreamDropWritable(ty)
    | StreamCancelRead(ty, _)
    | StreamCancelWrite(ty, _)
    | FutureNew(ty)
    | FutureDropReadable(ty)
    | FutureDropWritable(ty)
    | FutureCancelRead(ty, _)
    | FutureCancelWrite(ty, _) => check_typeidx(ty, type_bound)
    StreamRead(ty, opts)
    | StreamWrite(ty, opts)
    | FutureRead(ty, opts)
    | FutureWrite(ty, opts) => {
      check_typeidx(ty, type_bound)
      let options = check_canon_options(opts)
      options.validate_indices(
        core_memory_types.length(),
        core_func_types.length(),
      )
    }
    _ => ()
  }
}

///|
fn functype_needs_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // Canonical ABI uses linear memory when:
  // - any param/result type itself needs memory (e.g. string/list), or
  // - the flattened parameter list is too large (>16), or
  // - the result can't be represented as a single core value.
  let mut param_count = 0
  for p in ft.params {
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  match ft.result {
    None => false
    Some(r) =>
      match core_valtypes_for_component_valtype(r, type_table) {
        None => true
        Some(ts) => ts.length() != 1
      }
  }
}

///|
fn functype_params_need_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  let mut param_count = 0
  for p in ft.params {
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  false
}

///|
fn functype_async_lift_needs_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  if functype_params_need_memory(ft, type_table) {
    return true
  }
  match ft.result {
    None => false
    Some(r) =>
      match core_valtypes_for_component_valtype(r, type_table) {
        None => true
        Some(ts) => ts.length() > 16
      }
  }
}

///|
fn valtype_contains_list_or_string(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Unit],
) -> Bool {
  match ty {
    Prim(String) => true
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() || visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, ())
        let found = match type_table[idx] {
          None => false
          Some(td) =>
            match td {
              DefValType(String) | List(_) | MapType(_, _) => true
              DefValType(_)
              | Flags(_)
              | Enum(_)
              | Own(_)
              | Borrow(_)
              | ResourceType(_, _, _, _)
              | Stream(_)
              | Future(_)
              | InstanceTypeEmpty => false
              FixedList(element, _) =>
                valtype_contains_list_or_string(element, type_table, visiting)
              Record(fields) => {
                let mut any = false
                for field in fields {
                  if valtype_contains_list_or_string(
                      field.ty,
                      type_table,
                      visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Variant(cases) => {
                let mut any = false
                for variant_case in cases {
                  if variant_case.ty is Some(case_ty) &&
                    valtype_contains_list_or_string(
                      case_ty, type_table, visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Tuple(types) => {
                let mut any = false
                for element in types {
                  if valtype_contains_list_or_string(
                      element, type_table, visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Option(inner) =>
                valtype_contains_list_or_string(inner, type_table, visiting)
              Result(ok, err) => {
                let ok_has = match ok {
                  Some(inner) =>
                    valtype_contains_list_or_string(inner, type_table, visiting)
                  None => false
                }
                let err_has = match err {
                  Some(inner) =>
                    valtype_contains_list_or_string(inner, type_table, visiting)
                  None => false
                }
                ok_has || err_has
              }
              FuncType(_) | ComponentType(_) | InstanceType(_) => false
            }
        }
        visiting.remove(idx) |> ignore
        found
      }
  }
}

///|
fn functype_needs_realloc_for_lift(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // For canon lift, `realloc` is required when the wrapper must allocate/write
  // linear memory to pass params (strings/lists or indirect args).
  let mut param_count = 0
  for p in ft.params {
    if valtype_contains_list_or_string(p.ty, type_table, Map([])) {
      return true
    }
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  // Results are lifted from memory written by the core callee. Reading a
  // string/list result needs `memory`, but does not allocate through the
  // component's realloc function.
  false
}

///|
fn functype_needs_realloc_for_lower(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // Canon lower reads parameters already written by the core caller, so
  // dynamic parameters only require `memory`. A dynamic result is written
  // back into that memory and therefore requires the supplied allocator.
  match ft.result {
    Some(result_ty) =>
      valtype_contains_list_or_string(result_ty, type_table, Map([]))
    None => false
  }
}
