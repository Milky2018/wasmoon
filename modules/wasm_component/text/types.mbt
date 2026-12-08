///|
/// Component Model value types, function signatures, type bounds, and
/// Section 7 (`type`) declarations.

///|
priv enum StructuralTypePosition {
  Declaration
  Value
  InlineValue
}

///|
fn parse_prim_valtype(name : String) -> @model.PrimValType? {
  match name {
    "float32" => Some(F32)
    "float64" => Some(F64)
    "str" => Some(String)
    _ => @model.PrimValType::from_name(name)
  }
}

///|
fn add_typedef_entry(
  state : ComponentBuildState,
  td : @model.TypeDef,
  name_opt : String?,
) -> Int32 {
  let type_bytes = @encoder.encode_typedef(td)
  let idx = state.type_space.reserve()
  if !state.type_indices.contains(type_bytes) {
    state.type_indices.set(type_bytes, idx)
  }
  push_section(state, Type([td]))
  bind_named_index(state.type_space.names, name_opt, idx)
  idx
}

///|
fn ensure_typedef(state : ComponentBuildState, td : @model.TypeDef) -> Int32 {
  let type_bytes = @encoder.encode_typedef(td)
  match state.type_indices.get(type_bytes) {
    Some(index) => index
    None => add_typedef_entry(state, td, None)
  }
}

///|
fn ensure_func_type(state : ComponentBuildState, ft : @model.FuncType) -> Int32 {
  ensure_typedef(state, FuncType(ft))
}

///|
fn ensure_empty_component_type(state : ComponentBuildState) -> Int32 {
  ensure_typedef(state, ComponentType([]))
}

///|
fn ensure_empty_instance_type(state : ComponentBuildState) -> Int32 {
  ensure_typedef(state, InstanceTypeEmpty)
}

///|
fn parse_type_use(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if field.length() != 2 {
    raise Unsupported("type use must be `(type <index-or-id>)`")
  }
  resolve_type_reference(field[1], state)
}

///|
fn parse_core_type_use(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Int32 raise ComponentTextError {
  if field.length() != 2 {
    raise Unsupported("core type use must be `(type <index-or-id>)`")
  }
  resolve_core_type_reference(field[1], state)
}

///|
fn parse_type_bound_with(
  bound_expr : SExpr,
  resolve_type : (SExpr) -> Int32 raise ComponentTextError,
) -> @model.TypeBound raise ComponentTextError {
  let bound = if bound_expr is List(items) {
    items
  } else {
    raise Unsupported("type bound must be a list")
  }
  if bound.length() == 2 && bound[0] is Atom("eq") {
    return Eq(resolve_type(bound[1]))
  }
  if bound.length() == 2 &&
    bound[0] is Atom("sub") &&
    bound[1] is Atom("resource") {
    return SubResource
  }
  raise Unsupported("unsupported type bound")
}

///|
fn parse_type_bound(
  bound_expr : SExpr,
  state : ComponentBuildState,
) -> @model.TypeBound raise ComponentTextError {
  parse_type_bound_with(bound_expr, expr => {
    match expr {
      List([Atom("type"), ..]) => {
        let sort_ref = parse_component_sort_ref(expr, state)
        guard sort_ref.sortidx.sort is Type else {
          raise Unsupported("expected type reference")
        }
        sort_ref.sortidx.idx
      }
      _ => resolve_reference(expr, state.type_space.names, "type")
    }
  })
}

///|
fn make_handle_typedef(head : String, index : Int32) -> @model.TypeDef {
  if head == "own" {
    Own(index)
  } else {
    Borrow(index)
  }
}

///|
fn parse_valtype(
  expr : SExpr,
  state : ComponentBuildState,
) -> @model.ValType raise ComponentTextError {
  if expr is Atom(name) {
    if parse_prim_valtype(name) is Some(prim) {
      return Prim(prim)
    }
    if name.has_prefix("$") || parse_decimal_index(name) is Some(_) {
      return TypeIdx(resolve_type_reference(expr, state))
    }
    raise Unsupported("unsupported value type '\{name}'")
  }
  if expr is List(items) {
    if items.length() == 2 && items[0] is Atom("type") {
      return TypeIdx(resolve_type_reference(items[1], state))
    }
    if items is [Atom("own" | "borrow" as head), target] {
      let unwrapped = unwrap_sort_index_expr(target, "type")
      let index = resolve_type_reference(unwrapped, state)
      return TypeIdx(ensure_typedef(state, make_handle_typedef(head, index)))
    }
    if items is [Atom(head), ..] {
      let parse_value = fn(
        value : SExpr,
      ) -> @model.ValType raise ComponentTextError {
        parse_valtype(value, state)
      }
      if parse_structural_typedef(head, items, Value, parse_value) is Some(td) {
        return TypeIdx(ensure_typedef(state, td))
      }
    }
  }
  raise Unsupported("unsupported non-atom value type")
}

///|
fn parse_func_fields(
  desc : Array[SExpr],
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.FuncType raise ComponentTextError {
  let params : Array[@model.Param] = []
  let mut result : @model.ValType? = None
  let mut is_async = false
  let mut index = 1
  if index < desc.length() && desc[index] is Atom(name) && name.has_prefix("$") {
    index += 1
  }
  while index < desc.length() {
    let field = desc[index]
    index += 1
    if field is List(items) {
      if items.is_empty() {
        raise Unsupported("empty func field")
      }
      if items[0] is Atom("param") {
        if items.length() == 2 {
          let ty = parse_value(items[1])
          params.push({ label: "p\{params.length()}", ty, })
          continue
        }
        if items.length() == 3 {
          let label = match items[1] {
            Str(_, _) | Atom(_) => parse_name_text(items[1], "param label")
            _ => raise Unsupported("unsupported param label")
          }
          let ty = parse_value(items[2])
          params.push({ label, ty, })
          continue
        }
        raise Unsupported("unsupported param field")
      }
      if items[0] is Atom("result") {
        if result is Some(_) {
          raise Unsupported("multiple result fields are not supported")
        }
        if items.length() == 2 {
          result = Some(parse_value(items[1]))
          continue
        }
        raise Unsupported("unsupported result field")
      }
      raise Unsupported("unsupported func field")
    }
    if field is Atom("async") {
      is_async = true
      continue
    }
    raise Unsupported("unsupported func declaration item")
  }
  { is_async, params, result, }
}

///|
fn parse_func_sig(
  desc : Array[SExpr],
  state : ComponentBuildState,
) -> @model.FuncType raise ComponentTextError {
  parse_func_fields(desc, expr => parse_valtype(expr, state))
}

///|
fn parse_record_typedef(
  body : Array[SExpr],
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.TypeDef raise ComponentTextError {
  let fields : Array[@model.RecordField] = []
  for i in 1..<body.length() {
    let field_items = if body[i] is List(items) {
      items
    } else {
      raise Unsupported("record field must be a list")
    }
    if field_items.length() < 3 || !(field_items[0] is Atom("field")) {
      raise Unsupported("record field must be `(field <name> <type>)`")
    }
    let name_index = if parse_optional_identifier(field_items, 1) is Some(_) {
      2
    } else {
      1
    }
    if name_index + 1 >= field_items.length() {
      raise Unsupported("record field is missing type")
    }
    let label = parse_name_text(field_items[name_index], "record field name")
    let ty = parse_value(field_items[name_index + 1])
    fields.push({ label, ty, })
  }
  Record(fields)
}

///|
fn resolve_variant_case_ref(
  expr : SExpr,
  case_ids : Array[NamedBinding],
) -> Int32 raise ComponentTextError {
  if expr is Atom(text) {
    if text.has_prefix("$") {
      if lookup_named_index(case_ids, text) is Some(idx) {
        return idx
      }
      raise Unsupported("unknown variant case '\{text}'")
    }
    if parse_decimal_index(text) is Some(idx) {
      return idx
    }
  }
  raise Unsupported("variant case refine must be an index or identifier")
}

///|
fn parse_variant_typedef(
  body : Array[SExpr],
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.TypeDef raise ComponentTextError {
  let cases : Array[@model.VariantCase] = []
  let case_ids : Array[NamedBinding] = []
  for i in 1..<body.length() {
    let case_items = if body[i] is List(items) {
      items
    } else {
      raise Unsupported("variant case must be a list")
    }
    if case_items.length() < 2 || !(case_items[0] is Atom("case")) {
      raise Unsupported("variant case must start with `case`")
    }
    let case_id = parse_optional_identifier(case_items, 1)
    let label_index = if case_id is Some(_) { 2 } else { 1 }
    if label_index >= case_items.length() {
      raise Unsupported("variant case is missing name")
    }
    let label = parse_name_text(case_items[label_index], "variant case name")
    let mut ty : @model.ValType? = None
    let mut refines_expr_opt : SExpr? = None
    for j in (label_index + 1)..<case_items.length() {
      let item = case_items[j]
      if item is List(refines_items) &&
        refines_items.length() == 2 &&
        refines_items[0] is Atom("refines") {
        refines_expr_opt = Some(refines_items[1])
        continue
      }
      if ty is Some(_) {
        raise Unsupported("variant case payload must appear at most once")
      }
      ty = Some(parse_value(item))
    }
    let refines = match refines_expr_opt {
      Some(refines_expr) =>
        Some(resolve_variant_case_ref(refines_expr, case_ids))
      None => None
    }
    cases.push({ label, ty, refines, })
    bind_named_index(case_ids, case_id, i - 1)
  }
  Variant(cases)
}

///|
fn parse_tuple_typedef(
  body : Array[SExpr],
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.TypeDef raise ComponentTextError {
  let items : Array[@model.ValType] = []
  for i in 1..<body.length() {
    items.push(parse_value(body[i]))
  }
  Tuple(items)
}

///|
fn parse_case_names(
  body : Array[SExpr],
) -> Array[String] raise ComponentTextError {
  let names : Array[String] = []
  for i in 1..<body.length() {
    names.push(parse_name_text(body[i], "case name"))
  }
  names
}

///|
fn parse_result_typedef(
  body : Array[SExpr],
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.TypeDef raise ComponentTextError {
  let mut ok : @model.ValType? = None
  let mut err : @model.ValType? = None
  for i in 1..<body.length() {
    let item = body[i]
    if item is List(parts) && parts.length() == 2 && parts[0] is Atom("error") {
      if err is Some(_) {
        raise Unsupported("result error type must appear at most once")
      }
      err = Some(parse_value(parts[1]))
      continue
    }
    if ok is Some(_) {
      raise Unsupported("result ok type must appear at most once")
    }
    ok = Some(parse_value(item))
  }
  Result(ok, err)
}

///|
/// Type declarations accept fixed lists. Inline value types retain their
/// original subset, and both scopes supply their own value type resolution.
fn parse_structural_typedef(
  head : String,
  body : Array[SExpr],
  position : StructuralTypePosition,
  parse_value : (SExpr) -> @model.ValType raise ComponentTextError,
) -> @model.TypeDef? raise ComponentTextError {
  match head {
    "record" if !(position is InlineValue) =>
      Some(parse_record_typedef(body, parse_value))
    "variant" if !(position is InlineValue) =>
      Some(parse_variant_typedef(body, parse_value))
    "tuple" => Some(parse_tuple_typedef(body, parse_value))
    "flags" if !(position is InlineValue) => Some(Flags(parse_case_names(body)))
    "enum" if !(position is InlineValue) => Some(Enum(parse_case_names(body)))
    "result" => Some(parse_result_typedef(body, parse_value))
    "list" | "option" => {
      let fixed_list = head == "list" && body.length() == 3
      if body.length() != 2 && !(position is Declaration && fixed_list) {
        if position is Declaration {
          raise Unsupported(
            if head == "list" {
              "list type must be `(list <valtype> [length])`"
            } else {
              "option type must be `(option <valtype>)`"
            },
          )
        }
        return None
      }
      let elem_ty = parse_value(body[1])
      if fixed_list {
        let len = parse_u32_literal(body[2], "fixed-list length")
        Some(FixedList(elem_ty, len))
      } else if head == "list" {
        Some(List(elem_ty))
      } else {
        Some(Option(elem_ty))
      }
    }
    "future" | "stream" => {
      if body.length() > 2 {
        raise Unsupported(
          if position is InlineValue {
            "\{head} type takes at most one payload type"
          } else {
            "future/stream type takes at most one payload type"
          },
        )
      }
      let payload = if body.length() == 2 {
        Some(parse_value(body[1]))
      } else {
        None
      }
      if head == "future" {
        Some(Future(payload))
      } else {
        Some(Stream(payload))
      }
    }
    _ => None
  }
}

///|
fn parse_resource_typedef(
  body : Array[SExpr],
  state : ComponentBuildState,
) -> @model.TypeDef raise ComponentTextError {
  if body.length() < 2 {
    raise Unsupported("resource type is missing `(rep ...)`")
  }
  let rep_field = if body[1] is List(items) {
    items
  } else {
    raise Unsupported("resource `(rep ...)` must be a list")
  }
  if rep_field.length() != 2 || !(rep_field[0] is Atom("rep")) {
    raise Unsupported("resource representation must be `(rep <corevaltype>)`")
  }
  let rep = parse_core_valtype_opcode(rep_field[1])
  let mut dtor_idx : Int32? = None
  for i in 2..<body.length() {
    let field = if body[i] is List(items) {
      items
    } else {
      raise Unsupported("resource option must be a list")
    }
    if field.length() == 2 && field[0] is Atom("dtor") {
      dtor_idx = Some(parse_core_func_ref(field[1], state))
      continue
    }
    raise Unsupported("unsupported resource type option")
  }
  ResourceType(-1, rep, dtor_idx, GuestDefined)
}

///|
fn parse_type_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 2 {
    raise Unsupported("type declaration is missing a body")
  }
  let name_opt = parse_optional_identifier(field, 1)
  let mut body_index = if name_opt is Some(_) { 2 } else { 1 }
  let exports : Array[String] = []
  while body_index < field.length() {
    if field[body_index] is List(items) &&
      items.length() == 2 &&
      items[0] is Atom("export") {
      exports.push(parse_name_text(items[1], "type export name"))
      body_index += 1
      continue
    }
    break
  }
  if body_index >= field.length() {
    raise Unsupported("type declaration is missing a body")
  }
  if body_index + 1 != field.length() {
    raise Unsupported("type declaration currently supports one body expression")
  }

  let td : @model.TypeDef = match field[body_index] {
    Atom(name) =>
      match parse_prim_valtype(name) {
        Some(prim) => DefValType(prim)
        None => raise Unsupported("unsupported type declaration")
      }
    List([]) => raise Unsupported("type declaration body is empty")
    List([Atom("func"), ..] as items) => FuncType(parse_func_sig(items, state))
    List([Atom("own" | "borrow" as head), ..] as items) => {
      if items.length() != 2 {
        raise Unsupported("\{head} type must be `(\{head} <type>)`")
      }
      make_handle_typedef(
        head,
        resolve_reference(
          unwrap_sort_index_expr(items[1], "type"),
          state.type_space.names,
          "type",
        ),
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
      )
    List([Atom("instance"), ..] as items) =>
      parse_inline_descriptor_typedef(
        items,
        1,
        state,
        is_component=false,
        scope_name=name_opt,
      )
    List([Atom(head), ..] as items) => {
      let parse_value = fn(
        value : SExpr,
      ) -> @model.ValType raise ComponentTextError {
        parse_valtype(value, state)
      }
      match parse_structural_typedef(head, items, Declaration, parse_value) {
        Some(td) => td
        None => raise Unsupported("unsupported type declaration")
      }
    }
    List(_) => raise Unsupported("type declaration head must be an atom")
    _ => raise Unsupported("unsupported type declaration")
  }
  let type_idx = add_typedef_entry(state, td, name_opt)
  for export_name in exports {
    push_export_decl(state, {
      name: Plain(@utf8.encode(export_name)),
      attributes: [],
      sortidx: { sort: Type, idx: type_idx, },
      desc: None,
    })
    finalize_export(state, Type, None)
  }
}
