///|
/// Component text compilation state, index spaces, name attributes, and
/// unified outer-scope reference resolution.

///|
priv struct NamedBinding {
  name : String
  idx : Int32
}

///|
priv struct CoreAliasBinding {
  kind : Int32
  instance_idx : Int32
  name : String
  idx : Int32
}

///|
priv struct AliasSortSpec {
  sort : @model.Sort
  name_opt : String?
}

///|
priv enum EmittedSection {
  Section(@model.ComponentSection)
  NestedComponent(Bytes)
}

///|
priv struct TextIndexSpace {
  names : Array[NamedBinding]
  mut next : Int32
}

///|
fn TextIndexSpace::TextIndexSpace() -> TextIndexSpace {
  { names: [], next: 0, }
}

///|
fn TextIndexSpace::reserve(self : TextIndexSpace) -> Int32 {
  let index = self.next
  self.next += 1
  index
}

///|
fn TextIndexSpace::register(self : TextIndexSpace, name : String?) -> Int32 {
  let index = self.reserve()
  bind_named_index(self.names, name, index)
  index
}

///|
priv struct ComponentBuildState {
  self_name : String?
  type_indices : Map[Bytes, Int32]
  core_type_indices : Map[Bytes, Int32]
  sections_ordered : Array[EmittedSection]
  type_space : TextIndexSpace
  core_type_space : TextIndexSpace
  core_module_space : TextIndexSpace
  core_instance_space : TextIndexSpace
  component_space : TextIndexSpace
  instance_space : TextIndexSpace
  func_space : TextIndexSpace
  value_space : TextIndexSpace
  core_func_space : TextIndexSpace
  core_table_space : TextIndexSpace
  core_memory_space : TextIndexSpace
  core_global_space : TextIndexSpace
  core_tag_space : TextIndexSpace
  core_alias_bindings : Array[CoreAliasBinding]
  outer_scope_names : Array[String?]
  outer_type_scopes : Array[Array[NamedBinding]]
  outer_core_type_scopes : Array[Array[NamedBinding]]
  outer_component_scopes : Array[Array[NamedBinding]]
  outer_core_module_scopes : Array[Array[NamedBinding]]
}

///|
fn ComponentBuildState::ComponentBuildState(
  self_name : String?,
  outer_scope_names : Array[String?],
  outer_type_scopes : Array[Array[NamedBinding]],
  outer_core_type_scopes : Array[Array[NamedBinding]],
  outer_component_scopes : Array[Array[NamedBinding]],
  outer_core_module_scopes : Array[Array[NamedBinding]],
) -> ComponentBuildState {
  {
    self_name,
    type_indices: Map([]),
    core_type_indices: Map([]),
    sections_ordered: [],
    type_space: TextIndexSpace(),
    core_type_space: TextIndexSpace(),
    core_module_space: TextIndexSpace(),
    core_instance_space: TextIndexSpace(),
    component_space: TextIndexSpace(),
    instance_space: TextIndexSpace(),
    func_space: TextIndexSpace(),
    value_space: TextIndexSpace(),
    core_func_space: TextIndexSpace(),
    core_table_space: TextIndexSpace(),
    core_memory_space: TextIndexSpace(),
    core_global_space: TextIndexSpace(),
    core_tag_space: TextIndexSpace(),
    core_alias_bindings: [],
    outer_scope_names,
    outer_type_scopes,
    outer_core_type_scopes,
    outer_component_scopes,
    outer_core_module_scopes,
  }
}

///|
fn push_section(
  state : ComponentBuildState,
  section : @model.ComponentSection,
) -> Unit {
  state.sections_ordered.push(Section(section))
}

///|
fn push_nested_component(state : ComponentBuildState, bytes : Bytes) -> Unit {
  state.sections_ordered.push(NestedComponent(bytes))
}

///|
fn parse_decimal_u32(atom : String) -> UInt32? {
  if atom.is_empty() {
    return None
  }
  let mut value = 0UL
  for ch in atom {
    if ch < '0' || ch > '9' {
      return None
    }
    value = value * 10UL + (ch.to_int() - '0'.to_int()).to_uint64()
    if value > 0xFFFF_FFFFUL {
      return None
    }
  }
  Some(value.to_uint())
}

///|
fn parse_decimal_index(atom : String) -> Int32? {
  if parse_decimal_u32(atom) is Some(value) && value <= 0x7FFF_FFFFU {
    Some(value.reinterpret_as_int())
  } else {
    None
  }
}

///|
fn parse_u32_literal(
  expr : SExpr,
  context : String,
) -> Int32 raise ComponentTextError {
  if expr is Atom(text) && parse_decimal_u32(text) is Some(value) {
    return value.reinterpret_as_int()
  }
  raise Unsupported("\{context} must be a non-negative integer literal")
}

///|
fn lookup_named_index(bindings : Array[NamedBinding], name : String) -> Int32? {
  let mut i = bindings.length()
  while i > 0 {
    i -= 1
    let binding = bindings[i]
    if binding.name == name {
      return Some(binding.idx)
    }
  }
  None
}

///|
fn bind_named_index(
  bindings : Array[NamedBinding],
  name_opt : String?,
  idx : Int32,
) -> Unit {
  if name_opt is Some(name) {
    bindings.push({ name, idx, })
  }
}

///|
fn collect_dollar_atom_names(expr : SExpr, names : Array[String]) -> Unit {
  match expr {
    Atom(name) =>
      if name.has_prefix("$") && !names.contains(name) {
        names.push(name)
      }
    List(items) =>
      for item in items {
        collect_dollar_atom_names(item, names)
      }
    Str(_, _) => ()
  }
}

///|
fn parse_optional_identifier(field : Array[SExpr], at : Int32) -> String? {
  if at < field.length() && field[at] is Atom(name) && name.has_prefix("$") {
    Some(name)
  } else {
    None
  }
}

///|
fn parse_name_text(
  expr : SExpr,
  context : String,
) -> String raise ComponentTextError {
  match expr {
    Str(bytes, _) =>
      @utf8.decode(bytes, ignore_bom=false) catch {
        _ => raise ParseError("\{context} must be valid UTF-8")
      }
    Atom(text) => text
    List([Atom("interface"), inner]) =>
      match inner {
        Str(_, _) => parse_name_text(inner, context)
        Atom(text) => text
        _ =>
          raise Unsupported(
            "\{context} interface name must be a string or atom",
          )
      }
    _ => raise Unsupported("\{context} must be a string or atom")
  }
}

///|
fn parse_name_attributes(
  field : Array[SExpr],
  start : Int32,
) -> (Array[@model.NameAttribute], Int32) raise ComponentTextError {
  let attributes : Array[@model.NameAttribute] = []
  let mut cursor = start
  let mut has_implements = false
  let mut has_version = false
  let mut has_external_id = false
  while cursor < field.length() {
    let items = if field[cursor] is List(items) { items } else { break }
    if items.is_empty() {
      break
    }
    let kind = if items[0] is Atom(kind) { kind } else { break }
    if kind != "implements" && kind != "versionsuffix" && kind != "external-id" {
      break
    }
    if items.length() != 2 {
      raise Unsupported("name attribute must contain exactly one value")
    }
    let value_bytes = @utf8.encode(
      parse_name_text(items[1], "\{kind} attribute value"),
    )
    if kind == "implements" {
      if has_implements {
        raise Unsupported("duplicate `implements` attribute")
      }
      has_implements = true
      attributes.push(Implements(value_bytes))
    } else if kind == "versionsuffix" {
      if has_version {
        raise Unsupported("duplicate `versionsuffix` attribute")
      }
      has_version = true
      attributes.push(VersionSuffix(value_bytes))
    } else {
      if has_external_id {
        raise Unsupported("duplicate `external-id` attribute")
      }
      has_external_id = true
      attributes.push(ExternalId(value_bytes))
    }
    cursor += 1
  }
  (attributes, cursor)
}

///|
fn parse_component_sort(sort_name : String) -> @model.Sort? {
  match sort_name {
    "func" => Some(Func)
    "value" => Some(Value)
    "type" => Some(Type)
    "component" => Some(Component)
    "instance" => Some(Instance)
    _ => None
  }
}

///|
fn parse_core_sort_kind(sort_name : String) -> Int32? {
  match sort_name {
    "func" => Some(@model.CORE_SORT_FUNC)
    "table" => Some(@model.CORE_SORT_TABLE)
    "memory" => Some(@model.CORE_SORT_MEMORY)
    "global" => Some(@model.CORE_SORT_GLOBAL)
    "tag" => Some(@model.CORE_SORT_TAG)
    "type" => Some(@model.CORE_SORT_TYPE)
    "module" => Some(@model.CORE_SORT_MODULE)
    "instance" => Some(@model.CORE_SORT_INSTANCE)
    _ => None
  }
}

///|
fn alias_space(
  state : ComponentBuildState,
  sort : @model.Sort,
) -> (TextIndexSpace, String)? {
  match sort {
    Core(@model.CORE_SORT_FUNC) => Some((state.core_func_space, "core func"))
    Core(@model.CORE_SORT_TABLE) => Some((state.core_table_space, "core table"))
    Core(@model.CORE_SORT_MEMORY) =>
      Some((state.core_memory_space, "core memory"))
    Core(@model.CORE_SORT_GLOBAL) =>
      Some((state.core_global_space, "core global"))
    Core(@model.CORE_SORT_TAG) => Some((state.core_tag_space, "core tag"))
    Core(@model.CORE_SORT_TYPE) => Some((state.core_type_space, "core type"))
    Core(@model.CORE_SORT_MODULE) =>
      Some((state.core_module_space, "core module"))
    Core(@model.CORE_SORT_INSTANCE) =>
      Some((state.core_instance_space, "core instance"))
    Core(_) => None
    Func => Some((state.func_space, "function"))
    Type => Some((state.type_space, "type"))
    Component => Some((state.component_space, "component"))
    Instance => Some((state.instance_space, "instance"))
    Value => Some((state.value_space, "value"))
  }
}

///|
fn outer_scopes_for_sort(
  state : ComponentBuildState,
  sort : @model.Sort,
) -> (TextIndexSpace, Array[Array[NamedBinding]], String)? {
  match sort {
    Type => Some((state.type_space, state.outer_type_scopes, "type"))
    Component =>
      Some((state.component_space, state.outer_component_scopes, "component"))
    Core(@model.CORE_SORT_TYPE) =>
      Some((state.core_type_space, state.outer_core_type_scopes, "core type"))
    Core(@model.CORE_SORT_MODULE) =>
      Some(
        (state.core_module_space, state.outer_core_module_scopes, "core module"),
      )
    _ => None
  }
}

///|
/// In `(value [$id] <bound-or-type>)`, `<bound-or-type>` is mandatory and may
/// itself be a bare `$type` identifier. An optional `$id` is present only when
/// the descriptor has 3 elements (`(value $id <bound-or-type>)`).
fn parse_value_desc_optional_id(desc : Array[SExpr]) -> (String?, Int32) {
  let id_opt = if desc.length() == 3 {
    parse_optional_identifier(desc, 1)
  } else {
    None
  }
  let bound_index = if id_opt is Some(_) { 2 } else { 1 }
  (id_opt, bound_index)
}

///|
fn unwrap_sort_index_expr(expr : SExpr, expected_keyword : String) -> SExpr {
  match expr {
    List([Atom(kw), inner]) if kw == expected_keyword => inner
    other => other
  }
}

///|
fn resolve_reference(
  expr : SExpr,
  bindings : Array[NamedBinding],
  context : String,
) -> Int32 raise ComponentTextError {
  if expr is Atom(text) {
    if text.has_prefix("$") {
      if lookup_named_index(bindings, text) is Some(idx) {
        return idx
      }
      raise Unsupported("unknown \{context} reference '\{text}'")
    }
    if parse_decimal_index(text) is Some(idx) {
      return idx
    }
    raise Unsupported("unsupported \{context} reference '\{text}'")
  }
  raise Unsupported("unsupported \{context} reference")
}

///|
fn resolve_scoped_reference(
  expr : SExpr,
  state : ComponentBuildState,
  space : TextIndexSpace,
  outer_scopes : Array[Array[NamedBinding]],
  sort : @model.Sort,
  context : String,
) -> Int32 raise ComponentTextError {
  if expr is Atom(name) && name.has_prefix("$") {
    if lookup_named_index(space.names, name) is Some(index) {
      return index
    }
    for depth, scope in outer_scopes {
      if lookup_named_index(scope, name) is Some(outer_index) {
        let alias_index = space.register(Some(name))
        push_section(
          state,
          Alias([{ sort, target: Outer(depth + 1, outer_index), }]),
        )
        return alias_index
      }
    }
    raise Unsupported("unknown \{context} reference '\{name}'")
  }
  resolve_reference(expr, space.names, context)
}

///|
fn resolve_type_reference(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  resolve_scoped_reference(
    expr,
    state,
    state.type_space,
    state.outer_type_scopes,
    Type,
    "type",
  )
}

///|
fn resolve_component_reference(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  resolve_scoped_reference(
    expr,
    state,
    state.component_space,
    state.outer_component_scopes,
    Component,
    "component",
  )
}

///|
fn resolve_core_type_reference(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  resolve_scoped_reference(
    expr,
    state,
    state.core_type_space,
    state.outer_core_type_scopes,
    Core(@model.CORE_SORT_TYPE),
    "core type",
  )
}

///|
fn resolve_core_module_reference(
  expr : SExpr,
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  resolve_scoped_reference(
    expr,
    state,
    state.core_module_space,
    state.outer_core_module_scopes,
    Core(@model.CORE_SORT_MODULE),
    "core module",
  )
}

///|
/// Unified `(alias outer <count-or-$scope> <idx-or-$target> ...)` resolver
/// shared across component-level aliases, inline component/instance type
/// descriptors, and core module type declarations.
///
/// `current_scope_name` / `current_bindings` represent `count == 0` (the active
/// scope), while `outer_scope_names[d]` / `outer_scopes[d]` represent
/// `count == d + 1`.
fn resolve_outer_alias_target(
  count_expr : SExpr,
  target_expr : SExpr,
  current_scope_name : String?,
  current_bindings : Array[NamedBinding],
  outer_scope_names : Array[String?],
  outer_scopes : Array[Array[NamedBinding]],
  context : String,
) -> (Int32, Int32) raise ComponentTextError {
  let count = match count_expr {
    Atom(count_atom) =>
      if parse_decimal_index(count_atom) is Some(c) {
        c
      } else if count_atom.has_prefix("$") {
        if current_scope_name == Some(count_atom) {
          0
        } else {
          let mut matched_depth : Int32? = None
          for d, scope_name in outer_scope_names {
            if scope_name == Some(count_atom) {
              matched_depth = Some(d + 1)
              break
            }
          }
          match matched_depth {
            Some(depth) => depth
            None =>
              if target_expr is Atom(target_name) && target_name.has_prefix("$") {
                let mut found : Int32? = None
                for d, scope in outer_scopes {
                  if lookup_named_index(scope, target_name) is Some(_) {
                    found = Some(d + 1)
                    break
                  }
                }
                found.unwrap_or(0)
              } else {
                0
              }
          }
        }
      } else {
        raise Unsupported("outer alias count must be a decimal index for now")
      }
    _ => raise Unsupported("outer alias count must be a decimal index for now")
  }
  let target_idx = if target_expr is Atom(target_name) &&
    target_name.has_prefix("$") {
    if count == 0 &&
      lookup_named_index(current_bindings, target_name) is Some(i) {
      i
    } else if count > 0 &&
      count <= outer_scopes.length() &&
      lookup_named_index(outer_scopes[count - 1], target_name) is Some(i) {
      i
    } else if lookup_named_index(current_bindings, target_name) is Some(i) {
      i
    } else if !outer_scopes.is_empty() &&
      lookup_named_index(outer_scopes[0], target_name) is Some(i) {
      i
    } else {
      raise Unsupported("unknown \{context} reference '\{target_name}'")
    }
  } else {
    resolve_reference(target_expr, current_bindings, context)
  }
  (count, target_idx)
}
