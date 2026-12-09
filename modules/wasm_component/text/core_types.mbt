///|
/// Core WebAssembly function and module type parsing for Component Model
/// Section 3 (`core:type`) and inline core type declarations.

///|
fn parse_core_valtype_opcode(expr : SExpr) -> Int32 raise ComponentTextError {
  if expr is Atom(name) {
    match name {
      "i32" => @model.CORE_VALTYPE_I32
      "i64" => @model.CORE_VALTYPE_I64
      "f32" => @model.CORE_VALTYPE_F32
      "f64" => @model.CORE_VALTYPE_F64
      "v128" => @model.CORE_VALTYPE_V128
      "funcref" => @model.CORE_VALTYPE_FUNCREF
      "externref" => @model.CORE_VALTYPE_EXTERNREF
      _ => raise Unsupported("unsupported core value type '\{name}'")
    }
  } else {
    raise Unsupported("unsupported core value type")
  }
}

///|
fn parse_context_core_valtype(
  expr : SExpr,
) -> @types.ValueType raise ComponentTextError {
  if expr is Atom(name) {
    match name {
      "i32" => I32
      "i64" => I64
      "f32" => F32
      "f64" => F64
      "v128" => V128
      "funcref" => FuncRef
      "externref" => ExternRef
      _ => raise Unsupported("unsupported core value type '\{name}'")
    }
  } else {
    raise Unsupported("unsupported core value type")
  }
}

///|
fn parse_core_heap_type(
  expr : SExpr,
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreHeapType raise ComponentTextError {
  if expr is Atom(name) {
    if name.has_prefix("$") {
      if lookup_named_index(core_type_names, name) is Some(idx) {
        return Concrete(idx)
      }
      raise Unsupported("unknown core type reference '\{name}'")
    }
    if parse_decimal_index(name) is Some(idx) {
      return Concrete(idx)
    }
    match name {
      "func" | "funcref" => return Func
      "extern" | "externref" => return Extern
      "any" => return Any
      "eq" => return Eq
      "i31" => return I31
      "struct" => return Struct
      "array" => return Array
      "none" => return None_
      "nofunc" => return NoFunc
      "noextern" => return NoExtern
      "exn" => return Exn
      "noexn" => return NoExn
      _ => raise Unsupported("unsupported core heap type '\{name}'")
    }
  }
  raise Unsupported("unsupported core heap type")
}

///|
fn parse_core_storage_type(
  expr : SExpr,
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreStorageType raise ComponentTextError {
  if expr is Atom("i8") {
    return I8
  }
  if expr is Atom("i16") {
    return I16
  }
  Val(parse_core_valtype(expr, core_type_names))
}

///|
fn parse_core_field_type(
  expr : SExpr,
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreFieldType raise ComponentTextError {
  if expr is List([Atom("mut"), inner]) {
    return {
      storage: parse_core_storage_type(inner, core_type_names),
      mutable: true,
    }
  }
  { storage: parse_core_storage_type(expr, core_type_names), mutable: false, }
}

///|
fn parse_core_composite_type(
  body : Array[SExpr],
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreCompositeType raise ComponentTextError {
  if body.is_empty() {
    raise Unsupported("empty core composite type")
  }
  if body[0] is Atom("func") {
    return Func(parse_core_func_type(body, core_type_names))
  }
  if body[0] is Atom("array") {
    if body.length() != 2 {
      raise Unsupported("core array type must be `(array <fieldtype>)`")
    }
    let elem = match body[1] {
      List([Atom("field"), ..] as field_items) => {
        let mut idx = 1
        if idx < field_items.length() &&
          field_items[idx] is Atom(name) &&
          name.has_prefix("$") {
          idx += 1
        }
        if idx + 1 != field_items.length() {
          raise Unsupported("core array field must contain one storage type")
        }
        parse_core_field_type(field_items[idx], core_type_names)
      }
      other => parse_core_field_type(other, core_type_names)
    }
    return Array(elem)
  }
  if body[0] is Atom("struct") {
    let fields : Array[@encoder.CoreFieldType] = []
    for i in 1..<body.length() {
      match body[i] {
        List([Atom("field"), ..] as field_items) => {
          let mut idx = 1
          if idx < field_items.length() &&
            field_items[idx] is Atom(name) &&
            name.has_prefix("$") {
            idx += 1
          }
          if idx >= field_items.length() {
            raise Unsupported("core struct field is missing storage type")
          }
          for j in idx..<field_items.length() {
            fields.push(parse_core_field_type(field_items[j], core_type_names))
          }
        }
        other => fields.push(parse_core_field_type(other, core_type_names))
      }
    }
    return Struct(fields)
  }
  raise Unsupported("unsupported core composite type")
}

///|
fn parse_core_subtype(
  body : Array[SExpr],
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreSubType raise ComponentTextError {
  if body.is_empty() {
    raise Unsupported("empty core subtype")
  }
  if body[0] is Atom("sub") {
    let mut idx = 1
    let mut final_ = false
    if idx < body.length() && body[idx] is Atom("final") {
      final_ = true
      idx += 1
    }
    let supertypes : Array[Int32] = []
    while idx < body.length() {
      match body[idx] {
        List(comp_items) => {
          if idx + 1 != body.length() {
            raise Unsupported("trailing items in core `sub` declaration")
          }
          return {
            final_,
            supertypes,
            composite: parse_core_composite_type(comp_items, core_type_names),
          }
        }
        sup_expr => {
          let sup_idx = if sup_expr is Atom(name) && name.has_prefix("$") {
            match lookup_named_index(core_type_names, name) {
              Some(found) => found
              None =>
                raise Unsupported("unknown core supertype reference '\{name}'")
            }
          } else {
            parse_u32_literal(sup_expr, "core supertype index")
          }
          supertypes.push(sup_idx)
          idx += 1
        }
      }
    }
    raise Unsupported("core `sub` declaration is missing composite type")
  }
  {
    final_: true,
    supertypes: [],
    composite: parse_core_composite_type(body, core_type_names),
  }
}

///|
fn parse_core_valtype(
  expr : SExpr,
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreValType raise ComponentTextError {
  if expr is Atom(name) {
    return match name {
      "i32" => I32
      "i64" => I64
      "f32" => F32
      "f64" => F64
      "v128" => V128
      "funcref" => FuncRef
      "externref" => ExternRef
      "anyref" => Ref(true, Any)
      "eqref" => Ref(true, Eq)
      "i31ref" => Ref(true, I31)
      "structref" => Ref(true, Struct)
      "arrayref" => Ref(true, Array)
      "nullref" => Ref(true, None_)
      "nullfuncref" => Ref(true, NoFunc)
      "nullexternref" => Ref(true, NoExtern)
      "exnref" => Ref(true, Exn)
      "nullexnref" => Ref(true, NoExn)
      _ => raise Unsupported("unsupported core value type '\{name}'")
    }
  }
  if expr is List(items) {
    if items.length() == 2 && items[0] is Atom("ref") {
      return Ref(false, parse_core_heap_type(items[1], core_type_names))
    }
    if items.length() == 3 &&
      items[0] is Atom("ref") &&
      items[1] is Atom("null") {
      return Ref(true, parse_core_heap_type(items[2], core_type_names))
    }
  }
  raise Unsupported("unsupported core value type")
}

///|
fn parse_core_func_type(
  items : Array[SExpr],
  core_type_names : Array[NamedBinding],
) -> @encoder.CoreFuncType raise ComponentTextError {
  let params : Array[@encoder.CoreValType] = []
  let results : Array[@encoder.CoreValType] = []
  let mut index = 1
  if index < items.length() &&
    items[index] is Atom(name) &&
    name.has_prefix("$") {
    index += 1
  }
  while index < items.length() {
    let field = if items[index] is List(field_items) {
      field_items
    } else {
      raise Unsupported("unsupported core func type field")
    }
    index += 1
    if field.is_empty() {
      raise Unsupported("empty core func type field")
    }
    if field[0] is Atom("param") {
      let mut start = 1
      if start < field.length() &&
        field[start] is Atom(name) &&
        name.has_prefix("$") {
        start += 1
      }
      if start >= field.length() {
        raise Unsupported("core param field is missing type")
      }
      for i in start..<field.length() {
        params.push(parse_core_valtype(field[i], core_type_names))
      }
      continue
    }
    if field[0] is Atom("result") {
      if field.length() < 2 {
        raise Unsupported("core result field is missing type")
      }
      for i in 1..<field.length() {
        results.push(parse_core_valtype(field[i], core_type_names))
      }
      continue
    }
    raise Unsupported("unsupported core func type field")
  }
  { params, results, }
}

///|
fn parse_core_extern_type_for_module_type(
  desc : Array[SExpr],
  decls : Array[@encoder.CoreModuleTypeDecl],
  func_type_count : Int32,
  func_type_names : Array[NamedBinding],
) -> (@encoder.CoreExternDesc, Int32) raise ComponentTextError {
  if desc.is_empty() {
    raise Unsupported("core module extern type descriptor is empty")
  }
  let mut next_func_type_count = func_type_count
  let head = if desc[0] is Atom(name) {
    name
  } else {
    raise Unsupported("core module extern type must start with a sort atom")
  }

  if head == "func" {
    let mut type_use_opt : Int32? = None
    let filtered : Array[SExpr] = [Atom("func")]
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(_) {
      start = 2
    }
    for i in start..<desc.length() {
      let item = desc[i]
      if item is List(type_items) &&
        type_items.length() == 2 &&
        type_items[0] is Atom("type") {
        let idx = if type_items[1] is Atom(name) && name.has_prefix("$") {
          if lookup_named_index(func_type_names, name) is Some(idx) {
            idx
          } else {
            raise Unsupported("unknown core func type reference '\{name}'")
          }
        } else {
          parse_u32_literal(type_items[1], "core func type index")
        }
        type_use_opt = Some(idx)
        continue
      }
      filtered.push(item)
    }
    let type_idx = if type_use_opt is Some(type_idx) && filtered.length() == 1 {
      type_idx
    } else {
      let ft = parse_core_func_type(filtered, func_type_names)
      decls.push(Type(ft))
      let idx = next_func_type_count
      next_func_type_count += 1
      idx
    }
    return (Func(type_idx), next_func_type_count)
  }

  if head == "table" {
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(_) {
      start = 2
    }
    if start + 1 >= desc.length() {
      raise Unsupported(
        "core table type must be `(table <min> [<max>] <elemtype>)`",
      )
    }
    let elem_ty = parse_core_valtype(desc[desc.length() - 1], func_type_names)
    match elem_ty {
      FuncRef | ExternRef | Ref(_, _) => ()
      _ => raise Unsupported("core table elemtype must be a reference type")
    }
    let nlimits = desc.length() - start - 1
    let min = parse_u32_literal(desc[start], "table minimum")
    let max = if nlimits == 2 {
      Some(parse_u32_literal(desc[start + 1], "table maximum"))
    } else if nlimits == 1 {
      None
    } else {
      raise Unsupported(
        "core table type must be `(table <min> [<max>] <elemtype>)`",
      )
    }
    return (
      Table(elem_ty, { min, max, is_shared: false, is_64: false, }),
      next_func_type_count,
    )
  }

  if head == "memory" {
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(_) {
      start = 2
    }
    if start >= desc.length() {
      raise Unsupported("core memory type must be `(memory <min> [<max>])`")
    }
    let mut end = desc.length()
    let is_shared = if end > start && desc[end - 1] is Atom("shared") {
      end -= 1
      true
    } else {
      false
    }
    let nlimits = end - start
    let min = parse_u32_literal(desc[start], "memory minimum")
    let max = if nlimits == 2 {
      Some(parse_u32_literal(desc[start + 1], "memory maximum"))
    } else if nlimits == 1 {
      None
    } else {
      raise Unsupported("core memory type must be `(memory <min> [<max>])`")
    }
    return (
      Memory({ min, max, is_shared, is_64: false, }),
      next_func_type_count,
    )
  }

  if head == "global" {
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(_) {
      start = 2
    }
    if start >= desc.length() || start + 1 != desc.length() {
      raise Unsupported("core global type must be `(global <valtype>)`")
    }
    let (vt, mutable) = if desc[start] is List(items) {
      if items.length() == 2 && items[0] is Atom("mut") {
        (parse_core_valtype(items[1], func_type_names), true)
      } else {
        raise Unsupported(
          "core global mutability must be `(global (mut <valtype>))`",
        )
      }
    } else {
      (parse_core_valtype(desc[start], func_type_names), false)
    }
    return (Global(vt, mutable), next_func_type_count)
  }

  if head == "tag" {
    let mut start = 1
    if parse_optional_identifier(desc, 1) is Some(_) {
      start = 2
    }
    let type_idx = if start < desc.length() &&
      desc[start] is List(items) &&
      !items.is_empty() &&
      items[0] is Atom("type") {
      if items.length() != 2 {
        raise Unsupported("core tag type use must be `(type <index>)`")
      }
      if items[1] is Atom(name) && name.has_prefix("$") {
        if lookup_named_index(func_type_names, name) is Some(idx) {
          idx
        } else {
          raise Unsupported("unknown core func type reference '\{name}'")
        }
      } else {
        parse_u32_literal(items[1], "core tag type index")
      }
    } else {
      let func_items : Array[SExpr] = [Atom("func")]
      for i in start..<desc.length() {
        func_items.push(desc[i])
      }
      let ft = parse_core_func_type(func_items, func_type_names)
      decls.push(Type(ft))
      let idx = next_func_type_count
      next_func_type_count += 1
      idx
    }
    return (Tag(type_idx), next_func_type_count)
  }

  raise Unsupported("unsupported core module extern type '\{head}'")
}

///|
fn parse_core_module_typedef(
  items : Array[SExpr],
  start : Int32,
  state : ComponentBuildState,
  extra_outer_names~ : Array[String?] = [],
  extra_outer_core_types~ : Array[Array[NamedBinding]] = [],
) -> @encoder.CoreTypeDef raise ComponentTextError {
  let decls : Array[@encoder.CoreModuleTypeDecl] = []
  let mut func_type_count = 0
  let func_type_names : Array[NamedBinding] = []
  let outer_names : Array[String?] = [
    ..extra_outer_names,
    state.self_name,
    ..state.outer_scope_names,
  ]
  let outer_core_types : Array[Array[NamedBinding]] = [
    ..extra_outer_core_types,
    state.core_type_space.names,
    ..state.outer_core_type_scopes,
  ]

  for i in start..<items.length() {
    let field = if items[i] is List(field_items) {
      field_items
    } else {
      raise Unsupported("core module type declaration must be a list")
    }
    if field.is_empty() {
      raise Unsupported("core module type declaration is empty")
    }
    if field[0] is Atom("alias") {
      if field.length() == 5 && field[1] is Atom("outer") {
        let sort_spec = parse_alias_sort_spec(field[4])
        let is_core_type_alias = sort_spec.sort is Type ||
          sort_spec.sort is Core(@model.CORE_SORT_TYPE)
        if !is_core_type_alias {
          raise Unsupported("core module type alias must target `(type ...)`")
        }
        let (count, target_idx) = resolve_outer_alias_target(
          field[2],
          field[3],
          None,
          func_type_names,
          outer_names,
          outer_core_types,
          "core type",
        )
        decls.push(OuterCoreTypeAlias(count, target_idx))
        bind_named_index(func_type_names, sort_spec.name_opt, func_type_count)
        func_type_count += 1
        continue
      }
      raise Unsupported("unsupported core module type declaration")
    }
    if field[0] is Atom("import") {
      if field.length() != 4 {
        raise Unsupported(
          "core module type import must be `(import <module> <name> <type>)`",
        )
      }
      let mod_name = parse_name_text(field[1], "core module type import module")
      let import_name = parse_name_text(
        field[2],
        "core module type import name",
      )
      let type_desc = if field[3] is List(type_items) {
        type_items
      } else {
        raise Unsupported("core module type import descriptor must be a list")
      }
      let (extern_desc, next_count) = parse_core_extern_type_for_module_type(
        type_desc, decls, func_type_count, func_type_names,
      )
      func_type_count = next_count
      decls.push(Import(mod_name, import_name, extern_desc))
      continue
    }
    if field[0] is Atom("type") {
      let name_opt = parse_optional_identifier(field, 1)
      let body_index = if name_opt is Some(_) { 2 } else { 1 }
      if body_index >= field.length() || body_index + 1 != field.length() {
        raise Unsupported(
          "core module type declaration must define one type body",
        )
      }
      let body = if field[body_index] is List(type_items) {
        type_items
      } else {
        raise Unsupported("core module type body must be a list")
      }
      if body.is_empty() {
        raise Unsupported("unsupported core module type declaration")
      }
      let type_idx = func_type_count
      func_type_count += 1
      bind_named_index(func_type_names, name_opt, type_idx)
      if body[0] is Atom("func") {
        let ft = parse_core_func_type(body, func_type_names)
        decls.push(Type(ft))
      } else {
        let st = parse_core_subtype(body, func_type_names)
        decls.push(SubType(st))
      }
      continue
    }
    if field[0] is Atom("rec") {
      let sub_bodies : Array[Array[SExpr]] = []
      for j in 1..<field.length() {
        guard field[j] is List([Atom("type"), ..] as sub_field) else {
          raise Unsupported("core rec group must contain `(type ...)` entries")
        }
        let sub_name = parse_optional_identifier(sub_field, 1)
        let sub_body_idx = if sub_name is Some(_) { 2 } else { 1 }
        if sub_body_idx + 1 != sub_field.length() {
          raise Unsupported("core rec type entry must have one body")
        }
        guard sub_field[sub_body_idx] is List(sub_body) else {
          raise Unsupported("core rec type body must be a list")
        }
        let idx = func_type_count
        func_type_count += 1
        bind_named_index(func_type_names, sub_name, idx)
        sub_bodies.push(sub_body)
      }
      let subtypes = sub_bodies.map(b => parse_core_subtype(b, func_type_names))
      decls.push(Rec(subtypes))
      continue
    }
    if field[0] is Atom("export") {
      if field.length() != 3 {
        raise Unsupported(
          "core module type export must be `(export <name> <type>)`",
        )
      }
      let export_name = parse_name_text(
        field[1],
        "core module type export name",
      )
      let type_desc = if field[2] is List(type_items) {
        type_items
      } else {
        raise Unsupported("core module type export descriptor must be a list")
      }
      let (extern_desc, next_count) = parse_core_extern_type_for_module_type(
        type_desc, decls, func_type_count, func_type_names,
      )
      func_type_count = next_count
      decls.push(Export(export_name, extern_desc))
      continue
    }
    raise Unsupported("unsupported core module type declaration")
  }
  Module(decls)
}

///|
fn add_core_typedef_entry(
  state : ComponentBuildState,
  td : @encoder.CoreTypeDef,
  name_opt : String?,
) -> Int32 {
  let type_bytes = @encoder.encode_core_typedef(td)
  let idx = state.core_type_space.register(name_opt)
  if !state.core_type_indices.contains(type_bytes) {
    state.core_type_indices.set(type_bytes, idx)
  }
  push_section(state, CoreType(@encoder.encode_core_type_section([td])))
  idx
}

///|
fn ensure_core_typedef(
  state : ComponentBuildState,
  td : @encoder.CoreTypeDef,
) -> Int32 {
  let type_bytes = @encoder.encode_core_typedef(td)
  if state.core_type_indices.get(type_bytes) is Some(index) {
    return index
  }
  add_core_typedef_entry(state, td, None)
}

///|
fn ensure_empty_core_module_type(state : ComponentBuildState) -> Int32 {
  ensure_core_typedef(state, Module([]))
}

///|
fn parse_core_type_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  if field.length() < 3 {
    raise Unsupported("core type declaration is incomplete")
  }
  let name_opt = parse_optional_identifier(field, 2)
  let body_index = if name_opt is Some(_) { 3 } else { 2 }
  if body_index >= field.length() {
    raise Unsupported("core type declaration is missing a body")
  }
  if body_index + 1 != field.length() {
    raise Unsupported("core type declaration must define one body")
  }
  let body = if field[body_index] is List(items) {
    items
  } else {
    raise Unsupported("core type declaration body must be a list")
  }
  if body.is_empty() {
    raise Unsupported("core type declaration body is empty")
  }
  if body[0] is Atom("module") {
    let td = parse_core_module_typedef(body, 1, state)
    ignore(add_core_typedef_entry(state, td, name_opt))
    return
  }
  let scoped_names : Array[NamedBinding] = [..state.core_type_space.names]
  bind_named_index(scoped_names, name_opt, state.core_type_space.next)
  if body[0] is Atom("func") {
    let td : @encoder.CoreTypeDef = Func(
      parse_core_func_type(body, scoped_names),
    )
    ignore(add_core_typedef_entry(state, td, name_opt))
    return
  }
  if body[0] is (Atom("struct") | Atom("array") | Atom("sub")) {
    let st = parse_core_subtype(body, scoped_names)
    let td : @encoder.CoreTypeDef = Sub(st)
    ignore(add_core_typedef_entry(state, td, name_opt))
    return
  }
  raise Unsupported("unsupported core type declaration")
}

///|
fn parse_core_rec_field(
  field : Array[SExpr],
  state : ComponentBuildState,
) -> Unit raise ComponentTextError {
  let sub_bodies : Array[Array[SExpr]] = []
  for i in 2..<field.length() {
    guard field[i] is List([Atom("type"), ..] as sub_field) else {
      raise Unsupported("core rec group must contain `(type ...)` entries")
    }
    let name_opt = parse_optional_identifier(sub_field, 1)
    let body_idx = if name_opt is Some(_) { 2 } else { 1 }
    if body_idx + 1 != sub_field.length() {
      raise Unsupported("core rec type entry must have one body")
    }
    guard sub_field[body_idx] is List(sub_body) else {
      raise Unsupported("core rec type body must be a list")
    }
    ignore(state.core_type_space.register(name_opt))
    sub_bodies.push(sub_body)
  }
  let subtypes = sub_bodies.map(b => {
    parse_core_subtype(b, state.core_type_space.names)
  })
  push_section(
    state,
    CoreType(@encoder.encode_core_type_section([Rec(subtypes)])),
  )
}
