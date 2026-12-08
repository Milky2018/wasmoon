///|
/// Section 6 (`alias`) and inline alias declarations.

///|
fn parse_alias_sort_spec(
  expr : SExpr,
) -> AliasSortSpec raise ComponentTextError {
  let sort_items = if expr is List(items) {
    items
  } else {
    raise Unsupported("alias sort descriptor must be a list")
  }
  if sort_items.is_empty() {
    raise Unsupported("alias sort descriptor is empty")
  }
  if sort_items[0] is Atom("core") {
    if sort_items.length() < 2 {
      raise Unsupported("core alias sort descriptor is incomplete")
    }
    let core_kind = if sort_items[1] is Atom(sort_name) {
      if parse_core_sort_kind(sort_name) is Some(kind) {
        kind
      } else {
        raise Unsupported("unsupported core alias sort '\{sort_name}'")
      }
    } else {
      raise Unsupported("core alias sort must be an atom")
    }
    return {
      sort: Core(core_kind),
      name_opt: parse_optional_identifier(sort_items, 2),
    }
  }
  let sort = if sort_items[0] is Atom(sort_name) {
    if parse_component_sort(sort_name) is Some(s) {
      s
    } else {
      raise Unsupported("unsupported alias sort '\{sort_name}'")
    }
  } else {
    raise Unsupported("alias sort must be an atom")
  }
  { sort, name_opt: parse_optional_identifier(sort_items, 1), }
}

///|
fn bind_alias_name(
  state : ComponentBuildState,
  sort : @model.Sort,
  name_opt : String?,
  idx : Int32,
) -> Unit {
  if alias_space(state, sort) is Some((space, _)) {
    bind_named_index(space.names, name_opt, idx)
  }
}

///|
fn allocate_alias_index(
  state : ComponentBuildState,
  sort : @model.Sort,
  alias_name_opt : String?,
) -> Int32 raise ComponentTextError {
  guard alias_space(state, sort) is Some((space, _)) else {
    match sort {
      Core(kind) => raise Unsupported("unsupported core alias kind \{kind}")
      Value => raise Unsupported("unsupported alias sort value")
      _ => raise Unsupported("unsupported alias sort")
    }
  }
  space.register(alias_name_opt)
}

///|
fn parse_core_alias_binding(
  state : ComponentBuildState,
  kind : Int32,
  instance_idx : Int32,
  export_name : String,
  alias_name_opt : String?,
) -> Int32 raise ComponentTextError {
  let sort : @model.Sort = Core(kind)
  for binding in state.core_alias_bindings {
    if binding.kind == kind &&
      binding.instance_idx == instance_idx &&
      binding.name == export_name {
      bind_alias_name(state, sort, alias_name_opt, binding.idx)
      return binding.idx
    }
  }
  let idx = allocate_alias_index(state, sort, alias_name_opt)
  push_section(
    state,
    Alias([{ sort, target: CoreExport(instance_idx, export_name), }]),
  )
  state.core_alias_bindings.push({ kind, instance_idx, name: export_name, idx, })
  idx
}

///|
fn resolve_alias_sort_index(
  expr : SExpr,
  state : ComponentBuildState,
  sort : @model.Sort,
) -> Int32 raise ComponentTextError {
  if expr is Atom(atom) && parse_decimal_index(atom) is Some(idx) {
    return idx
  }
  match sort {
    Core(@model.CORE_SORT_TYPE) => resolve_core_type_reference(expr, state)
    Core(@model.CORE_SORT_MODULE) => resolve_core_module_reference(expr, state)
    Type => resolve_type_reference(expr, state)
    Component => resolve_component_reference(expr, state)
    _ => {
      guard alias_space(state, sort) is Some((space, context)) else {
        raise Unsupported(
          match sort {
            Core(_) => "unsupported core alias reference"
            _ => "unsupported alias reference"
          },
        )
      }
      resolve_reference(expr, space.names, context)
    }
  }
}

///|
fn parse_inline_alias_decl(
  field : Array[SExpr],
  state : ComponentBuildState,
  current_scope_name : String?,
  inline_scopes : InlineDescriptorScopes,
  local_type_names : Array[NamedBinding],
  local_core_type_names : Array[NamedBinding],
  local_instance_names : Array[NamedBinding],
  local_value_names : Array[NamedBinding],
  local_type_count : Int32,
  local_core_type_count : Int32,
  local_instance_count : Int32,
  local_value_count : Int32,
) -> (@model.ComponentDecl, Int32, Int32, Int32, Int32) raise ComponentTextError {
  if field.length() == 5 && field[1] is Atom("export") {
    let instance_idx = resolve_reference(
      unwrap_sort_index_expr(field[2], "instance"),
      local_instance_names,
      "instance",
    )
    let export_name = parse_name_text(field[3], "inline alias export name")
    let sort_spec = parse_alias_sort_spec(field[4])
    let mut next_local_type_count = local_type_count
    let mut next_local_core_type_count = local_core_type_count
    let mut next_local_instance_count = local_instance_count
    let mut next_local_value_count = local_value_count
    match sort_spec.sort {
      Type => {
        bind_named_index(
          local_type_names,
          sort_spec.name_opt,
          next_local_type_count,
        )
        next_local_type_count += 1
      }
      Instance => {
        bind_named_index(
          local_instance_names,
          sort_spec.name_opt,
          next_local_instance_count,
        )
        next_local_instance_count += 1
      }
      Value => {
        bind_named_index(
          local_value_names,
          sort_spec.name_opt,
          next_local_value_count,
        )
        next_local_value_count += 1
      }
      Core(@model.CORE_SORT_TYPE) => {
        bind_named_index(
          local_core_type_names,
          sort_spec.name_opt,
          next_local_core_type_count,
        )
        next_local_core_type_count += 1
      }
      _ => ()
    }
    return (
      AliasInstanceExport(
        sort_spec.sort.to_decl_alias_kind(),
        instance_idx,
        export_name,
      ),
      next_local_type_count,
      next_local_core_type_count,
      next_local_instance_count,
      next_local_value_count,
    )
  }

  if field.length() == 5 && field[1] is Atom("outer") {
    let sort_spec = parse_alias_sort_spec(field[4])
    guard outer_scopes_for_sort(state, sort_spec.sort)
      is Some((space, outer_scopes, context)) else {
      raise Unsupported("unsupported inline outer alias sort")
    }
    let outer_names : Array[String?] = [
      ..inline_scopes.scope_names,
      state.self_name,
      ..state.outer_scope_names,
    ]
    let (local_bindings, effective_outer_scopes) : (
      Array[NamedBinding],
      Array[Array[NamedBinding]],
    ) = match sort_spec.sort {
      Type =>
        (
          local_type_names,
          [..inline_scopes.type_scopes, space.names, ..outer_scopes],
        )
      Core(@model.CORE_SORT_TYPE) =>
        (
          local_core_type_names,
          [..inline_scopes.core_type_scopes, space.names, ..outer_scopes],
        )
      _ => {
        let empty_inline_scopes : Array[Array[NamedBinding]] = inline_scopes.scope_names.map(_ => {
            ([] : Array[NamedBinding])
          },
        )
        ([], [..empty_inline_scopes, space.names, ..outer_scopes])
      }
    }
    let (count, target_idx) = resolve_outer_alias_target(
      field[2],
      field[3],
      current_scope_name,
      local_bindings,
      outer_names,
      effective_outer_scopes,
      context,
    )
    let mut next_local_type_count = local_type_count
    let mut next_local_core_type_count = local_core_type_count
    if sort_spec.sort is Type {
      bind_named_index(
        local_type_names,
        sort_spec.name_opt,
        next_local_type_count,
      )
      next_local_type_count += 1
    } else if sort_spec.sort is Core(@model.CORE_SORT_TYPE) {
      bind_named_index(
        local_core_type_names,
        sort_spec.name_opt,
        next_local_core_type_count,
      )
      next_local_core_type_count += 1
    }
    return (
      AliasOuter(sort_spec.sort.to_decl_alias_kind(), count, target_idx),
      next_local_type_count,
      next_local_core_type_count,
      local_instance_count,
      local_value_count,
    )
  }

  raise Unsupported("unsupported inline alias declaration")
}

///|
fn parse_alias_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise Unsupported("alias declaration is incomplete")
  }
  if field.length() == 6 &&
    field[1] is Atom("core") &&
    field[2] is Atom("export") {
    let core_instance_ref = match field[3] {
      List([Atom("core"), Atom("instance"), inner]) => inner
      other => other
    }
    let core_instance_idx = resolve_reference(
      core_instance_ref,
      state.core_instance_space.names,
      "core instance",
    )
    let export_name = parse_name_text(field[4], "core export name")
    let sort_spec = parse_alias_sort_spec(field[5])
    guard sort_spec.sort is Core(kind) else {
      raise Unsupported("`alias core export` expects a core sort descriptor")
    }
    let idx = allocate_alias_index(state, sort_spec.sort, sort_spec.name_opt)
    push_section(
      state,
      Alias([
        {
          sort: sort_spec.sort,
          target: CoreExport(core_instance_idx, export_name),
        },
      ]),
    )
    state.core_alias_bindings.push({
      kind,
      instance_idx: core_instance_idx,
      name: export_name,
      idx,
    })
    return
  }
  if field.length() == 5 && field[1] is Atom("export") {
    let instance_idx = resolve_reference(
      unwrap_sort_index_expr(field[2], "instance"),
      state.instance_space.names,
      "instance",
    )
    let export_name = parse_name_text(field[3], "instance export name")
    let sort_spec = parse_alias_sort_spec(field[4])
    allocate_alias_index(state, sort_spec.sort, sort_spec.name_opt) |> ignore
    push_section(
      state,
      Alias([
        { sort: sort_spec.sort, target: Export(instance_idx, export_name), },
      ]),
    )
    return
  }
  if field.length() == 5 && field[1] is Atom("outer") {
    let sort_spec = parse_alias_sort_spec(field[4])
    let (count, target_idx) = match
      outer_scopes_for_sort(state, sort_spec.sort) {
      Some((space, outer_scopes, context)) =>
        resolve_outer_alias_target(
          field[2],
          field[3],
          state.self_name,
          space.names,
          state.outer_scope_names,
          outer_scopes,
          context,
        )
      None => {
        let count = match field[2] {
          Atom(count_atom) =>
            if parse_decimal_index(count_atom) is Some(c) {
              c
            } else if count_atom.has_prefix("$") {
              0
            } else {
              raise Unsupported(
                "outer alias count must be a decimal index for now",
              )
            }
          _ =>
            raise Unsupported(
              "outer alias count must be a decimal index for now",
            )
        }
        let target_idx = resolve_alias_sort_index(
          field[3],
          state,
          sort_spec.sort,
        )
        (count, target_idx)
      }
    }
    allocate_alias_index(state, sort_spec.sort, sort_spec.name_opt) |> ignore
    push_section(
      state,
      Alias([{ sort: sort_spec.sort, target: Outer(count, target_idx), }]),
    )
    return
  }
  raise Unsupported("unsupported alias declaration")
}
