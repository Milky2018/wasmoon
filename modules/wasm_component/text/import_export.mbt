///|
/// Section 10 (`import`), Section 11 (`export`), and `(func ...)` declarations.

///|
fn push_export_decl(state : ComponentBuildState, ex : @model.Export) -> Unit {
  push_section(state, Export([ex]))
}

///|
fn push_import_decl(state : ComponentBuildState, imp : @model.Import) -> Unit {
  push_section(state, Import([imp]))
}

///|
fn parse_import_func_desc(
  desc : Array[SExpr],
  state : ComponentBuildState,
) -> (String?, Int32) raise ComponentTextError {
  let mut func_name : String? = None
  let mut type_use : Int32? = None
  let filtered : Array[SExpr] = [Atom("func")]

  let mut start = 1
  if parse_optional_identifier(desc, 1) is Some(name) {
    func_name = Some(name)
    filtered.push(Atom(name))
    start = 2
  }
  for i in start..<desc.length() {
    let item = desc[i]
    if item is List(items) && !items.is_empty() && items[0] is Atom("type") {
      type_use = Some(parse_type_use(items, state))
      continue
    }
    filtered.push(item)
  }
  if type_use is Some(idx) {
    return (func_name, idx)
  }
  let sig = parse_func_sig(filtered, state)
  (func_name, ensure_func_type(state, sig))
}

///|
fn resolve_value_index_expr(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  match expr {
    List([Atom("value"), ..]) => {
      let sort_ref = parse_component_sort_ref(expr, state)
      guard sort_ref.sortidx.sort is Value else {
        raise Unsupported("expected value reference")
      }
      sort_ref.sortidx.idx
    }
    _ => resolve_reference(expr, state.value_space.names, "value")
  }
}

///|
fn parse_import(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise Unsupported("import form currently expects exactly one descriptor")
  }
  let import_id_opt = parse_optional_identifier(field, 1)
  let name_index = if import_id_opt is Some(_) { 2 } else { 1 }
  if name_index >= field.length() {
    raise Unsupported("import form currently expects exactly one descriptor")
  }
  let name : @model.ImportName = Plain(
    @utf8.encode(parse_name_text(field[name_index], "import name")),
  )
  let (attributes, desc_index) = parse_name_attributes(field, name_index + 1)
  if desc_index + 1 < field.length() {
    raise Unsupported("import form currently expects exactly one descriptor")
  }
  let desc = if desc_index >= field.length() {
    [Atom("func")]
  } else if field[desc_index] is List(items) {
    items
  } else {
    raise Unsupported("import descriptor must be a list")
  }
  if desc.is_empty() {
    raise Unsupported("empty import descriptor")
  }
  if desc[0] is Atom("type") {
    let type_name_opt = parse_optional_identifier(desc, 1)
    let bound_index = if type_name_opt is Some(_) { 2 } else { 1 }
    if bound_index >= desc.length() {
      raise Unsupported("type import is missing bound")
    }
    if bound_index + 1 != desc.length() {
      raise Unsupported("type import currently supports one bound")
    }
    let bound = parse_type_bound(desc[bound_index], state)
    push_import_decl(state, { name, attributes, desc: Type(bound), })
    let type_idx = state.type_space.reserve()
    bind_named_index(
      state.type_space.names,
      if type_name_opt is Some(_) {
        type_name_opt
      } else {
        import_id_opt
      },
      type_idx,
    )
    return
  }
  if desc[0] is Atom("value") {
    let (val_name_opt, bound_index) = parse_value_desc_optional_id(desc)
    if bound_index + 1 != desc.length() {
      raise Unsupported("value import expects `(value [$id] <bound-or-type>)`")
    }
    let val_bound : @model.ValueBound = if desc[bound_index]
      is List([Atom("eq"), target]) {
      Eq(resolve_value_index_expr(target, state))
    } else {
      Type(parse_valtype(desc[bound_index], state))
    }
    push_import_decl(state, { name, attributes, desc: Value(val_bound), })
    let val_idx = state.value_space.reserve()
    bind_named_index(
      state.value_space.names,
      if val_name_opt is Some(_) {
        val_name_opt
      } else {
        import_id_opt
      },
      val_idx,
    )
    return
  }
  if desc[0] is Atom("func") {
    let (func_name, type_idx) = parse_import_func_desc(desc, state)
    push_import_decl(state, { name, attributes, desc: FuncType(type_idx), })
    let func_idx = state.func_space.reserve()
    bind_named_index(
      state.func_space.names,
      if func_name is Some(_) {
        func_name
      } else {
        import_id_opt
      },
      func_idx,
    )
    return
  }
  if desc[0] is Atom("component") || desc[0] is Atom("instance") {
    let is_component = desc[0] is Atom("component")
    let desc_name_opt = parse_optional_identifier(desc, 1)
    let index = if desc_name_opt is Some(_) { 2 } else { 1 }
    let type_idx = if index < desc.length() {
      let type_field = if desc[index] is List(items) {
        items
      } else {
        raise Unsupported("inline import descriptor entries must be lists")
      }
      if !type_field.is_empty() &&
        type_field[0] is Atom("type") &&
        index + 1 == desc.length() {
        parse_type_use(type_field, state)
      } else {
        add_inline_descriptor(desc, index, state, is_component~)
      }
    } else if is_component {
      ensure_empty_component_type(state)
    } else {
      ensure_empty_instance_type(state)
    }
    push_import_decl(state, {
      name,
      attributes,
      desc: if is_component {
        ComponentType(type_idx)
      } else {
        InstanceType(type_idx)
      },
    })
    let space = if is_component {
      state.component_space
    } else {
      state.instance_space
    }
    let item_idx = space.reserve()
    bind_named_index(
      space.names,
      if desc_name_opt is Some(_) {
        desc_name_opt
      } else {
        import_id_opt
      },
      item_idx,
    )
    return
  }
  if desc.length() >= 2 && desc[0] is Atom("core") && desc[1] is Atom("module") {
    let desc_name_opt = parse_optional_identifier(desc, 2)
    let index = if desc_name_opt is Some(_) { 3 } else { 2 }
    let type_idx = if index < desc.length() {
      let first_field = if desc[index] is List(items) {
        items
      } else {
        raise Unsupported("core module import descriptor entries must be lists")
      }
      if !first_field.is_empty() &&
        first_field[0] is Atom("type") &&
        index + 1 == desc.length() {
        parse_core_type_use(first_field, state)
      } else {
        ensure_core_typedef(
          state,
          parse_core_module_typedef(desc, index, state),
        )
      }
    } else {
      ensure_empty_core_module_type(state)
    }
    push_import_decl(state, {
      name,
      attributes,
      desc: CoreModuleType(type_idx),
    })
    let module_idx = state.core_module_space.reserve()
    bind_named_index(
      state.core_module_space.names,
      if desc_name_opt is Some(_) {
        desc_name_opt
      } else {
        import_id_opt
      },
      module_idx,
    )
    return
  }
  raise Unsupported("unsupported import descriptor")
}

///|
fn finalize_export(
  state : ComponentBuildState,
  sort : @model.Sort,
  export_id_opt : String?,
) -> Unit raise ComponentTextError {
  guard alias_space(state, sort) is Some((space, _)) else {
    raise Unsupported(
      match sort {
        Core(_) => "unsupported core export sort"
        _ => "unsupported export sort"
      },
    )
  }
  bind_named_index(space.names, export_id_opt, space.next)
  space.reserve() |> ignore
}

///|
fn parse_func_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 1)
  let mut index = if name_opt is Some(_) { 2 } else { 1 }
  let exports : Array[String] = []
  let sig_items : Array[SExpr] = [Atom("func")]
  if name_opt is Some(name) {
    sig_items.push(Atom(name))
  }
  let mut type_idx_opt : Int32? = None
  let mut canon_items_opt : Array[SExpr]? = None
  let mut import_name_opt : SExpr? = None
  let mut alias_items_opt : Array[SExpr]? = None

  while index < field.length() {
    let item = field[index]
    index += 1
    if item is Atom("async") {
      sig_items.push(item)
      continue
    }
    let list = if item is List(items) {
      items
    } else {
      raise Unsupported("unsupported function declaration item")
    }
    if list.is_empty() {
      raise Unsupported("empty function declaration item")
    }
    if list[0] is Atom("export") {
      if list.length() != 2 {
        raise Unsupported("function export must be `(export <name>)`")
      }
      exports.push(parse_name_text(list[1], "function export name"))
      continue
    }
    if list[0] is Atom("type") {
      type_idx_opt = Some(parse_type_use(list, state))
      continue
    }
    if list[0] is Atom("canon") {
      canon_items_opt = Some(list)
      continue
    }
    if list[0] is Atom("import") {
      if list.length() != 2 {
        raise Unsupported("function import must be `(import <name>)`")
      }
      import_name_opt = Some(list[1])
      continue
    }
    if list[0] is Atom("alias") {
      alias_items_opt = Some(list)
      continue
    }
    sig_items.push(item)
  }

  if import_name_opt is Some(import_name) {
    if canon_items_opt is Some(_) {
      raise Unsupported("imported function cannot contain canonical body")
    }
    let desc : Array[SExpr] = [Atom("func")]
    if name_opt is Some(name) {
      desc.push(Atom(name))
    }
    if type_idx_opt is Some(type_idx) {
      desc.push(List([Atom("type"), Atom(type_idx.to_string())]))
    }
    let start = if name_opt is Some(_) { 2 } else { 1 }
    for i in start..<sig_items.length() {
      desc.push(sig_items[i])
    }
    let func_idx = state.func_space.next
    parse_import([Atom("import"), import_name, List(desc)], state)
    for export_name in exports {
      push_export_decl(state, {
        name: Plain(@utf8.encode(export_name)),
        attributes: [],
        sortidx: { sort: Func, idx: func_idx, },
        desc: None,
      })
      state.func_space.reserve() |> ignore
    }
    return
  }

  if alias_items_opt is Some(alias_items) {
    if canon_items_opt is Some(_) || type_idx_opt is Some(_) {
      raise Unsupported(
        "function alias cannot combine with type/canonical body",
      )
    }
    if alias_items.length() != 4 || !(alias_items[1] is Atom("export")) {
      raise Unsupported(
        "function alias must be `(alias export <instance> <name>)`",
      )
    }
    let instance_idx = resolve_reference(
      alias_items[2],
      state.instance_space.names,
      "instance",
    )
    let export_name = parse_name_text(
      alias_items[3],
      "function alias export name",
    )
    let func_idx = allocate_alias_index(state, Func, name_opt)
    push_section(
      state,
      Alias([{ sort: Func, target: Export(instance_idx, export_name), }]),
    )
    for export_name in exports {
      push_export_decl(state, {
        name: Plain(@utf8.encode(export_name)),
        attributes: [],
        sortidx: { sort: Func, idx: func_idx, },
        desc: None,
      })
      state.func_space.reserve() |> ignore
    }
    return
  }

  let type_idx = match type_idx_opt {
    Some(type_idx) => type_idx
    None => ensure_func_type(state, parse_func_sig(sig_items, state))
  }

  guard canon_items_opt is Some(canon_items) else {
    raise Unsupported(
      "function body currently requires a canonical declaration",
    )
  }
  if canon_items.length() < 2 || !(canon_items[0] is Atom("canon")) {
    raise Unsupported("unsupported canonical declaration")
  }
  if !(canon_items[1] is Atom("lift")) {
    raise Unsupported("only `canon lift` is supported in function declarations")
  }

  let func_idx = state.func_space.register(name_opt)
  push_section(state, Canon([parse_canon_lift(canon_items, state, type_idx)]))

  for export_name in exports {
    push_export_decl(state, {
      name: Plain(@utf8.encode(export_name)),
      attributes: [],
      sortidx: { sort: Func, idx: func_idx, },
      desc: None,
    })
    state.func_space.reserve() |> ignore
  }
}

///|
fn parse_export_ascribed_desc(
  ascribed_expr_opt : SExpr?,
  sort : @model.Sort,
  state : ComponentBuildState,
) -> @model.ExternDesc? raise ComponentTextError {
  guard ascribed_expr_opt is Some(ascribed_expr) else { return None }
  let ascribed = if ascribed_expr is List(items) {
    items
  } else {
    raise Unsupported("export ascribed descriptor must be a list")
  }
  if ascribed.is_empty() {
    raise Unsupported("export ascribed descriptor is empty")
  }
  match sort {
    Func => {
      if !(ascribed[0] is Atom("func")) {
        raise Unsupported("function export ascription must be `(func ...)`")
      }
      let mut type_idx_opt : Int32? = None
      let start = if parse_optional_identifier(ascribed, 1) is Some(_) {
        2
      } else {
        1
      }
      let sig_items : Array[SExpr] = [Atom("func")]
      for i in start..<ascribed.length() {
        let item = ascribed[i]
        if item is List(type_items) &&
          !type_items.is_empty() &&
          type_items[0] is Atom("type") {
          type_idx_opt = Some(parse_type_use(type_items, state))
        } else {
          sig_items.push(item)
        }
      }
      let type_idx = match type_idx_opt {
        Some(type_idx) => type_idx
        None => ensure_func_type(state, parse_func_sig(sig_items, state))
      }
      Some(FuncType(type_idx))
    }
    Component | Instance => {
      let is_component = sort is Component
      if is_component {
        if !(ascribed[0] is Atom("component")) {
          raise Unsupported(
            "component export ascription must be `(component ...)`",
          )
        }
      } else if !(ascribed[0] is Atom("instance")) {
        raise Unsupported("instance export ascription must be `(instance ...)`")
      }
      let name_opt = parse_optional_identifier(ascribed, 1)
      let index = if name_opt is Some(_) { 2 } else { 1 }
      let type_idx = if index < ascribed.length() {
        let type_field = if ascribed[index] is List(items) {
          items
        } else {
          raise Unsupported("ascribed descriptor entries must be lists")
        }
        if !type_field.is_empty() &&
          type_field[0] is Atom("type") &&
          index + 1 == ascribed.length() {
          parse_type_use(type_field, state)
        } else {
          add_inline_descriptor(ascribed, index, state, is_component~)
        }
      } else if is_component {
        ensure_empty_component_type(state)
      } else {
        ensure_empty_instance_type(state)
      }
      Some(
        if is_component {
          ComponentType(type_idx)
        } else {
          InstanceType(type_idx)
        },
      )
    }
    Type => {
      if !(ascribed[0] is Atom("type")) {
        raise Unsupported("type export ascription must be `(type <bound>)`")
      }
      let bound_index = if parse_optional_identifier(ascribed, 1) is Some(_) {
        2
      } else {
        1
      }
      if bound_index >= ascribed.length() ||
        bound_index + 1 != ascribed.length() {
        raise Unsupported("type export ascription must provide one bound")
      }
      Some(Type(parse_type_bound(ascribed[bound_index], state)))
    }
    Core(kind) => {
      if kind == @model.CORE_SORT_MODULE {
        if ascribed.length() < 2 ||
          !(ascribed[0] is Atom("core")) ||
          !(ascribed[1] is Atom("module")) {
          raise Unsupported(
            "core module export ascription must be `(core module ...)`",
          )
        }
        let desc_name_opt = parse_optional_identifier(ascribed, 2)
        let index = if desc_name_opt is Some(_) { 3 } else { 2 }
        let type_idx = if index < ascribed.length() {
          let first_field = if ascribed[index] is List(items) {
            items
          } else {
            raise Unsupported(
              "core module export ascription entries must be lists",
            )
          }
          if !first_field.is_empty() &&
            first_field[0] is Atom("type") &&
            index + 1 == ascribed.length() {
            parse_core_type_use(first_field, state)
          } else {
            ensure_core_typedef(
              state,
              parse_core_module_typedef(ascribed, index, state),
            )
          }
        } else {
          ensure_empty_core_module_type(state)
        }
        return Some(CoreModuleType(type_idx))
      }
      raise Unsupported(
        "core export ascription for sort \{kind} is not supported yet",
      )
    }
    Value => {
      if !(ascribed[0] is Atom("value")) {
        raise Unsupported("value export ascription must be `(value <valtype>)`")
      }
      let (_, bound_index) = parse_value_desc_optional_id(ascribed)
      if bound_index >= ascribed.length() ||
        bound_index + 1 != ascribed.length() {
        raise Unsupported(
          "value export ascription must provide one value bound",
        )
      }
      let val_bound : @model.ValueBound = if ascribed[bound_index]
        is List([Atom("eq"), target]) {
        Eq(resolve_value_index_expr(target, state))
      } else {
        Type(parse_valtype(ascribed[bound_index], state))
      }
      Some(Value(val_bound))
    }
  }
}

///|
fn project_export_chain(
  state : ComponentBuildState,
  desc : Array[SExpr],
  start_instance_pos : Int32,
  final_sort : @model.Sort,
  context : String,
) -> Int32 raise ComponentTextError {
  let mut current_instance_idx = resolve_reference(
    unwrap_sort_index_expr(desc[start_instance_pos], "instance"),
    state.instance_space.names,
    "instance",
  )
  let mut resolved_idx = -1
  for i in (start_instance_pos + 1)..<desc.length() {
    let export_name = parse_name_text(desc[i], "\{context} export name")
    let is_last = i + 1 == desc.length()
    let alias_sort : @model.Sort = if is_last { final_sort } else { Instance }
    let alias_idx = allocate_alias_index(state, alias_sort, None)
    push_section(
      state,
      Alias([
        { sort: alias_sort, target: Export(current_instance_idx, export_name), },
      ]),
    )
    current_instance_idx = alias_idx
    if is_last {
      resolved_idx = alias_idx
    }
  }
  if resolved_idx < 0 {
    raise Unsupported("invalid \{context} export projection")
  }
  resolved_idx
}

///|
fn parse_export_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise Unsupported(
      "export form expects `(export <name> <desc> [<ascribed>])`",
    )
  }
  let export_id_opt = parse_optional_identifier(field, 1)
  let name_index = if export_id_opt is Some(_) { 2 } else { 1 }
  if name_index >= field.length() {
    raise Unsupported("export form is missing a name")
  }
  let name : @model.ExportName = Plain(
    @utf8.encode(parse_name_text(field[name_index], "export name")),
  )
  let (attributes, desc_index) = parse_name_attributes(field, name_index + 1)
  if desc_index + 1 < field.length() - 1 {
    raise Unsupported(
      "export form expects `(export <name> <desc> [<ascribed>])`",
    )
  }
  if desc_index >= field.length() {
    let implicit_target : (@model.Sort, Int32)? = if state.component_space.next >
      0 {
      Some((Component, state.component_space.next - 1))
    } else if state.instance_space.next > 0 {
      Some((Instance, state.instance_space.next - 1))
    } else if state.func_space.next > 0 {
      Some((Func, state.func_space.next - 1))
    } else if state.type_space.next > 0 {
      Some((Type, state.type_space.next - 1))
    } else if state.core_module_space.next > 0 {
      Some((Core(@model.CORE_SORT_MODULE), state.core_module_space.next - 1))
    } else {
      None
    }
    let (sort, idx) : (@model.Sort, Int32) = match implicit_target {
      Some(pair) => pair
      None => {
        push_nested_component(state, @encoder.encode_component_sections([]))
        (Component, state.component_space.reserve())
      }
    }
    push_export_decl(state, {
      name,
      attributes,
      sortidx: { sort, idx, },
      desc: None,
    })
    finalize_export(state, sort, export_id_opt)
    return
  }

  let desc = if field[desc_index] is List(items) {
    items
  } else {
    raise Unsupported("export descriptor must be a list")
  }
  let ascribed_expr_opt = if desc_index + 1 < field.length() {
    Some(field[desc_index + 1])
  } else {
    None
  }
  if desc.length() < 2 {
    raise Unsupported("export descriptor is incomplete")
  }

  if desc[0] is Atom("func") ||
    desc[0] is Atom("component") ||
    desc[0] is Atom("instance") ||
    desc[0] is Atom("type") ||
    desc[0] is Atom("value") {
    let (sort, context) : (@model.Sort, String) = if desc[0] is Atom("func") {
      (Func, "function")
    } else if desc[0] is Atom("component") {
      (Component, "component")
    } else if desc[0] is Atom("instance") {
      (Instance, "instance")
    } else if desc[0] is Atom("type") {
      (Type, "type")
    } else {
      (Value, "value")
    }
    let idx = if desc.length() == 2 {
      resolve_alias_sort_index(desc[1], state, sort)
    } else {
      project_export_chain(state, desc, 1, sort, context)
    }
    push_export_decl(state, {
      name,
      attributes,
      sortidx: { sort, idx, },
      desc: parse_export_ascribed_desc(ascribed_expr_opt, sort, state),
    })
    finalize_export(state, sort, export_id_opt)
    return
  }

  if desc[0] is Atom("core") {
    if desc.length() < 3 {
      raise Unsupported("core export descriptor is incomplete")
    }
    let core_kind = match desc[1] {
      Atom(kind_name) =>
        match parse_core_sort_kind(kind_name) {
          Some(k) if k != @model.CORE_SORT_INSTANCE => k
          _ => raise Unsupported("unsupported core export descriptor")
        }
      _ => raise Unsupported("unsupported core export descriptor")
    }
    let sort : @model.Sort = Core(core_kind)
    let idx = if desc.length() == 3 {
      resolve_alias_sort_index(desc[2], state, sort)
    } else {
      project_export_chain(state, desc, 2, sort, "core")
    }
    push_export_decl(state, {
      name,
      attributes,
      sortidx: { sort, idx, },
      desc: parse_export_ascribed_desc(ascribed_expr_opt, sort, state),
    })
    finalize_export(state, sort, export_id_opt)
    return
  }
  raise Unsupported("unsupported export descriptor")
}
