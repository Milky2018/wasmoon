///|
/// Section 5 (`instance`) declarations and component sort references.

///|
priv struct ResolvedSortRef {
  sortidx : @model.SortIdx
}

///|
fn parse_component_sort_ref(
  expr : SExpr,
  state : ComponentBuildState,
) -> ResolvedSortRef raise ComponentTextError {
  let items = if expr is List(items) {
    items
  } else {
    raise Unsupported("component sort reference must be a list")
  }
  if items.length() < 2 {
    raise Unsupported("component sort reference is incomplete")
  }
  if items[0] is Atom("core") {
    if items.length() < 3 {
      raise Unsupported("core sort reference is incomplete")
    }
    let core_sort = if items[1] is Atom(sort_name) {
      if parse_core_sort_kind(sort_name) is Some(kind) {
        kind
      } else {
        raise Unsupported("unsupported core sort '\{sort_name}'")
      }
    } else {
      raise Unsupported("core sort name must be an atom")
    }
    let sort : @model.Sort = Core(core_sort)
    let idx = if items.length() == 3 {
      match core_sort {
        @model.CORE_SORT_TYPE => resolve_core_type_reference(items[2], state)
        @model.CORE_SORT_MODULE =>
          resolve_core_module_reference(items[2], state)
        _ =>
          match alias_space(state, sort) {
            Some((space, context)) =>
              resolve_reference(items[2], space.names, context)
            None => raise Unsupported("unsupported core sort reference")
          }
      }
    } else {
      project_export_chain(state, items, 2, sort, "core")
    }
    return { sortidx: { sort, idx, }, }
  }

  let sort_name = if items[0] is Atom(sort_name) {
    sort_name
  } else {
    raise Unsupported("sort name must be an atom")
  }
  let sort = if parse_component_sort(sort_name) is Some(s) {
    s
  } else {
    raise Unsupported("unsupported sort reference '\{sort_name}'")
  }
  if items.length() == 2 {
    if sort is Instance && items[1] is List(_) {
      let exports : Array[@model.InlineExport] = []
      for i in 1..<items.length() {
        let export_item = if items[i] is List(export_expr) {
          export_expr
        } else {
          raise Unsupported("instance inline export must be a list")
        }
        if export_item.length() < 3 || !(export_item[0] is Atom("export")) {
          raise Unsupported(
            "instance inline export must be `(export <name> <sort-ref>)`",
          )
        }
        let export_name = parse_name_text(
          export_item[1],
          "instance inline export name",
        )
        let (attributes, ref_index) = parse_name_attributes(export_item, 2)
        if ref_index + 1 != export_item.length() {
          raise Unsupported(
            "instance inline export expects exactly one sort reference",
          )
        }
        let export_ref = parse_component_sort_ref(export_item[ref_index], state)
        exports.push({
          name: export_name,
          attributes,
          sortidx: export_ref.sortidx,
        })
      }
      let instance_idx = state.instance_space.reserve()
      push_section(state, Instance([{ expr: InlineExports(exports), }]))
      return { sortidx: { sort: Instance, idx: instance_idx, }, }
    }
    let idx = match sort {
      Func => resolve_reference(items[1], state.func_space.names, "function")
      Value => resolve_reference(items[1], state.value_space.names, "value")
      Type => resolve_type_reference(items[1], state)
      Component => resolve_component_reference(items[1], state)
      Instance =>
        resolve_reference(items[1], state.instance_space.names, "instance")
      _ => raise Unsupported("unsupported component sort reference")
    }
    return { sortidx: { sort, idx, }, }
  }
  if items.length() >= 3 &&
    (
      sort is Func ||
      sort is Value ||
      sort is Type ||
      sort is Component ||
      sort is Instance
    ) {
    let resolved_idx = project_export_chain(state, items, 1, sort, "instance")
    return { sortidx: { sort, idx: resolved_idx, }, }
  }
  raise Unsupported("sort reference must be `(<sort> <index-or-id>)` for now")
}

///|
fn parse_instance_instantiate_arg(
  arg_expr : SExpr,
  state : ComponentBuildState,
) -> @model.InstantiateArg raise ComponentTextError {
  let arg = if arg_expr is List(items) {
    items
  } else {
    raise Unsupported("instance instantiate arg must be a list")
  }
  if arg.length() != 3 || !(arg[0] is Atom("with")) {
    raise Unsupported("instance instantiate arg must be `(with <name> <ref>)`")
  }
  let name = parse_name_text(arg[1], "instance instantiate import name")
  let sort_ref = parse_component_sort_ref(arg[2], state)
  { name, sortidx: sort_ref.sortidx, }
}

///|
fn parse_instance_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 1)
  let expr_index = if name_opt is Some(_) { 2 } else { 1 }
  if expr_index >= field.length() {
    push_section(state, Instance([{ expr: InlineExports([]), }]))
    state.instance_space.register(name_opt) |> ignore
    return
  }
  let expr = if field[expr_index] is List(items) {
    items
  } else {
    raise Unsupported("instance expression must be a list")
  }
  if expr.length() == 2 && expr[0] is Atom("export") {
    let export_names : Array[String] = []
    let mut cursor = expr_index
    while cursor < field.length() {
      let export_item = if field[cursor] is List(items) { items } else { break }
      if export_item.length() != 2 || !(export_item[0] is Atom("export")) {
        break
      }
      export_names.push(parse_name_text(export_item[1], "instance export name"))
      cursor += 1
    }
    if cursor >= field.length() {
      let exports : Array[@model.InlineExport] = []
      for export_name in export_names {
        exports.push({
          name: export_name,
          attributes: [],
          sortidx: { sort: Func, idx: 0, },
        })
      }
      push_section(state, Instance([{ expr: InlineExports(exports), }]))
      state.instance_space.register(name_opt) |> ignore
      return
    }
    if cursor + 1 != field.length() {
      raise Unsupported("unsupported instance expression")
    }
    let base_field : Array[SExpr] = [Atom("instance")]
    if name_opt is Some(name) {
      base_field.push(Atom(name))
    }
    base_field.push(field[cursor])
    parse_instance_field(base_field, state)
    let instance_idx = match name_opt {
      Some(name) =>
        lookup_named_index(state.instance_space.names, name).unwrap_or(
          state.instance_space.next - 1,
        )
      None => state.instance_space.next - 1
    }
    for export_name in export_names {
      push_export_decl(state, {
        name: Plain(@utf8.encode(export_name)),
        attributes: [],
        sortidx: { sort: Instance, idx: instance_idx, },
        desc: None,
      })
      finalize_export(state, Instance, None)
    }
    return
  }
  if expr.length() >= 2 && expr[0] is Atom("instantiate") {
    let component_ref = if expr[1] is List(_) {
      expr[1]
    } else {
      List([Atom("component"), expr[1]])
    }
    let sort_ref = parse_component_sort_ref(component_ref, state)
    if !(sort_ref.sortidx.sort is Component) {
      raise Unsupported("instantiate expects a component reference")
    }
    let component_idx = sort_ref.sortidx.idx
    let args : Array[@model.InstantiateArg] = []
    for i in 2..<expr.length() {
      args.push(parse_instance_instantiate_arg(expr[i], state))
    }
    push_section(state, Instance([{ expr: Instantiate(component_idx, args), }]))
    state.instance_space.register(name_opt) |> ignore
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

  let mut import_field : Array[SExpr]? = None
  let exports : Array[@model.InlineExport] = []
  for item in inline_items {
    let list = if item is List(items) {
      items
    } else {
      raise Unsupported("instance expression items must be lists")
    }
    if list.is_empty() {
      raise Unsupported("instance expression item cannot be empty")
    }
    if list[0] is Atom("import") {
      if list.length() != 2 {
        raise Unsupported("instance import sugar must be `(import <name>)`")
      }
      if import_field is Some(_) {
        raise Unsupported("instance import sugar can contain only one import")
      }
      let desc : Array[SExpr] = [Atom("instance")]
      if name_opt is Some(name) {
        desc.push(Atom(name))
      }
      import_field = Some([Atom("import"), list[1], List(desc)])
      continue
    }
    if list[0] is Atom("type") {
      if import_field is Some(import_desc) {
        let desc_items = if import_desc[2] is List(items) {
          items
        } else {
          raise Unsupported("instance import descriptor must be a list")
        }
        desc_items.push(List(list))
        continue
      }
      raise Unsupported("unsupported instance expression")
    }
    if !(list[0] is Atom("export")) {
      raise Unsupported("unsupported instance expression")
    }
    let export_name = if list.length() >= 2 {
      parse_name_text(list[1], "instance inline export name")
    } else {
      raise Unsupported("instance inline export is missing name")
    }
    let (attributes, ref_index) = parse_name_attributes(list, 2)
    if import_field is Some(import_desc) {
      let desc_items = if import_desc[2] is List(items) {
        items
      } else {
        raise Unsupported("instance import descriptor must be a list")
      }
      if ref_index >= list.length() {
        desc_items.push(List([Atom("export"), list[1], List([Atom("func")])]))
      } else if ref_index + 1 == list.length() {
        let export_decl : Array[SExpr] = [Atom("export"), list[1]]
        for i in 2..<ref_index {
          export_decl.push(list[i])
        }
        export_decl.push(list[ref_index])
        desc_items.push(List(export_decl))
      } else {
        raise Unsupported(
          "instance import export sugar must be `(export <name> [<type-desc>])`",
        )
      }
      continue
    }
    if ref_index >= list.length() {
      exports.push({
        name: export_name,
        attributes,
        sortidx: { sort: Func, idx: 0, },
      })
      continue
    }
    if ref_index + 1 != list.length() {
      raise Unsupported(
        "instance inline export must be `(export <name> <sort-ref>)`",
      )
    }
    let sort_ref = parse_component_sort_ref(list[ref_index], state)
    exports.push({ name: export_name, attributes, sortidx: sort_ref.sortidx, })
  }

  if import_field is Some(import_field) {
    parse_import(import_field, state)
    return
  }

  push_section(state, Instance([{ expr: InlineExports(exports), }]))
  state.instance_space.register(name_opt) |> ignore
}
