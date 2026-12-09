///|
/// Section 8 (`canon`) canonical ABI options and canonical declarations.

///|
fn parse_core_func_ref(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if expr is Atom(_) {
    return resolve_reference(expr, state.core_func_space.names, "core func")
  }
  let items = if expr is List(items) {
    items
  } else {
    raise Unsupported("expected `(core func <instance> <export>)`")
  }
  let mut start = 0
  if items.length() >= 2 && items[0] is Atom("core") && items[1] is Atom("func") {
    start = 2
  } else if items.length() >= 1 && items[0] is Atom("func") {
    start = 1
  } else {
    raise Unsupported("unsupported function reference")
  }
  if start + 1 == items.length() {
    return resolve_reference(
      items[start],
      state.core_func_space.names,
      "core func",
    )
  }
  if start + 2 != items.length() {
    raise Unsupported(
      "function reference must be `<func>` or `<instance> <export>`",
    )
  }
  let instance_idx = resolve_reference(
    items[start],
    state.core_instance_space.names,
    "core instance",
  )
  let export_name = parse_name_text(items[start + 1], "core export name")
  parse_core_alias_binding(
    state,
    @model.CORE_SORT_FUNC,
    instance_idx,
    export_name,
    None,
  )
}

///|
fn parse_core_reference(
  expr : SExpr,
  state : ComponentBuildState,
  expected_kind : Int32,
) -> Int32 raise ComponentTextError {
  guard alias_space(state, Core(expected_kind)) is Some((space, context)) else {
    raise Unsupported("unsupported core reference kind \{expected_kind}")
  }
  if expr is Atom(_) {
    return match expected_kind {
      @model.CORE_SORT_TYPE => resolve_core_type_reference(expr, state)
      @model.CORE_SORT_MODULE => resolve_core_module_reference(expr, state)
      _ => resolve_reference(expr, space.names, context)
    }
  }
  let sort_ref = parse_core_sort_ref(expr, state)
  if sort_ref.sortidx.sort != Core(expected_kind) {
    raise Unsupported("expected \{context} reference")
  }
  sort_ref.sortidx.idx
}

///|
fn parse_core_func_ref_expr(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if expr is Atom(_) {
    resolve_reference(expr, state.core_func_space.names, "core func")
  } else {
    parse_core_func_ref(expr, state)
  }
}

///|
fn parse_component_func_ref(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if expr is Atom(_) {
    return resolve_reference(expr, state.func_space.names, "function")
  }
  let sort_ref = parse_component_sort_ref(expr, state)
  if !(sort_ref.sortidx.sort is Func) {
    raise Unsupported("expected component function reference")
  }
  sort_ref.sortidx.idx
}

///|
fn parse_component_type_ref(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if expr is List(items) && items.length() >= 2 && items[0] is Atom("type") {
    if items.length() == 2 {
      return resolve_type_reference(items[1], state)
    }
    let sort_ref = parse_component_sort_ref(expr, state)
    if !(sort_ref.sortidx.sort is Type) {
      raise Unsupported("expected component type reference")
    }
    return sort_ref.sortidx.idx
  }
  resolve_type_reference(expr, state)
}

///|
fn parse_canon_memory_option(
  items : Array[SExpr],
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if items.length() == 2 {
    parse_core_reference(items[1], state, @model.CORE_SORT_MEMORY)
  } else if items.length() == 3 {
    let instance = resolve_reference(
      items[1],
      state.core_instance_space.names,
      "core instance",
    )
    let name = parse_name_text(items[2], "memory export name")
    parse_core_alias_binding(
      state,
      @model.CORE_SORT_MEMORY,
      instance,
      name,
      None,
    )
  } else {
    raise Unsupported("memory option must be `(memory <memory-ref>)`")
  }
}

///|
fn parse_canon_option(
  option_expr : SExpr,
  state : ComponentBuildState,
) -> @model.CanonOpt raise ComponentTextError {
  if option_expr is Atom(atom_name) {
    return match atom_name {
      "string-encoding=utf8" => StringEncoding(Utf8)
      "string-encoding=utf16" => StringEncoding(Utf16)
      "string-encoding=latin1+utf16" => StringEncoding(Latin1Utf16)
      "async" => Async
      "gc" => Gc
      _ => raise Unsupported("unsupported canonical option")
    }
  }
  let option_items = if option_expr is List(items) {
    items
  } else {
    raise Unsupported("unsupported canonical option")
  }
  if option_items.is_empty() {
    raise Unsupported("empty canonical option")
  }
  if option_items[0] is Atom("memory") {
    return Memory(parse_canon_memory_option(option_items, state))
  }
  if option_items[0] is Atom("realloc") {
    if option_items.length() != 2 && option_items.length() != 3 {
      raise Unsupported("realloc option must be `(realloc <core-func-ref>)`")
    }
    let func_idx = if option_items.length() == 2 {
      parse_core_func_ref_expr(option_items[1], state)
    } else {
      let instance_idx = resolve_reference(
        option_items[1],
        state.core_instance_space.names,
        "core instance",
      )
      let export_name = parse_name_text(option_items[2], "realloc export name")
      parse_core_alias_binding(
        state,
        @model.CORE_SORT_FUNC,
        instance_idx,
        export_name,
        None,
      )
    }
    return Realloc(func_idx)
  }
  if option_items[0] is Atom("post-return") {
    if option_items.length() != 2 && option_items.length() != 3 {
      raise Unsupported(
        "post-return option must be `(post-return <core-func-ref>)`",
      )
    }
    let func_idx = if option_items.length() == 2 {
      parse_core_func_ref_expr(option_items[1], state)
    } else {
      let instance_idx = resolve_reference(
        option_items[1],
        state.core_instance_space.names,
        "core instance",
      )
      let export_name = parse_name_text(
        option_items[2],
        "post-return export name",
      )
      parse_core_alias_binding(
        state,
        @model.CORE_SORT_FUNC,
        instance_idx,
        export_name,
        None,
      )
    }
    return PostReturn(func_idx)
  }
  if option_items[0] is Atom("callback") {
    if option_items.length() != 2 &&
      !(option_items.length() == 3 && option_items[2] is Str(_, _)) {
      raise Unsupported("callback option must be `(callback <core-func-ref>)`")
    }
    let func_idx = if option_items.length() == 2 {
      parse_core_func_ref_expr(option_items[1], state)
    } else {
      let instance_idx = resolve_reference(
        option_items[1],
        state.core_instance_space.names,
        "core instance",
      )
      let export_name = parse_name_text(option_items[2], "callback export name")
      parse_core_alias_binding(
        state,
        @model.CORE_SORT_FUNC,
        instance_idx,
        export_name,
        None,
      )
    }
    return Callback(func_idx)
  }
  if option_items[0] is Atom("core-type") {
    if option_items.length() != 2 {
      raise Unsupported(
        "core-type option must be `(core-type <core-type-ref>)`",
      )
    }
    return CoreType(
      parse_core_reference(option_items[1], state, @model.CORE_SORT_TYPE),
    )
  }
  if option_items.length() == 1 && option_items[0] is Atom(single_name) {
    return parse_canon_option(Atom(single_name), state)
  }
  raise Unsupported("unsupported canonical option")
}

///|
fn parse_canon_options(
  canon_items : Array[SExpr],
  start : Int32,
  end_exclusive : Int32,
  state : ComponentBuildState,
) -> Array[@model.CanonOpt] raise ComponentTextError {
  let opts : Array[@model.CanonOpt] = []
  for i in start..<end_exclusive {
    opts.push(parse_canon_option(canon_items[i], state))
  }
  opts
}

///|
fn parse_canon_lift(
  canon_items : Array[SExpr],
  state : ComponentBuildState,
  type_idx : Int32,
) -> @model.Canon raise ComponentTextError {
  if canon_items.length() < 3 {
    raise Unsupported("`canon lift` requires a core function reference")
  }
  let core_func_idx = parse_core_func_ref(canon_items[2], state)
  let opts = parse_canon_options(canon_items, 3, canon_items.length(), state)
  Lift(core_func_idx, opts, type_idx)
}

///|
fn parse_canon_lower(
  canon_items : Array[SExpr],
  state : ComponentBuildState,
  options_end : Int32,
) -> @model.Canon raise ComponentTextError {
  if canon_items.length() < 3 {
    raise Unsupported("`canon lower` requires a function reference")
  }
  let func_idx = parse_component_func_ref(canon_items[2], state)
  let opts = parse_canon_options(canon_items, 3, options_end, state)
  Lower(func_idx, opts)
}

///|
fn parse_canon_result(
  result_field : SExpr,
  state : ComponentBuildState,
) -> @model.ValType? raise ComponentTextError {
  let result_items = if result_field is List(items) {
    items
  } else {
    raise Unsupported("task.return result must be a list")
  }
  if result_items.is_empty() || !(result_items[0] is Atom("result")) {
    raise Unsupported("task.return result must be `(result [<valtype>])`")
  }
  let value_index = if result_items.length() >= 3 &&
    parse_optional_identifier(result_items, 1) is Some(_) {
    2
  } else {
    1
  }
  if value_index >= result_items.length() {
    return None
  }
  if value_index + 1 != result_items.length() {
    raise Unsupported("task.return supports at most one result value type")
  }
  Some(parse_valtype(result_items[value_index], state))
}

///|
fn parse_canon_cancellable_flag(expr : SExpr) -> Bool raise ComponentTextError {
  if expr is Atom("cancellable") {
    return true
  }
  raise Unsupported("canonical flag must be `cancellable`")
}

///|
fn parse_canon_async_flag(expr : SExpr) -> Bool raise ComponentTextError {
  if expr is Atom("async") {
    return true
  }
  raise Unsupported("canonical flag must be `async`")
}

///|
fn parse_trailing_core_func_target(
  canon_items : Array[SExpr],
  allow_target : Bool,
) -> (Int32, String?) raise ComponentTextError {
  if !allow_target || canon_items.length() < 3 {
    return (canon_items.length(), None)
  }
  let last = canon_items[canon_items.length() - 1]
  let target_items = if last is List(items) {
    items
  } else {
    return (canon_items.length(), None)
  }
  if target_items.length() < 2 ||
    !(target_items[0] is Atom("core")) ||
    !(target_items[1] is Atom("func")) {
    return (canon_items.length(), None)
  }
  let name_opt = parse_optional_identifier(target_items, 2)
  let expected_length = if name_opt is Some(_) { 3 } else { 2 }
  if target_items.length() != expected_length {
    raise Unsupported(
      "canonical core function target must be `(core func [$id])`",
    )
  }
  (canon_items.length() - 1, name_opt)
}

///|
fn parse_canon_waitable_set_op(
  op_name : String,
  canon_items : Array[SExpr],
  decl_end : Int32,
  state : ComponentBuildState,
) -> @model.Canon raise ComponentTextError {
  let mut cancellable = false
  let mut memory_idx_opt : Int32? = None
  for i in 2..<decl_end {
    let arg = canon_items[i]
    if arg is Atom(_) {
      cancellable = parse_canon_cancellable_flag(arg)
      continue
    }
    let arg_items = if arg is List(items) {
      items
    } else {
      raise Unsupported("unsupported waitable-set option")
    }
    if !arg_items.is_empty() && arg_items[0] is Atom("memory") {
      memory_idx_opt = Some(parse_canon_memory_option(arg_items, state))
      continue
    }
    raise Unsupported("unsupported waitable-set option")
  }
  guard memory_idx_opt is Some(memory_idx) else {
    raise Unsupported("\{op_name} requires a memory option")
  }
  if op_name == "waitable-set.wait" {
    WaitableSetWait(cancellable, memory_idx)
  } else {
    WaitableSetPoll(cancellable, memory_idx)
  }
}

///|
fn parse_canon_thread_flag_op(
  op_name : String,
  canon_items : Array[SExpr],
  decl_end : Int32,
) -> @model.Canon raise ComponentTextError {
  let flag = if decl_end == 3 {
    parse_canon_cancellable_flag(canon_items[2])
  } else if decl_end == 2 {
    false
  } else {
    raise Unsupported("\{op_name} accepts at most one flag")
  }
  match op_name {
    "thread.yield" => ThreadYield(flag)
    "thread.yield-to" | "thread.yield-then-resume" =>
      ThreadYieldThenResume(flag)
    "thread.switch-to" | "thread.suspend-then-resume" =>
      ThreadSuspendThenResume(flag)
    "thread.suspend-then-promote" => ThreadSuspendThenPromote(flag)
    "thread.yield-then-promote" => ThreadYieldThenPromote(flag)
    _ => ThreadSuspend(flag)
  }
}

///|
fn parse_canon_decl(
  canon_items : Array[SExpr],
  state : ComponentBuildState,
  allow_target : Bool,
) -> (@model.Canon, String?) raise ComponentTextError {
  if canon_items.length() < 2 || !(canon_items[0] is Atom("canon")) {
    raise Unsupported("unsupported canonical declaration")
  }
  let (decl_end, target_name_opt) = parse_trailing_core_func_target(
    canon_items, allow_target,
  )
  let op_name = if canon_items[1] is Atom(name) {
    name
  } else {
    raise Unsupported("canonical operator must be an atom")
  }
  if op_name == "lower" {
    return (parse_canon_lower(canon_items, state, decl_end), target_name_opt)
  }
  let no_arg_canon : @model.Canon? = match op_name {
    "task.cancel" => Some(TaskCancel)
    "subtask.drop" => Some(SubtaskDrop)
    "error-context.drop" => Some(ErrorContextDrop)
    "waitable-set.new" => Some(WaitableSetNew)
    "waitable-set.drop" => Some(WaitableSetDrop)
    "waitable.join" => Some(WaitableJoin)
    "backpressure.inc" => Some(BackpressureInc)
    "backpressure.dec" => Some(BackpressureDec)
    "thread.index" => Some(ThreadIndex)
    "thread.resume-later" => Some(ThreadResumeLater)
    _ => None
  }
  if no_arg_canon is Some(canon) {
    if decl_end != 2 {
      raise Unsupported("\{op_name} does not accept arguments")
    }
    return (canon, target_name_opt)
  }
  let canon : @model.Canon = match op_name {
    "resource.new"
    | "resource.drop"
    | "resource.rep"
    | "stream.new"
    | "stream.drop-readable"
    | "stream.drop-writable"
    | "future.new"
    | "future.drop-readable"
    | "future.drop-writable" => {
      if decl_end != 3 {
        raise Unsupported("\{op_name} must be `(\{op_name} <type-ref>)`")
      }
      let idx = parse_component_type_ref(canon_items[2], state)
      match op_name {
        "resource.new" => ResourceNew(idx)
        "resource.drop" => ResourceDrop(idx)
        "resource.rep" => ResourceRep(idx)
        "stream.new" => StreamNew(idx)
        "stream.drop-readable" => StreamDropReadable(idx)
        "stream.drop-writable" => StreamDropWritable(idx)
        "future.new" => FutureNew(idx)
        "future.drop-readable" => FutureDropReadable(idx)
        _ => FutureDropWritable(idx)
      }
    }
    "subtask.cancel" => {
      let is_async = if decl_end == 3 {
        parse_canon_async_flag(canon_items[2])
      } else if decl_end == 2 {
        false
      } else {
        raise Unsupported("subtask.cancel accepts at most one `async` flag")
      }
      SubtaskCancel(is_async)
    }
    "task.return" => {
      let mut index = 2
      let mut result : @model.ValType? = None
      if index < decl_end &&
        canon_items[index] is List(items) &&
        !items.is_empty() &&
        items[0] is Atom("result") {
        result = parse_canon_result(canon_items[index], state)
        index += 1
      }
      TaskReturn(
        result,
        parse_canon_options(canon_items, index, decl_end, state),
      )
    }
    "context.get" | "context.set" => {
      if decl_end != 4 {
        raise Unsupported(
          "\{op_name} must be `(\{op_name} <corevaltype> <index>)`",
        )
      }
      let vt = parse_context_core_valtype(canon_items[2])
      let idx = parse_u32_literal(canon_items[3], "context index")
      if op_name == "context.get" {
        ContextGet(vt, idx)
      } else {
        ContextSet(vt, idx)
      }
    }
    "error-context.new" | "error-context.debug-message" => {
      let opts = parse_canon_options(canon_items, 2, decl_end, state)
      if op_name == "error-context.new" {
        ErrorContextNew(opts)
      } else {
        ErrorContextDebugMessage(opts)
      }
    }
    "thread.new-indirect" => {
      if decl_end != 4 {
        raise Unsupported(
          "thread.new-indirect must be `(thread.new-indirect <core-type> <core-table>)`",
        )
      }
      let ty = parse_core_reference(
        canon_items[2],
        state,
        @model.CORE_SORT_TYPE,
      )
      let tbl = parse_core_reference(
        canon_items[3],
        state,
        @model.CORE_SORT_TABLE,
      )
      ThreadNewIndirect(ty, tbl)
    }
    "thread.yield"
    | "thread.yield-to"
    | "thread.yield-then-resume"
    | "thread.switch-to"
    | "thread.suspend-then-resume"
    | "thread.suspend-then-promote"
    | "thread.yield-then-promote"
    | "thread.suspend" =>
      parse_canon_thread_flag_op(op_name, canon_items, decl_end)
    "waitable-set.wait" | "waitable-set.poll" =>
      parse_canon_waitable_set_op(op_name, canon_items, decl_end, state)
    "stream.read" | "stream.write" | "future.read" | "future.write" => {
      if decl_end < 3 {
        raise Unsupported("\{op_name} requires a type reference")
      }
      let type_idx = parse_component_type_ref(canon_items[2], state)
      let opts = parse_canon_options(canon_items, 3, decl_end, state)
      match op_name {
        "stream.read" => StreamRead(type_idx, opts)
        "stream.write" => StreamWrite(type_idx, opts)
        "future.read" => FutureRead(type_idx, opts)
        _ => FutureWrite(type_idx, opts)
      }
    }
    "stream.cancel-read"
    | "stream.cancel-write"
    | "future.cancel-read"
    | "future.cancel-write" => {
      if decl_end < 3 || decl_end > 4 {
        raise Unsupported(
          "\{op_name} must be `(\{op_name} <type-ref> [async])`",
        )
      }
      let type_idx = parse_component_type_ref(canon_items[2], state)
      let is_async = if decl_end == 4 {
        parse_canon_async_flag(canon_items[3])
      } else {
        false
      }
      match op_name {
        "stream.cancel-read" => StreamCancelRead(type_idx, is_async)
        "stream.cancel-write" => StreamCancelWrite(type_idx, is_async)
        "future.cancel-read" => FutureCancelRead(type_idx, is_async)
        _ => FutureCancelWrite(type_idx, is_async)
      }
    }
    _ => raise Unsupported("unsupported canonical declaration")
  }
  (canon, target_name_opt)
}

///|
fn parse_core_func_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 2)
  let body_index = if name_opt is Some(_) { 3 } else { 2 }
  if body_index >= field.length() {
    raise Unsupported("core func declaration is missing body")
  }
  if body_index + 1 != field.length() {
    raise Unsupported(
      "core func currently supports exactly one canonical declaration",
    )
  }
  let canon_items = if field[body_index] is List(items) {
    items
  } else {
    raise Unsupported("core func body must be a canonical declaration list")
  }
  if canon_items
    is [Atom("alias"), Atom("core"), Atom("export"), instance, name] {
    let idx = resolve_reference(
      instance,
      state.core_instance_space.names,
      "core instance",
    )
    declare_core_export_alias(
      state,
      @model.CORE_SORT_FUNC,
      idx,
      parse_name_text(name, "core export name"),
      name_opt,
    )
    |> ignore
    return
  }
  let (canon, _target_name_opt) = parse_canon_decl(canon_items, state, false)
  push_section(state, Canon([canon]))
  state.core_func_space.register(name_opt) |> ignore
}

///|
fn parse_canon_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() >= 4 && field[1] is Atom("lift") {
    let func_desc = if field[field.length() - 1] is List(items) {
      items
    } else {
      raise Unsupported("`canon lift` must end with a function descriptor")
    }
    if func_desc.is_empty() || !(func_desc[0] is Atom("func")) {
      raise Unsupported("`canon lift` must end with a function descriptor")
    }
    let (func_name_opt, type_idx) = parse_import_func_desc(func_desc, state)
    let canon_items : Array[SExpr] = []
    for i in 0..<(field.length() - 1) {
      canon_items.push(field[i])
    }
    push_section(state, Canon([parse_canon_lift(canon_items, state, type_idx)]))
    let idx = state.func_space.reserve()
    bind_named_index(state.func_space.names, func_name_opt, idx)
    return
  }
  let (canon, target_name_opt) = parse_canon_decl(field, state, true)
  push_section(state, Canon([canon]))
  state.core_func_space.register(target_name_opt) |> ignore
}
