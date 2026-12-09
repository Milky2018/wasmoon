///|
/// Top-level Component Model WAT entry point and nested component compilation.

///|
fn compile_component_expr_with_outer(
  expr : Array[SExpr],
  outer_scope_names : Array[String?],
  outer_type_scopes : Array[Array[NamedBinding]],
  outer_core_type_scopes : Array[Array[NamedBinding]],
  outer_component_scopes : Array[Array[NamedBinding]],
  outer_core_module_scopes : Array[Array[NamedBinding]],
) -> Bytes raise ComponentTextError {
  if expr.is_empty() {
    raise ParseError("empty list is not a component")
  }
  if !(expr[0] is Atom("component")) {
    raise ParseError("expected (component ...)")
  }

  let mut field_index = 1
  if field_index < expr.length() && expr[field_index] is Atom("definition") {
    field_index += 1
  }
  let mut self_name : String? = None
  if field_index < expr.length() &&
    expr[field_index] is Atom(name) &&
    name.has_prefix("$") {
    self_name = Some(name)
    field_index += 1
  }

  let state = ComponentBuildState(
    self_name, outer_scope_names, outer_type_scopes, outer_core_type_scopes, outer_component_scopes,
    outer_core_module_scopes,
  )

  for index in field_index..<expr.length() {
    let field_expr = expr[index]
    let field = if field_expr is List(items) {
      items
    } else {
      raise ParseError("component fields must be lists")
    }
    if field.is_empty() {
      raise ParseError("empty component field")
    }
    match field[0] {
      Atom("import") => parse_import(field, state)
      Atom("component") => {
        let name_opt = parse_optional_identifier(field, 1)
        let body_start = if name_opt is Some(_) { 2 } else { 1 }
        let export_names : Array[String] = []
        let mut nested_start = body_start
        while nested_start < field.length() {
          let export_item = if field[nested_start] is List(items) {
            items
          } else {
            break
          }
          if export_item.length() == 2 && export_item[0] is Atom("export") {
            export_names.push(
              parse_name_text(export_item[1], "component export name"),
            )
            nested_start += 1
            continue
          }
          break
        }
        if nested_start < field.length() &&
          field[nested_start] is List([Atom("import"), import_name]) {
          let desc : Array[SExpr] = [Atom("component")]
          if name_opt is Some(name) {
            desc.push(Atom(name))
          }
          for i in (nested_start + 1)..<field.length() {
            desc.push(field[i])
          }
          let component_idx = state.component_space.next
          parse_import([Atom("import"), import_name, List(desc)], state)
          for export_name in export_names {
            push_export_decl(state, {
              name: Plain(@utf8.encode(export_name)),
              attributes: [],
              sortidx: { sort: Component, idx: component_idx, },
              desc: None,
            })
            finalize_export(state, Component, None)
          }
          continue
        }
        let next_outer_names : Array[String?] = [
          state.self_name,
          ..state.outer_scope_names,
        ]
        let next_outer_type_scopes : Array[Array[NamedBinding]] = [
          state.type_space.names,
          ..state.outer_type_scopes,
        ]
        let next_outer_core_type_scopes : Array[Array[NamedBinding]] = [
          state.core_type_space.names,
          ..state.outer_core_type_scopes,
        ]
        let next_outer_component_scopes : Array[Array[NamedBinding]] = [
          state.component_space.names,
          ..state.outer_component_scopes,
        ]
        let next_outer_core_module_scopes : Array[Array[NamedBinding]] = [
          state.core_module_space.names,
          ..state.outer_core_module_scopes,
        ]
        let nested_expr : Array[SExpr] = [Atom("component")]
        if name_opt is Some(name) {
          nested_expr.push(Atom(name))
        }
        for i in nested_start..<field.length() {
          nested_expr.push(field[i])
        }
        let nested = compile_component_expr_with_outer(
          nested_expr, next_outer_names, next_outer_type_scopes, next_outer_core_type_scopes,
          next_outer_component_scopes, next_outer_core_module_scopes,
        )
        push_nested_component(state, nested)
        let component_idx = state.component_space.register(name_opt)
        for export_name in export_names {
          push_export_decl(state, {
            name: Plain(@utf8.encode(export_name)),
            attributes: [],
            sortidx: { sort: Component, idx: component_idx, },
            desc: None,
          })
          finalize_export(state, Component, None)
        }
      }
      Atom("type") => parse_type_field(field, state)
      Atom("core") => parse_core_field(field, state)
      Atom("instance") => parse_instance_field(field, state)
      Atom("alias") => parse_alias_field(field, state)
      Atom("func") => parse_func_field(field, state)
      Atom("canon") => parse_canon_field(field, state)
      Atom("start") => parse_start_field(field, state)
      Atom("export") => parse_export_field(field, state)
      _ => {
        let head_name = expr_head_atom(field_expr).unwrap_or("<unknown>")
        raise Unsupported("unsupported component field '\{head_name}'")
      }
    }
  }

  let out = @binary.Writer()
  @encoder.write_preamble(out)
  for item in state.sections_ordered {
    match item {
      Section(section) => @encoder.append_component_section(out, section)
      NestedComponent(bytes) =>
        @encoder.append_raw_section(out, @model.SECTION_COMPONENT, bytes)
    }
  }
  out.to_bytes()
}

///|
fn parse_start_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise ParseError("start declaration requires a function reference")
  }
  let func_idx = parse_component_func_ref(field[1], state)
  let args : Array[Int32] = []
  let result_names : Array[String?] = []
  let mut saw_result = false
  for i in 2..<field.length() {
    match field[i] {
      List([Atom("value"), ..]) if !saw_result =>
        args.push(parse_component_sort_ref(field[i], state).sortidx.idx)
      List([Atom("result"), ..] as res_items) => {
        saw_result = true
        if res_items.length() != 2 {
          raise Unsupported("start result must be `(result (value [$id]))`")
        }
        guard res_items[1] is List([Atom("value"), ..] as val_items) else {
          raise Unsupported("start result must be `(result (value [$id]))`")
        }
        if val_items.length() == 1 {
          result_names.push(None)
        } else if val_items.length() == 2 {
          guard parse_optional_identifier(val_items, 1) is Some(id) else {
            raise Unsupported(
              "start result `(value ...)` operand must be an identifier",
            )
          }
          result_names.push(Some(id))
        } else {
          raise Unsupported("start result `(value ...)` expects at most one id")
        }
      }
      _ => raise Unsupported("unsupported start operand")
    }
  }
  push_section(
    state,
    Start({ func_idx, args, results: result_names.length(), }),
  )
  for name_opt in result_names {
    ignore(state.value_space.register(name_opt))
  }
}

///|
fn compile_component_expr(
  expr : Array[SExpr],
) -> Bytes raise ComponentTextError {
  compile_component_expr_with_outer(expr, [], [], [], [], [])
}

///|
pub fn parse_component_wat(input : String) -> Bytes raise ComponentTextError {
  let reader = TextReader(input)
  let root = parse_sexpr(reader)
  reader.skip_ws_and_comments()
  if !reader.is_eof() {
    raise ParseError("trailing tokens after component form")
  }
  if root is List(items) {
    if items.length() >= 2 && items[0] is Atom("component") {
      let mut index = 1
      if index < items.length() && items[index] is Atom("definition") {
        index += 1
      }
      if index < items.length() &&
        items[index] is Atom(name) &&
        name.has_prefix("$") {
        index += 1
      }
      if index < items.length() && items[index] is Atom("binary") {
        index += 1
        let out : Array[Byte] = []
        for i in index..<items.length() {
          if items[i] is Str(bytes, _) {
            for b in bytes {
              out.push(b)
            }
          } else {
            raise Unsupported("component binary form expects string segments")
          }
        }
        let bytes = Bytes::from_array(out)
        ignore(@model.parse_component(bytes)) catch {
          e => raise ParseError("\{e}")
        }
        return bytes
      }
    }
    compile_component_expr(items)
  } else {
    raise ParseError("expected a single (component ...) form")
  }
}
