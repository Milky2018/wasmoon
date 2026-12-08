///|
/// Inline `(component ...)` and `(instance ...)` type descriptors.

///|
/// Enclosing inline `(component ...)` / `(instance ...)` descriptor scopes,
/// ordered from innermost parent (`[0]`, depth 1) to outermost descriptor.
priv struct InlineDescriptorScopes {
  scope_names : Array[String?]
  type_scopes : Array[Array[NamedBinding]]
  core_type_scopes : Array[Array[NamedBinding]]
}

///|
fn InlineDescriptorScopes::empty() -> InlineDescriptorScopes {
  { scope_names: [], type_scopes: [], core_type_scopes: [], }
}

///|
fn InlineDescriptorScopes::push(
  self : InlineDescriptorScopes,
  scope_name : String?,
  type_names : Array[NamedBinding],
  core_type_names : Array[NamedBinding],
) -> InlineDescriptorScopes {
  {
    scope_names: [scope_name, ..self.scope_names],
    type_scopes: [type_names, ..self.type_scopes],
    core_type_scopes: [core_type_names, ..self.core_type_scopes],
  }
}

///|
fn resolve_inline_type_ref(
  expr : SExpr,
  state : ComponentBuildState,
  local_type_names : Array[NamedBinding],
) -> Int32 raise ComponentTextError {
  if expr is Atom(name) {
    if name.has_prefix("$") {
      if lookup_named_index(local_type_names, name) is Some(idx) {
        return idx
      }
      return resolve_type_reference(expr, state)
    }
    if parse_decimal_index(name) is Some(idx) {
      return idx
    }
    raise Unsupported("unsupported type reference '\{name}'")
  }
  resolve_type_reference(expr, state)
}

///|
fn parse_type_use_inline(
  field : Array[SExpr],
  state : ComponentBuildState,
  local_type_names : Array[NamedBinding],
) -> Int32 raise ComponentTextError {
  if field.length() != 2 {
    raise Unsupported("type use must be `(type <index-or-id>)`")
  }
  resolve_inline_type_ref(field[1], state, local_type_names)
}

///|
fn parse_type_bound_inline(
  bound_expr : SExpr,
  state : ComponentBuildState,
  local_type_names : Array[NamedBinding],
) -> @model.TypeBound raise ComponentTextError {
  parse_type_bound_with(bound_expr, expr => {
    resolve_inline_type_ref(expr, state, local_type_names)
  })
}

///|
fn parse_inline_valtype(
  expr : SExpr,
  state : ComponentBuildState,
  decls : Array[@model.ComponentDecl],
  local_type_count : Int32,
  local_type_names : Array[NamedBinding],
) -> (@model.ValType, Int32) raise ComponentTextError {
  if expr is Atom(name) {
    if parse_prim_valtype(name) is Some(prim) {
      return (Prim(prim), local_type_count)
    }
    if name.has_prefix("$") || parse_decimal_index(name) is Some(_) {
      return (
        TypeIdx(resolve_inline_type_ref(expr, state, local_type_names)),
        local_type_count,
      )
    }
    raise Unsupported("unsupported value type '\{name}'")
  }
  if expr is List(items) {
    if items.length() == 2 && items[0] is Atom("type") {
      return (
        TypeIdx(resolve_inline_type_ref(items[1], state, local_type_names)),
        local_type_count,
      )
    }
    if items is [Atom(head), ..] {
      let mut next_type_count = local_type_count
      let parse_value = fn(
        value : SExpr,
      ) -> @model.ValType raise ComponentTextError {
        let (ty, next) = parse_inline_valtype(
          value, state, decls, next_type_count, local_type_names,
        )
        next_type_count = next
        ty
      }
      let td_opt : @model.TypeDef? = if items
        is [Atom("own" | "borrow"), target] {
        Some(
          make_handle_typedef(
            head,
            resolve_inline_type_ref(target, state, local_type_names),
          ),
        )
      } else {
        parse_structural_typedef(head, items, InlineValue, parse_value)
      }
      if td_opt is Some(td) {
        decls.push(Type(td))
        return (TypeIdx(next_type_count), next_type_count + 1)
      }
    }
  }
  raise Unsupported("unsupported non-atom value type")
}

///|
fn parse_inline_func_sig(
  desc : Array[SExpr],
  state : ComponentBuildState,
  decls : Array[@model.ComponentDecl],
  local_type_count : Int32,
  local_type_names : Array[NamedBinding],
) -> (@model.FuncType, Int32) raise ComponentTextError {
  let mut next = local_type_count
  let signature = parse_func_fields(desc, value => {
    let (ty, next_index) = parse_inline_valtype(
      value, state, decls, next, local_type_names,
    )
    next = next_index
    ty
  })
  (signature, next)
}

///|
fn parse_inline_type_decl(
  field : Array[SExpr],
  state : ComponentBuildState,
  child_scopes : InlineDescriptorScopes,
  local_type_names : Array[NamedBinding],
  decls : Array[@model.ComponentDecl],
  local_type_count : Int32,
) -> (String?, @model.TypeDef, Int32) raise ComponentTextError {
  let name_opt = parse_optional_identifier(field, 1)
  let body_index = if name_opt is Some(_) { 2 } else { 1 }
  if body_index >= field.length() {
    raise Unsupported("type declaration is missing a body")
  }
  let td : @model.TypeDef = match field[body_index] {
    Atom(name) =>
      match parse_prim_valtype(name) {
        Some(prim) => DefValType(prim)
        None => raise Unsupported("unsupported type declaration")
      }
    List([]) => raise Unsupported("type declaration body is empty")
    List([Atom("func"), ..] as items) => {
      let (sig, next) = parse_inline_func_sig(
        items, state, decls, local_type_count, local_type_names,
      )
      return (name_opt, FuncType(sig), next)
    }
    List([Atom("own" | "borrow" as head), ..] as items) => {
      if items.length() != 2 {
        raise Unsupported(
          "resource handle type must contain exactly one type reference",
        )
      }
      make_handle_typedef(
        head,
        resolve_inline_type_ref(items[1], state, local_type_names),
      )
    }
    List([Atom("resource"), ..] as items) =>
      parse_resource_typedef(items, state)
    List([Atom("component"), ..] as items) =>
      parse_inline_descriptor_typedef(
        items,
        1,
        state,
        is_component=true,
        scope_name=name_opt,
        inline_scopes=child_scopes,
      )
    List([Atom("instance"), ..] as items) =>
      parse_inline_descriptor_typedef(
        items,
        1,
        state,
        is_component=false,
        scope_name=name_opt,
        inline_scopes=child_scopes,
      )
    List([Atom(head), ..] as items) => {
      let mut next_type_count = local_type_count
      let parse_value = fn(
        value : SExpr,
      ) -> @model.ValType raise ComponentTextError {
        let (ty, next) = parse_inline_valtype(
          value, state, decls, next_type_count, local_type_names,
        )
        next_type_count = next
        ty
      }
      if parse_structural_typedef(head, items, Declaration, parse_value)
        is Some(td) {
        return (name_opt, td, next_type_count)
      }
      raise Unsupported("unsupported type declaration")
    }
    _ => raise Unsupported("unsupported type declaration")
  }
  (name_opt, td, local_type_count)
}

///|
fn parse_inline_externdesc_from_type_desc(
  desc : Array[SExpr],
  state : ComponentBuildState,
  child_scopes : InlineDescriptorScopes,
  decls : Array[@model.ComponentDecl],
  local_type_count : Int32,
  local_core_type_count : Int32,
  local_type_names : Array[NamedBinding],
  local_core_type_names : Array[NamedBinding],
  local_value_names : Array[NamedBinding],
) -> (@model.ExternDesc, Int32, Int32) raise ComponentTextError {
  if desc.is_empty() {
    raise Unsupported("empty type descriptor")
  }
  let mut type_count = local_type_count
  let mut core_type_count = local_core_type_count

  if desc[0] is Atom("func") {
    let mut type_use : Int32? = None
    let filtered : Array[SExpr] = [Atom("func")]
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(name) {
      filtered.push(Atom(name))
      start = 2
    }
    for i in start..<desc.length() {
      let item = desc[i]
      if item is List(items) && !items.is_empty() && items[0] is Atom("type") {
        if items.length() != 2 {
          raise Unsupported("type use must be `(type <index-or-id>)`")
        }
        type_use = Some(parse_type_use_inline(items, state, local_type_names))
        continue
      }
      filtered.push(item)
    }
    let type_idx = if type_use is Some(idx) && filtered.length() == 1 {
      idx
    } else {
      let (sig, next_type_count) = parse_inline_func_sig(
        filtered, state, decls, type_count, local_type_names,
      )
      type_count = next_type_count
      decls.push(Type(FuncType(sig)))
      let idx = type_count
      type_count += 1
      idx
    }
    return (FuncType(type_idx), type_count, core_type_count)
  }

  if desc[0] is Atom("type") {
    let name_opt = parse_optional_identifier(desc, 1)
    let bound_index = if name_opt is Some(_) { 2 } else { 1 }
    if bound_index >= desc.length() {
      raise Unsupported("type descriptor is missing bound")
    }
    if bound_index + 1 != desc.length() {
      raise Unsupported("type descriptor currently supports one bound")
    }
    let bound = parse_type_bound_inline(
      desc[bound_index],
      state,
      local_type_names,
    )
    bind_named_index(local_type_names, name_opt, type_count)
    type_count += 1
    return (Type(bound), type_count, core_type_count)
  }

  if desc[0] is Atom("value") {
    let name_opt = parse_optional_identifier(desc, 1)
    let bound_index = if name_opt is Some(_) { 2 } else { 1 }
    if bound_index + 1 != desc.length() {
      raise Unsupported("value descriptor expects `(value [$id] <valtype>)`")
    }
    let val_bound : @model.ValueBound = if desc[bound_index]
      is List([Atom("eq"), target]) {
      Eq(resolve_reference(target, local_value_names, "value"))
    } else {
      let (ty, next_type_count) = parse_inline_valtype(
        desc[bound_index],
        state,
        decls,
        type_count,
        local_type_names,
      )
      type_count = next_type_count
      Type(ty)
    }
    return (Value(val_bound), type_count, core_type_count)
  }

  if desc[0] is Atom("component") || desc[0] is Atom("instance") {
    let is_component = desc[0] is Atom("component")
    let name_opt = parse_optional_identifier(desc, 1)
    let index = if name_opt is Some(_) { 2 } else { 1 }
    let type_idx = if index < desc.length() {
      let type_field = if desc[index] is List(items) {
        items
      } else {
        raise Unsupported("import descriptor type annotation must be a list")
      }
      if type_field.is_empty() ||
        !(type_field[0] is Atom("type")) ||
        index + 1 != desc.length() {
        let nested_td = parse_inline_descriptor_typedef(
          desc,
          index,
          state,
          is_component~,
          inline_scopes=child_scopes,
        )
        decls.push(Type(nested_td))
        let idx = type_count
        type_count += 1
        idx
      } else {
        parse_type_use_inline(type_field, state, local_type_names)
      }
    } else {
      decls.push(
        Type(if is_component { ComponentType([]) } else { InstanceTypeEmpty }),
      )
      let idx = type_count
      type_count += 1
      idx
    }
    return (
      if is_component {
        ComponentType(type_idx)
      } else {
        InstanceType(type_idx)
      },
      type_count,
      core_type_count,
    )
  }

  if desc.length() >= 2 && desc[0] is Atom("core") && desc[1] is Atom("module") {
    let name_opt = parse_optional_identifier(desc, 2)
    let index = if name_opt is Some(_) { 3 } else { 2 }
    let type_idx = if index < desc.length() {
      let type_field = if desc[index] is List(items) {
        items
      } else {
        raise Unsupported("core module type annotation must be a list")
      }
      if type_field.is_empty() ||
        !(type_field[0] is Atom("type")) ||
        index + 1 != desc.length() {
        let core_td = parse_core_module_typedef(
          desc,
          index,
          state,
          extra_outer_names=child_scopes.scope_names,
          extra_outer_core_types=child_scopes.core_type_scopes,
        )
        decls.push(CoreType(@encoder.encode_core_typedef(core_td)))
        let idx = core_type_count
        core_type_count += 1
        idx
      } else {
        if type_field.length() != 2 {
          raise Unsupported("core type use must be `(type <index-or-id>)`")
        }
        if type_field[1] is Atom(name) && name.has_prefix("$") {
          if lookup_named_index(local_core_type_names, name) is Some(local_idx) {
            local_idx
          } else {
            let all_outer_core_scopes : Array[Array[NamedBinding]] = [
              ..child_scopes.core_type_scopes[1:],
              state.core_type_space.names,
              ..state.outer_core_type_scopes,
            ]
            let mut found : (Int32, Int32)? = None
            for depth in 0..<all_outer_core_scopes.length() {
              if lookup_named_index(all_outer_core_scopes[depth], name)
                is Some(outer_idx) {
                found = Some((depth + 1, outer_idx))
                break
              }
            }
            guard found is Some((alias_depth, outer_type_idx)) else {
              raise ParseError("unknown core type identifier '\{name}'")
            }
            let kind = @model.Sort::Core(@model.CORE_SORT_TYPE).to_decl_alias_kind()
            decls.push(AliasOuter(kind, alias_depth, outer_type_idx))
            let idx = core_type_count
            core_type_count += 1
            idx
          }
        } else {
          parse_core_type_use(type_field, state)
        }
      }
    } else {
      decls.push(CoreType(@encoder.encode_core_typedef(Module([]))))
      let idx = core_type_count
      core_type_count += 1
      idx
    }
    return (CoreModuleType(type_idx), type_count, core_type_count)
  }

  raise Unsupported("unsupported type descriptor")
}

///|
fn inline_externdesc_sort(
  desc : Array[SExpr],
) -> (@model.Sort, String?) raise ComponentTextError {
  if desc.is_empty() {
    raise Unsupported("empty type descriptor")
  }
  if desc[0] is Atom("func") {
    return (Func, parse_optional_identifier(desc, 1))
  }
  if desc[0] is Atom("type") {
    return (Type, parse_optional_identifier(desc, 1))
  }
  if desc[0] is Atom("value") {
    return (Value, parse_optional_identifier(desc, 1))
  }
  if desc[0] is Atom("component") {
    return (Component, parse_optional_identifier(desc, 1))
  }
  if desc[0] is Atom("instance") {
    return (Instance, parse_optional_identifier(desc, 1))
  }
  if desc.length() >= 2 && desc[0] is Atom("core") && desc[1] is Atom("module") {
    return (Core(@model.CORE_SORT_MODULE), parse_optional_identifier(desc, 2))
  }
  raise Unsupported("unsupported type descriptor")
}

///|
fn collect_inline_free_type_refs(
  desc : Array[SExpr],
  start : Int32,
) -> Array[String] {
  let local_defs : Array[String] = []
  let refs : Array[String] = []
  for i in start..<desc.length() {
    if desc[i] is List(field) && !field.is_empty() {
      if field[0] is Atom("type") {
        let name_opt = parse_optional_identifier(field, 1)
        if name_opt is Some(name) {
          local_defs.push(name)
        }
        let body_idx = if name_opt is Some(_) { 2 } else { 1 }
        if body_idx < field.length() &&
          !(field[body_idx] is List([Atom("component" | "instance"), ..])) {
          for j in body_idx..<field.length() {
            collect_dollar_atom_names(field[j], refs)
          }
        }
      } else if field[0] is Atom("alias") {
        if field.length() == 5 &&
          field[4] is List(sort_items) &&
          !sort_items.is_empty() &&
          sort_items[0] is Atom("type") &&
          parse_optional_identifier(sort_items, 1) is Some(name) {
          local_defs.push(name)
        }
      } else if field[0] is Atom("core") {
        ()
      } else if (field[0] is Atom("import") || field[0] is Atom("export")) &&
        field.length() >= 3 &&
        field[field.length() - 1] is List(d) &&
        !d.is_empty() {
        if d[0] is Atom("type") {
          let d_name = parse_optional_identifier(d, 1)
          if d_name is Some(name) {
            local_defs.push(name)
          }
          let bound_idx = if d_name is Some(_) { 2 } else { 1 }
          for j in bound_idx..<d.length() {
            collect_dollar_atom_names(d[j], refs)
          }
        } else if d[0] is Atom("component" | "instance") {
          let d_name = parse_optional_identifier(d, 1)
          let idx = if d_name is Some(_) { 2 } else { 1 }
          if idx + 1 == d.length() && d[idx] is List([Atom("type"), target]) {
            collect_dollar_atom_names(target, refs)
          }
        } else if d is [Atom("core"), Atom("module"), ..] {
          ()
        } else if d[0] is Atom("value") {
          let d_name = parse_optional_identifier(d, 1)
          let bound_idx = if d_name is Some(_) { 2 } else { 1 }
          if bound_idx < d.length() && !(d[bound_idx] is List([Atom("eq"), _])) {
            collect_dollar_atom_names(d[bound_idx], refs)
          }
        } else {
          let d_name = parse_optional_identifier(d, 1)
          let body_idx = if d_name is Some(_) { 2 } else { 1 }
          for j in body_idx..<d.length() {
            collect_dollar_atom_names(d[j], refs)
          }
        }
      }
    }
  }
  let free_refs : Array[String] = []
  for name in refs {
    if !local_defs.contains(name) {
      free_refs.push(name)
    }
  }
  free_refs
}

///|
fn parse_inline_descriptor_typedef(
  desc : Array[SExpr],
  start : Int32,
  state : ComponentBuildState,
  is_component~ : Bool,
  scope_name~ : String? = None,
  inline_scopes~ : InlineDescriptorScopes = InlineDescriptorScopes::empty(),
) -> @model.TypeDef raise ComponentTextError {
  let ref_names = collect_inline_free_type_refs(desc, start)
  let decls : Array[@model.ComponentDecl] = []
  let mut local_type_count = 0
  let mut local_core_type_count = 0
  let local_type_names : Array[NamedBinding] = []
  let local_core_type_names : Array[NamedBinding] = []
  let local_instance_names : Array[NamedBinding] = []
  let mut local_instance_count = 0
  let local_value_names : Array[NamedBinding] = []
  let mut local_value_count = 0
  let type_kind = @model.Sort::Type.to_decl_alias_kind()

  let all_outer_type_scopes : Array[Array[NamedBinding]] = [
    ..inline_scopes.type_scopes,
    state.type_space.names,
    ..state.outer_type_scopes,
  ]
  let mut depth = all_outer_type_scopes.length()
  while depth > 0 {
    depth -= 1
    for binding in all_outer_type_scopes[depth] {
      if !ref_names.contains(binding.name) {
        continue
      }
      let mut shadowed = false
      for closer in 0..<depth {
        if lookup_named_index(all_outer_type_scopes[closer], binding.name)
          is Some(_) {
          shadowed = true
          break
        }
      }
      if shadowed ||
        lookup_named_index(local_type_names, binding.name) is Some(_) {
        continue
      }
      decls.push(AliasOuter(type_kind, depth + 1, binding.idx))
      bind_named_index(local_type_names, Some(binding.name), local_type_count)
      local_type_count += 1
    }
  }

  let child_scopes = inline_scopes.push(
    scope_name, local_type_names, local_core_type_names,
  )

  for i in start..<desc.length() {
    let field = if desc[i] is List(items) {
      items
    } else {
      raise Unsupported(
        if is_component {
          "inline component descriptor entries must be lists"
        } else {
          "inline instance descriptor entries must be lists"
        },
      )
    }
    if !field.is_empty() && field[0] is Atom("type") {
      let (type_name_opt, td, next_local_type_count) = parse_inline_type_decl(
        field, state, child_scopes, local_type_names, decls, local_type_count,
      )
      local_type_count = next_local_type_count
      decls.push(Type(td))
      bind_named_index(local_type_names, type_name_opt, local_type_count)
      local_type_count += 1
      continue
    }
    if !field.is_empty() && field[0] is Atom("core") {
      if field.length() < 3 || !(field[1] is Atom("type")) {
        raise Unsupported(
          if is_component {
            "unsupported inline component declaration"
          } else {
            "inline instance descriptor only supports core type declarations"
          },
        )
      }
      let core_name_opt = parse_optional_identifier(field, 2)
      let body_index = if core_name_opt is Some(_) { 3 } else { 2 }
      if body_index >= field.length() || body_index + 1 != field.length() {
        raise Unsupported("inline core type declaration must define one body")
      }
      let body = if field[body_index] is List(items) {
        items
      } else {
        raise Unsupported("inline core type body must be a list")
      }
      if body.is_empty() {
        raise Unsupported("inline core type declaration body is empty")
      }
      let core_td : @encoder.CoreTypeDef = if body[0] is Atom("module") {
        parse_core_module_typedef(
          body,
          1,
          state,
          extra_outer_names=child_scopes.scope_names,
          extra_outer_core_types=child_scopes.core_type_scopes,
        )
      } else if body[0] is Atom("func") {
        let func_lookup : Array[NamedBinding] = [
          ..local_core_type_names,
          ..state.core_type_space.names,
        ]
        Func(parse_core_func_type(body, func_lookup))
      } else {
        raise Unsupported("unsupported inline core type declaration")
      }
      decls.push(CoreType(@encoder.encode_core_typedef(core_td)))
      bind_named_index(
        local_core_type_names, core_name_opt, local_core_type_count,
      )
      local_core_type_count += 1
      continue
    }
    if !field.is_empty() && field[0] is Atom("alias") {
      let (
        alias_decl,
        next_local_type_count,
        next_local_core_type_count,
        next_local_instance_count,
      ) = parse_inline_alias_decl(
        field, state, scope_name, inline_scopes, local_type_names, local_core_type_names,
        local_instance_names, local_type_count, local_core_type_count, local_instance_count,
      )
      local_type_count = next_local_type_count
      local_core_type_count = next_local_core_type_count
      local_instance_count = next_local_instance_count
      decls.push(alias_decl)
      continue
    }
    if !is_component && (field.length() < 3 || !(field[0] is Atom("export"))) {
      raise Unsupported(
        "inline instance descriptor only supports `(export <name> <type-desc>)` entries",
      )
    }
    if field.length() < 3 {
      raise Unsupported(
        "inline component descriptor entries must be `(import/export <name> <type-desc>)`",
      )
    }
    let is_import = if field[0] is Atom("import") {
      true
    } else if field[0] is Atom("export") {
      false
    } else {
      raise Unsupported("unsupported inline component declaration")
    }
    let field_name = parse_name_text(
      field[1],
      if is_import {
        "component type import name"
      } else if is_component {
        "component type export name"
      } else {
        "instance type export name"
      },
    )
    let (attributes, desc_index) = parse_name_attributes(field, 2)
    if desc_index + 1 != field.length() {
      raise Unsupported(
        if is_component {
          "inline component declaration expects exactly one descriptor"
        } else {
          "inline instance type export expects exactly one descriptor"
        },
      )
    }
    let field_desc = if field[desc_index] is List(items) {
      items
    } else {
      raise Unsupported(
        if is_component {
          "component type declaration descriptor must be a list"
        } else {
          "instance type export descriptor must be a list"
        },
      )
    }
    let (desc_sort, desc_name_opt) = inline_externdesc_sort(field_desc)
    let (extern_desc, next_local_type_count, next_local_core_type_count) = parse_inline_externdesc_from_type_desc(
      field_desc, state, child_scopes, decls, local_type_count, local_core_type_count,
      local_type_names, local_core_type_names, local_value_names,
    )
    local_type_count = next_local_type_count
    local_core_type_count = next_local_core_type_count
    if desc_sort is Instance {
      bind_named_index(
        local_instance_names, desc_name_opt, local_instance_count,
      )
      local_instance_count += 1
    } else if desc_sort is Value {
      bind_named_index(local_value_names, desc_name_opt, local_value_count)
      local_value_count += 1
    }
    if is_import {
      decls.push(Import(field_name, attributes, extern_desc))
    } else {
      decls.push(Export(field_name, attributes, extern_desc))
    }
  }

  if is_component {
    ComponentType(decls)
  } else if decls.is_empty() {
    InstanceTypeEmpty
  } else {
    let inst_decls : Array[@model.InstanceDecl] = []
    for d in decls {
      match d {
        CoreType(bytes) => inst_decls.push(CoreType(bytes))
        Type(td) => inst_decls.push(Type(td))
        AliasInstanceExport(kind, idx, name) =>
          inst_decls.push(AliasInstanceExport(kind, idx, name))
        AliasOuter(kind, count, idx) =>
          inst_decls.push(AliasOuter(kind, count, idx))
        Export(name, attrs, desc) => inst_decls.push(Export(name, attrs, desc))
        Import(_, _, _) =>
          raise Unsupported("inline instance descriptor cannot contain imports")
      }
    }
    InstanceType(inst_decls)
  }
}

///|
fn add_inline_descriptor(
  desc : Array[SExpr],
  start : Int32,
  state : ComponentBuildState,
  is_component~ : Bool,
) -> Int32 raise ComponentTextError {
  add_typedef_entry(
    state,
    parse_inline_descriptor_typedef(desc, start, state, is_component~),
    None,
  )
}
