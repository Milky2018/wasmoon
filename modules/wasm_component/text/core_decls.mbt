///|
/// Section 1 (`core:module`), Section 2 (`core:instance`), and `(core ...)`
/// declaration dispatch.

///|
fn parse_core_module_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 2)
  let mut cursor = if name_opt is Some(_) { 3 } else { 2 }
  let export_names : Array[String] = []
  while cursor < field.length() {
    if field[cursor] is List([Atom("export"), export_expr]) {
      export_names.push(parse_name_text(export_expr, "core module export name"))
      cursor += 1
      continue
    }
    break
  }
  if cursor < field.length() &&
    field[cursor] is List([Atom("import"), import_name]) {
    let desc : Array[SExpr] = [Atom("core"), Atom("module")]
    if name_opt is Some(name) {
      desc.push(Atom(name))
    }
    for i in (cursor + 1)..<field.length() {
      desc.push(field[i])
    }
    let idx = state.core_module_space.next
    parse_import([Atom("import"), import_name, List(desc)], state)
    let mod_sort : @model.Sort = Core(@model.CORE_SORT_MODULE)
    for export_name in export_names {
      push_export_decl(state, {
        name: Plain(@utf8.encode(export_name)),
        attributes: [],
        sortidx: { sort: mod_sort, idx, },
        desc: None,
      })
      finalize_export(state, mod_sort, None)
    }
    return
  }

  let module_items : Array[SExpr] = [Atom("module")]
  for i in cursor..<field.length() {
    let item = field[i]
    if item is List(items) && items.length() == 2 && items[0] is Atom("export") {
      export_names.push(parse_name_text(items[1], "core module export name"))
      continue
    }
    module_items.push(item)
  }
  let module_text = sexpr_to_wat(List(module_items))
  let mod = @wat.parse(module_text) catch {
    e => raise ParseError("failed to parse core module: \{e}")
  }
  let bytes = @core_encoder.encode_bytes(mod)
  push_section(state, CoreModule(bytes))
  let idx = state.core_module_space.register(name_opt)
  let mod_sort : @model.Sort = Core(@model.CORE_SORT_MODULE)
  for export_name in export_names {
    push_export_decl(state, {
      name: Plain(@utf8.encode(export_name)),
      attributes: [],
      sortidx: { sort: mod_sort, idx, },
      desc: None,
    })
    finalize_export(state, mod_sort, None)
  }
}

///|
fn parse_core_sort_ref(
  expr : SExpr,
  state : ComponentBuildState,
) -> ResolvedSortRef raise ComponentTextError {
  let items = if expr is List(items) {
    items
  } else {
    raise Unsupported("core instantiate arg must be a list")
  }
  if items.length() > 1 && items[0] is Atom("core") {
    let unwrapped : Array[SExpr] = []
    for i in 1..<items.length() {
      unwrapped.push(items[i])
    }
    return parse_core_sort_ref(List(unwrapped), state)
  }
  if items.length() < 2 {
    raise Unsupported("core instantiate arg is incomplete")
  }
  let kind_name = if items[0] is Atom(name) {
    name
  } else {
    raise Unsupported("core instantiate arg sort must be an atom")
  }
  let kind = if parse_core_sort_kind(kind_name) is Some(kind) {
    kind
  } else {
    raise Unsupported("unsupported core instantiate sort '\{kind_name}'")
  }
  let sort : @model.Sort = Core(kind)

  if kind == @model.CORE_SORT_INSTANCE {
    if items.length() == 2 && items[1] is Atom(_) {
      let idx = resolve_reference(
        items[1],
        state.core_instance_space.names,
        "core instance",
      )
      return { sortidx: { sort, idx, }, }
    }
    let exports : Array[@model.CoreInlineExport] = []
    for i in 1..<items.length() {
      let export_item = if items[i] is List(export_expr) {
        export_expr
      } else {
        raise Unsupported("core inline instance export must be a list")
      }
      if export_item.length() != 3 || !(export_item[0] is Atom("export")) {
        raise Unsupported(
          "core inline instance export must be `(export <name> <ref>)`",
        )
      }
      let export_name = parse_name_text(
        export_item[1],
        "core inline export name",
      )
      let export_ref = parse_core_sort_ref(export_item[2], state)
      exports.push({ name: export_name, sortidx: export_ref.sortidx, })
    }
    let core_instance_idx = state.core_instance_space.reserve()
    push_section(state, CoreInstance([{ expr: InlineExports(exports), }]))
    return { sortidx: { sort, idx: core_instance_idx, }, }
  }

  if kind == @model.CORE_SORT_MODULE {
    if items.length() == 2 {
      let idx = resolve_core_module_reference(items[1], state)
      return { sortidx: { sort, idx, }, }
    }
    if items.length() == 3 {
      let export_name = parse_name_text(items[2], "core module export name")
      let idx = if items[1] is Atom(ref_name) && ref_name.has_prefix("$") {
        if lookup_named_index(state.core_instance_space.names, ref_name)
          is Some(core_instance_idx) {
          parse_core_alias_binding(
            state,
            @model.CORE_SORT_MODULE,
            core_instance_idx,
            export_name,
            None,
          )
        } else if lookup_named_index(state.instance_space.names, ref_name)
          is Some(instance_idx) {
          let alias_idx = allocate_alias_index(state, sort, None)
          push_section(
            state,
            Alias([{ sort, target: Export(instance_idx, export_name), }]),
          )
          alias_idx
        } else {
          let core_instance_idx = resolve_reference(
            items[1],
            state.core_instance_space.names,
            "core instance",
          )
          parse_core_alias_binding(
            state,
            @model.CORE_SORT_MODULE,
            core_instance_idx,
            export_name,
            None,
          )
        }
      } else {
        let core_instance_idx = resolve_reference(
          items[1],
          state.core_instance_space.names,
          "core instance",
        )
        parse_core_alias_binding(
          state,
          @model.CORE_SORT_MODULE,
          core_instance_idx,
          export_name,
          None,
        )
      }
      return { sortidx: { sort, idx, }, }
    }
    raise Unsupported(
      "core module ref must be `(module <idx-or-id>)` or `(module <instance> <export>)`",
    )
  }

  guard alias_space(state, sort) is Some((space, context)) else {
    raise Unsupported("unsupported core sort reference '\{kind_name}'")
  }
  if items.length() == 2 {
    let idx = if kind == @model.CORE_SORT_TYPE {
      resolve_core_type_reference(items[1], state)
    } else {
      resolve_reference(items[1], space.names, context)
    }
    return { sortidx: { sort, idx, }, }
  }
  if items.length() == 3 {
    let instance_idx = resolve_reference(
      items[1],
      state.core_instance_space.names,
      "core instance",
    )
    let export_name = parse_name_text(items[2], "\{kind_name} export name")
    let idx = parse_core_alias_binding(
      state,
      kind,
      instance_idx,
      export_name,
      None,
    )
    return { sortidx: { sort, idx, }, }
  }
  raise Unsupported(
    "core \{kind_name} ref must be `(\{kind_name} <idx-or-id>)` or `(\{kind_name} <instance> <export>)`",
  )
}

///|
fn parse_core_instantiate_arg(
  arg_expr : SExpr,
  state : ComponentBuildState,
) -> @model.CoreInstantiateArg raise ComponentTextError {
  let arg = if arg_expr is List(items) {
    items
  } else {
    raise Unsupported("core instantiate arg must be a list")
  }
  if arg.length() != 3 || !(arg[0] is Atom("with")) {
    raise Unsupported("core instantiate arg must be `(with <name> <ref>)`")
  }
  let name = parse_name_text(arg[1], "core instantiate import name")
  let sort_ref = parse_core_sort_ref(arg[2], state)
  { name, sortidx: sort_ref.sortidx, }
}

///|
fn parse_core_instance_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 2)
  let expr_index = if name_opt is Some(_) { 3 } else { 2 }
  if expr_index >= field.length() {
    push_section(state, CoreInstance([{ expr: InlineExports([]), }]))
    state.core_instance_space.register(name_opt) |> ignore
    return
  }
  let expr = if field[expr_index] is List(items) {
    items
  } else {
    raise Unsupported("core instance expression must be a list")
  }

  if expr.length() >= 2 && expr[0] is Atom("instantiate") {
    let module_ref = if expr[1] is List(_) {
      expr[1]
    } else {
      List([Atom("module"), expr[1]])
    }
    let sort_ref = parse_core_sort_ref(module_ref, state)
    if sort_ref.sortidx.sort != Core(@model.CORE_SORT_MODULE) {
      raise Unsupported("core instantiate expects a core module reference")
    }
    let module_idx = sort_ref.sortidx.idx
    let args : Array[@model.CoreInstantiateArg] = []
    for i in 2..<expr.length() {
      args.push(parse_core_instantiate_arg(expr[i], state))
    }
    push_section(
      state,
      CoreInstance([{ expr: Instantiate(module_idx, args), }]),
    )
    state.core_instance_space.register(name_opt) |> ignore
    return
  }

  let inline_items : Array[SExpr] = []
  if !expr.is_empty() &&
    expr[0] is Atom("instance") &&
    field.length() == expr_index + 1 {
    for i in 1..<expr.length() {
      inline_items.push(expr[i])
    }
  } else {
    for i in expr_index..<field.length() {
      inline_items.push(field[i])
    }
  }

  let exports : Array[@model.CoreInlineExport] = []
  for item in inline_items {
    let export_item = if item is List(export_expr) {
      export_expr
    } else {
      raise Unsupported("core inline export must be a list")
    }
    if export_item.length() < 2 || !(export_item[0] is Atom("export")) {
      raise Unsupported("unsupported core instance expression")
    }
    let export_name = parse_name_text(export_item[1], "core inline export name")
    if export_item.length() == 2 {
      exports.push({
        name: export_name,
        sortidx: { sort: Core(@model.CORE_SORT_FUNC), idx: 0, },
      })
      continue
    }
    if export_item.length() != 3 {
      raise Unsupported("core inline export must be `(export <name> <ref>)`")
    }
    let sort_ref = parse_core_sort_ref(export_item[2], state)
    exports.push({ name: export_name, sortidx: sort_ref.sortidx, })
  }

  push_section(state, CoreInstance([{ expr: InlineExports(exports), }]))
  state.core_instance_space.register(name_opt) |> ignore
}

///|
fn parse_core_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise Unsupported("empty core declaration")
  }
  match field[1] {
    Atom("module") => parse_core_module_field(field, state)
    Atom("type") => parse_core_type_field(field, state)
    Atom("rec") => parse_core_rec_field(field, state)
    Atom("instance") => parse_core_instance_field(field, state)
    Atom("func") => parse_core_func_field(field, state)
    _ => raise Unsupported("unsupported core declaration")
  }
}
