///|
fn valtype_uses_disallowed_resources(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  allowed_resource_type_idxs : Map[Int32, Int32],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() {
        false
      } else if visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let bad = match type_table[idx] {
          Some(Own(t)) | Some(Borrow(t)) =>
            allowed_resource_type_idxs.get(t) is None
          Some(Tuple(tys)) => {
            let mut bad = false
            for t in tys {
              if valtype_uses_disallowed_resources(
                  t, type_table, allowed_resource_type_idxs, visiting,
                ) {
                bad = true
                break
              }
            }
            bad
          }
          Some(Record(fields)) => {
            let mut bad = false
            for f in fields {
              if valtype_uses_disallowed_resources(
                  f.ty,
                  type_table,
                  allowed_resource_type_idxs,
                  visiting,
                ) {
                bad = true
                break
              }
            }
            bad
          }
          Some(Variant(cases)) => {
            let mut bad = false
            for c in cases {
              match c.ty {
                None => ()
                Some(t) =>
                  if valtype_uses_disallowed_resources(
                      t, type_table, allowed_resource_type_idxs, visiting,
                    ) {
                    bad = true
                    break
                  }
              }
            }
            bad
          }
          Some(Option(v)) =>
            valtype_uses_disallowed_resources(
              v, type_table, allowed_resource_type_idxs, visiting,
            )
          Some(Result(ok, err)) => {
            let ok_bad = match ok {
              None => false
              Some(v) =>
                valtype_uses_disallowed_resources(
                  v, type_table, allowed_resource_type_idxs, visiting,
                )
            }
            let err_bad = match err {
              None => false
              Some(v) =>
                valtype_uses_disallowed_resources(
                  v, type_table, allowed_resource_type_idxs, visiting,
                )
            }
            ok_bad || err_bad
          }
          Some(List(v)) =>
            valtype_uses_disallowed_resources(
              v, type_table, allowed_resource_type_idxs, visiting,
            )
          Some(Stream(v)) | Some(Future(v)) =>
            match v {
              None => false
              Some(inner) =>
                valtype_uses_disallowed_resources(
                  inner, type_table, allowed_resource_type_idxs, visiting,
                )
            }
          // Other type defs either don't contain resources or are validated elsewhere.
          _ => false
        }
        visiting.remove(idx) |> ignore
        bad
      }
  }
}

///|
fn functype_uses_disallowed_resources(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  allowed_resource_type_idxs : Map[Int32, Int32],
) -> Bool {
  let visiting : Map[Int32, Int32] = Map([])
  for p in ft.params {
    if valtype_uses_disallowed_resources(
        p.ty,
        type_table,
        allowed_resource_type_idxs,
        visiting,
      ) {
      return true
    }
  }
  match ft.result {
    None => false
    Some(r) =>
      valtype_uses_disallowed_resources(
        r, type_table, allowed_resource_type_idxs, visiting,
      )
  }
}

///|
fn typedef_requires_name_for_interface(td : @component.TypeDef) -> Bool {
  match td {
    Record(_) | Variant(_) | Flags(_) | Enum(_) | ResourceType(_, _, _, _) =>
      true
    _ => false
  }
}

///|
fn valtype_valid_in_interface(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  named_types : Map[Int32, Int32],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(_) => true
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() {
        true
      } else if visiting.get(idx) is Some(_) {
        true
      } else {
        match type_table[idx] {
          None => true
          Some(td) => {
            if typedef_requires_name_for_interface(td) &&
              named_types.get(idx) is None {
              return false
            }
            visiting.set(idx, 1)
            let ok = match td {
              DefValType(_) => true
              Tuple(tys) => {
                let mut ok = true
                for t in tys {
                  if !valtype_valid_in_interface(
                      t, type_table, resource_ids, named_types, visiting,
                    ) {
                    ok = false
                    break
                  }
                }
                ok
              }
              Record(fields) => {
                let mut ok = true
                for f in fields {
                  if !valtype_valid_in_interface(
                      f.ty,
                      type_table,
                      resource_ids,
                      named_types,
                      visiting,
                    ) {
                    ok = false
                    break
                  }
                }
                ok
              }
              Variant(cases) => {
                let mut ok = true
                for c in cases {
                  match c.ty {
                    None => ()
                    Some(t) =>
                      if !valtype_valid_in_interface(
                          t, type_table, resource_ids, named_types, visiting,
                        ) {
                        ok = false
                        break
                      }
                  }
                }
                ok
              }
              Option(v) =>
                valtype_valid_in_interface(
                  v, type_table, resource_ids, named_types, visiting,
                )
              Result(ok, err) => {
                let ok_ok = match ok {
                  None => true
                  Some(v) =>
                    valtype_valid_in_interface(
                      v, type_table, resource_ids, named_types, visiting,
                    )
                }
                let err_ok = match err {
                  None => true
                  Some(v) =>
                    valtype_valid_in_interface(
                      v, type_table, resource_ids, named_types, visiting,
                    )
                }
                ok_ok && err_ok
              }
              List(v) =>
                valtype_valid_in_interface(
                  v, type_table, resource_ids, named_types, visiting,
                )
              Own(idx) | Borrow(idx) =>
                valtype_valid_in_interface(
                  TypeIdx(idx),
                  type_table,
                  resource_ids,
                  named_types,
                  visiting,
                )
              // Nominal-ish types still need their payloads checked.
              Future(v) | Stream(v) =>
                match v {
                  None => true
                  Some(inner) =>
                    valtype_valid_in_interface(
                      inner, type_table, resource_ids, named_types, visiting,
                    )
                }
              _ => true
            }
            visiting.remove(idx) |> ignore
            ok
          }
        }
      }
  }
}

///|
fn valtype_valid_for_type_import_export(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  named_types : Map[Int32, Int32],
  visiting : Map[Int32, Int32],
) -> Bool {
  valtype_valid_for_type_import_export_inner(
    ty, type_table, resource_ids, named_types, visiting, false,
  )
}

///|
fn valtype_valid_for_type_import_export_inner(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  named_types : Map[Int32, Int32],
  visiting : Map[Int32, Int32],
  nested : Bool,
) -> Bool {
  match ty {
    Prim(_) => true
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() {
        true
      } else if visiting.get(idx) is Some(_) {
        true
      } else {
        match type_table[idx] {
          None => true
          Some(td) => {
            match td {
              Own(_) | Borrow(_) => if !nested { return false }
              FuncType(ft) =>
                return functype_valid_in_interface(
                  ft, type_table, resource_ids, named_types,
                )
              _ => ()
            }
            if typedef_requires_name_for_interface(td) &&
              named_types.get(idx) is None {
              return false
            }
            visiting.set(idx, 1)
            let ok = match td {
              DefValType(_) => true
              Tuple(tys) => {
                let mut ok = true
                for t in tys {
                  if !valtype_valid_for_type_import_export_inner(
                      t, type_table, resource_ids, named_types, visiting, true,
                    ) {
                    ok = false
                    break
                  }
                }
                ok
              }
              Record(fields) => {
                let mut ok = true
                for f in fields {
                  if !valtype_valid_for_type_import_export_inner(
                      f.ty,
                      type_table,
                      resource_ids,
                      named_types,
                      visiting,
                      true,
                    ) {
                    ok = false
                    break
                  }
                }
                ok
              }
              Variant(cases) => {
                let mut ok = true
                for c in cases {
                  match c.ty {
                    None => ()
                    Some(t) =>
                      if !valtype_valid_for_type_import_export_inner(
                          t, type_table, resource_ids, named_types, visiting, true,
                        ) {
                        ok = false
                        break
                      }
                  }
                }
                ok
              }
              Option(v) =>
                valtype_valid_for_type_import_export_inner(
                  v, type_table, resource_ids, named_types, visiting, true,
                )
              Result(ok_v, err_v) => {
                let ok_ok = match ok_v {
                  None => true
                  Some(v) =>
                    valtype_valid_for_type_import_export_inner(
                      v, type_table, resource_ids, named_types, visiting, true,
                    )
                }
                let err_ok = match err_v {
                  None => true
                  Some(v) =>
                    valtype_valid_for_type_import_export_inner(
                      v, type_table, resource_ids, named_types, visiting, true,
                    )
                }
                ok_ok && err_ok
              }
              List(v) =>
                valtype_valid_for_type_import_export_inner(
                  v, type_table, resource_ids, named_types, visiting, true,
                )
              Flags(_) | Enum(_) => true
              Own(idx) | Borrow(idx) =>
                valtype_valid_in_interface(
                  TypeIdx(idx),
                  type_table,
                  resource_ids,
                  named_types,
                  visiting,
                )
              ResourceType(_, _, _, _) => true
              Future(v) | Stream(v) =>
                match v {
                  None => true
                  Some(inner) =>
                    valtype_valid_for_type_import_export_inner(
                      inner, type_table, resource_ids, named_types, visiting, true,
                    )
                }
              InstanceTypeEmpty => true
              InstanceType(_) => true
              ComponentType(_) => true
              _ => false
            }
            visiting.remove(idx) |> ignore
            ok
          }
        }
      }
  }
}

///|
fn functype_valid_in_interface(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  named_types : Map[Int32, Int32],
) -> Bool {
  let visiting : Map[Int32, Int32] = Map([])
  for p in ft.params {
    if !valtype_valid_in_interface(
        p.ty,
        type_table,
        resource_ids,
        named_types,
        visiting,
      ) {
      return false
    }
  }
  match ft.result {
    None => true
    Some(r) =>
      valtype_valid_in_interface(
        r, type_table, resource_ids, named_types, visiting,
      )
  }
}

///|
fn instancetype_valid_for_use_as_interface(
  tyidx : Int32,
  type_table : Array[@component.TypeDef?],
  type_outers : Array[Array[@component.TypeDef?]],
) -> Bool {
  if tyidx < 0 || tyidx >= type_table.length() {
    return true
  }
  match type_table[tyidx] {
    Some(InstanceTypeEmpty) => true
    Some(InstanceType(decls)) => {
      let local_type_table : Array[@component.TypeDef?] = []
      let local_resource_ids : Array[Int32?] = []
      let local_named_types : Map[Int32, Int32] = Map([])
      let mut next_rid = 0
      fn push_local(td : @component.TypeDef?) -> Unit {
        local_type_table.push(td)
        match td {
          Some(ResourceType(_, _, _, _)) => {
            local_resource_ids.push(Some(next_rid))
            next_rid += 1
          }
          _ => local_resource_ids.push(None)
        }
      }

      for d in decls {
        match d {
          Type(t) => push_local(Some(t))
          AliasOuter(kind, count, idx) =>
            if kind == 0x03 {
              let td = outer_type_of_alias(type_outers, count, idx) catch {
                _ => None
              }
              push_local(td)
            }
          AliasInstanceExport(kind, _inst, _name) =>
            if kind == 0x03 {
              push_local(None)
            }
          Export(_name, _attributes, desc) =>
            match desc {
              Type(bound) => {
                let new_idx = local_type_table.length()
                match bound {
                  Eq(src) =>
                    if src >= 0 && src < local_type_table.length() {
                      push_local(local_type_table[src])
                    } else {
                      push_local(None)
                    }
                  SubResource =>
                    push_local(Some(ResourceType(-1, 0x7f, None, HostDefined)))
                }
                local_named_types.set(new_idx, 1)
                if !valtype_valid_for_type_import_export(
                    TypeIdx(new_idx),
                    local_type_table,
                    local_resource_ids,
                    local_named_types,
                    Map([]),
                  ) {
                  return false
                }
              }
              FuncType(ft_idx) =>
                if ft_idx >= 0 && ft_idx < local_type_table.length() {
                  match local_type_table[ft_idx] {
                    Some(FuncType(ft)) =>
                      if !functype_valid_in_interface(
                          ft, local_type_table, local_resource_ids, local_named_types,
                        ) {
                        return false
                      }
                    _ => ()
                  }
                }
              _ => ()
            }
          _ => ()
        }
      }
      true
    }
    _ => true
  }
}

///|
fn validate_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Unit raise ComponentValidationError {
  if ty is TypeIdx(idx) {
    check_typeidx(idx, type_table.length())
    match type_table[idx] {
      // Component valtypes may reference any defined type (not function,
      // component, or instance types).
      Some(FuncType(_))
      | Some(ComponentType(_))
      | Some(InstanceTypeEmpty)
      | Some(InstanceType(_)) => raise TypeIndexNotDefinedType(idx)
      Some(_) => ()
      None => ()
    }
  }
}

///|
fn valtype_contains_borrow(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() {
        false
      } else if visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let any = match type_table[idx] {
          Some(Borrow(_)) => true
          Some(Tuple(xs)) =>
            xs.any(v => valtype_contains_borrow(v, type_table, visiting))
          Some(Record(fields)) =>
            fields.any(f => valtype_contains_borrow(f.ty, type_table, visiting))
          Some(Variant(cases)) => {
            let mut any = false
            for c in cases {
              match c.ty {
                None => ()
                Some(v) =>
                  if valtype_contains_borrow(v, type_table, visiting) {
                    any = true
                    break
                  }
              }
            }
            any
          }
          Some(Option(v)) => valtype_contains_borrow(v, type_table, visiting)
          Some(Result(ok, err)) => {
            let ok_any = match ok {
              None => false
              Some(v) => valtype_contains_borrow(v, type_table, visiting)
            }
            let err_any = match err {
              None => false
              Some(v) => valtype_contains_borrow(v, type_table, visiting)
            }
            ok_any || err_any
          }
          Some(List(v)) | Some(FixedList(v, _)) =>
            valtype_contains_borrow(v, type_table, visiting)
          Some(Stream(v)) | Some(Future(v)) =>
            match v {
              None => false
              Some(inner) =>
                valtype_contains_borrow(inner, type_table, visiting)
            }
          Some(Own(idx2)) =>
            valtype_contains_borrow(TypeIdx(idx2), type_table, visiting)
          _ => false
        }
        visiting.remove(idx) |> ignore
        any
      }
  }
}

///|
fn is_map_key_type(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(Bool)
    | Prim(S8)
    | Prim(U8)
    | Prim(S16)
    | Prim(U16)
    | Prim(S32)
    | Prim(U32)
    | Prim(S64)
    | Prim(U64)
    | Prim(Char)
    | Prim(String) => true
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() || visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let valid = match type_table[idx] {
          Some(DefValType(p)) => is_map_key_type(Prim(p), type_table, visiting)
          _ => false
        }
        visiting.remove(idx) |> ignore
        valid
      }
  }
}

///|
priv struct TypeValidationScope {
  cfg : ComponentValidationConfig
  type_outers : Array[Array[@component.TypeDef?]]
  type_outer_depths : Array[Int32]
  component_depth : Int32
  core_type_outers : Array[Array[CoreModuleTypeSignature?]]
}

///|
fn TypeValidationScope::validate_typedef(
  self : TypeValidationScope,
  td : @component.TypeDef,
  allow_resource_defs~ : Bool,
) -> Unit raise ComponentValidationError {
  if self.type_outers.length() == 0 ||
    self.type_outer_depths.length() != self.type_outers.length() ||
    self.core_type_outers.length() == 0 {
    raise SectionParseError(
      7, "missing outer environment for typedef validation",
    )
  }
  let type_table = self.type_outers[0]
  let cfg = self.cfg
  match td {
    DefValType(_) => ()
    List(v) => validate_valtype(v, type_table)
    FixedList(v, len) => {
      if len <= 0 {
        raise SectionParseError(7, "fixed-length list must not be empty")
      }
      validate_valtype(v, type_table)
    }
    MapType(key, value) => {
      validate_valtype(key, type_table)
      validate_valtype(value, type_table)
      if !is_map_key_type(key, type_table, Map([])) {
        raise SectionParseError(7, "invalid map key type")
      }
    }
    Record(fields) => {
      if fields.length() == 0 {
        raise SectionParseError(7, "record type must have at least one field")
      }
      let seen : Map[String, String] = Map([])
      for f in fields {
        validate_extern_name_string(f.label, cfg)
        let key = ascii_lower_key(f.label)
        match seen.get(key) {
          Some(prev) =>
            raise SectionParseError(
              7,
              "record field name `\{f.label}` conflicts with previous field name `\{prev}`",
            )
          None => seen.set(key, f.label)
        }
        validate_valtype(f.ty, type_table)
      }
    }
    Variant(cases) => {
      if cases.length() == 0 {
        raise SectionParseError(7, "variant type must have at least one case")
      }
      let seen : Map[String, String] = Map([])
      for i in 0..<cases.length() {
        let c = cases[i]
        validate_extern_name_string(c.label, cfg)
        let key = ascii_lower_key(c.label)
        match seen.get(key) {
          Some(prev) =>
            raise SectionParseError(
              7,
              "variant case name `\{c.label}` conflicts with previous case name `\{prev}`",
            )
          None => seen.set(key, c.label)
        }
        match c.refines {
          Some(idx) =>
            if idx < 0 || idx >= i {
              raise SectionParseError(
                7, "variant case can only refine a previously defined case",
              )
            }
          None => ()
        }
        match c.ty {
          Some(v) => validate_valtype(v, type_table)
          None => ()
        }
      }
    }
    Tuple(tys) => {
      if tys.length() == 0 {
        raise SectionParseError(7, "tuple type must have at least one type")
      }
      for v in tys {
        validate_valtype(v, type_table)
      }
    }
    Flags(cases) => {
      if cases.length() == 0 {
        raise SectionParseError(7, "flags must have at least one entry")
      }
      if cases.length() > 32 {
        raise SectionParseError(7, "cannot have more than 32 flags")
      }
      let seen : Map[String, String] = Map([])
      for name in cases {
        validate_extern_name_string(name, cfg)
        let key = ascii_lower_key(name)
        match seen.get(key) {
          Some(prev) =>
            raise SectionParseError(
              7,
              "flag name `\{name}` conflicts with previous flag name `\{prev}`",
            )
          None => seen.set(key, name)
        }
      }
    }
    Enum(cases) => {
      if cases.length() == 0 {
        raise SectionParseError(7, "enum type must have at least one variant")
      }
      let seen : Map[String, String] = Map([])
      for name in cases {
        validate_extern_name_string(name, cfg)
        let key = ascii_lower_key(name)
        match seen.get(key) {
          Some(prev) =>
            raise SectionParseError(
              7,
              "enum tag name `\{name}` conflicts with previous tag name `\{prev}`",
            )
          None => seen.set(key, name)
        }
      }
    }
    Option(v) => validate_valtype(v, type_table)
    Result(ok, err) => {
      match ok {
        Some(v) => validate_valtype(v, type_table)
        None => ()
      }
      match err {
        Some(v) => validate_valtype(v, type_table)
        None => ()
      }
    }
    Own(ti) | Borrow(ti) => {
      if ti < 0 || ti >= type_table.length() {
        raise SectionParseError(7, "type index out of bounds")
      }
      match type_table[ti] {
        Some(ResourceType(_, _, _, _)) => ()
        None => ()
        Some(_) => raise SectionParseError(7, "not a resource type")
      }
    }
    Stream(v) =>
      match v {
        Some(Prim(Char)) =>
          raise SectionParseError(7, "`stream<char>` is not valid")
        Some(t) => validate_valtype(t, type_table)
        None => ()
      }
    Future(v) =>
      match v {
        Some(t) => validate_valtype(t, type_table)
        None => ()
      }
    ResourceType(_, rep, _dtor, _kind) => {
      if !allow_resource_defs {
        raise SectionParseError(
          7, "resources can only be defined within a concrete component",
        )
      }
      if rep != 0x7f {
        raise SectionParseError(7, "resources can only be represented by `i32`")
      }
    }
    ComponentType(decls) =>
      self.validate_declarations(decls.iter(), component=true)
    InstanceTypeEmpty => ()
    InstanceType(decls) =>
      self.validate_declarations(
        decls.iter().map(instance_declaration),
        component=false,
      )
    FuncType(ft) => {
      let seen_params : Map[String, String] = Map([])
      for p in ft.params {
        validate_extern_name_string(p.label, cfg)
        let key = ascii_lower_key(p.label)
        match seen_params.get(key) {
          Some(prev) => raise FuncParamNameConflict(p.label, prev)
          None => seen_params.set(key, p.label)
        }
        validate_valtype(p.ty, type_table)
      }
      match ft.result {
        Some(r) => {
          validate_valtype(r, type_table)
          if valtype_contains_borrow(r, type_table, Map([])) {
            raise SectionParseError(
              7, "function result cannot contain a `borrow` type",
            )
          }
        }
        None => ()
      }
    }
  }
}

///|
fn instance_declaration(
  decl : @component.InstanceDecl,
) -> @component.ComponentDecl {
  match decl {
    CoreType(bytes) => CoreType(bytes)
    Type(td) => Type(td)
    AliasOuter(kind, count, idx) => AliasOuter(kind, count, idx)
    AliasInstanceExport(kind, idx, name) => AliasInstanceExport(kind, idx, name)
    Export(name, attributes, desc) => Export(name, attributes, desc)
  }
}

///|
priv struct TypeInterfaceNames {
  seen : Map[String, String]
  resources : Map[String, Int32]
  resource_types : Map[Int32, Int32]
}

///|
fn TypeInterfaceNames::TypeInterfaceNames() -> TypeInterfaceNames {
  { seen: Map([]), resources: Map([]), resource_types: Map([]), }
}

///|
fn TypeValidationScope::validate_declarations(
  self : TypeValidationScope,
  decls : Iter[@component.ComponentDecl],
  component~ : Bool,
) -> Unit raise ComponentValidationError {
  let types : Array[@component.TypeDef?] = []
  let core_types : Array[CoreModuleTypeSignature?] = []
  let nested_scope : TypeValidationScope = {
    cfg: self.cfg,
    type_outers: [types] + self.type_outers,
    type_outer_depths: [self.component_depth] + self.type_outer_depths,
    component_depth: self.component_depth,
    core_type_outers: [core_types] + self.core_type_outers,
  }
  let outer_core_type_bounds = self.core_type_outers.map(scope => scope.length())
  let resource_ids : Array[Int32?] = []
  let named_types : Map[Int32, Int32] = Map([])
  let mut local_value_count = 0
  let imports = TypeInterfaceNames()
  let exports = TypeInterfaceNames()
  for decl in decls {
    match decl {
      CoreType(bytes) => {
        let bound = core_types.length()
        let kinds = if component {
          validate_single_core_type(bytes, bound, outer_core_type_bounds)
        } else {
          parse_single_component_core_type(
            bytes,
            -1,
            bound,
            [],
            KindsOnly,
            allow_prefixed=false,
          )
        }
        core_types.push(kinds)
      }
      AliasOuter(kind, count, idx) =>
        if kind == 0x03 {
          let outer = outer_type_of_alias(self.type_outers, count, idx)
          if self.type_outer_depths[count - 1] < self.component_depth &&
            outer is Some(td) &&
            typedef_refers_to_resource(td, self.type_outers[count - 1], Map([])) {
            raise SectionParseError(7, "transitively refers to resources")
          }
          types.push(outer)
          resource_ids.push(None)
        } else if kind == 0x110 {
          core_types.push(
            outer_core_type_of_alias(self.core_type_outers, count, idx),
          )
        } else {
          raise SectionParseError(7, "outer alias may only refer to types")
        }
      AliasInstanceExport(kind, _, _) =>
        if kind == 0x03 {
          types.push(None)
          resource_ids.push(None)
        } else if kind != 0x05 {
          raise SectionParseError(
            7, "alias export may only refer to types or instances",
          )
        }
      Type(td) => {
        nested_scope.validate_typedef(td, allow_resource_defs=false)
        types.push(Some(td))
        resource_ids.push(None)
      }
      Import(name, attributes, desc) | Export(name, attributes, desc) => {
        let importing = decl is Import(_, _, _)
        let direction = if importing { "import" } else { "export" }
        let names = if importing { imports } else { exports }
        validate_extern_name_string(name, self.cfg)
        validate_name_attributes_string(
          7,
          name,
          attributes,
          sort_of_externdesc(desc),
          self.cfg,
        )
        let key = ascii_lower_key(name)
        match names.seen.get(key) {
          Some(prev) =>
            if prev == name {
              if importing {
                raise DuplicateImportName(name)
              }
              raise DuplicateExportName(name)
            } else {
              raise SectionParseError(
                7,
                "\{direction} name `\{name}` conflicts with previous name `\{prev}`",
              )
            }
          None => names.seen.set(key, name)
        }
        validate_externdesc(
          desc,
          types,
          core_types.length(),
          value_bound=local_value_count,
        )
        if desc is Value(_) {
          local_value_count += 1
        }
        if desc is CoreModuleType(tyidx) && core_types[tyidx] is None {
          raise CoreTypeIndexNotModuleType(tyidx)
        }
        if !component {
          // An instance export introduces a fresh local type index.
          if desc is Type(_) {
            types.push(None)
            resource_ids.push(None)
          }
          continue
        }
        match desc {
          Type(bound) => {
            let new_idx = types.length()
            match bound {
              Eq(idx) => {
                types.push(types[idx])
                resource_ids.push(resource_ids[idx])
              }
              SubResource => {
                types.push(Some(ResourceType(-1, 0x7f, None, HostDefined)))
                resource_ids.push(None)
                names.resources.set(name, new_idx)
                names.resource_types.set(new_idx, 1)
              }
            }
            named_types.set(new_idx, 1)
            if !valtype_valid_for_type_import_export(
                TypeIdx(new_idx),
                types,
                resource_ids,
                named_types,
                Map([]),
              ) {
              raise SectionParseError(
                7,
                "type not valid to be used as \{direction}",
              )
            }
          }
          FuncType(idx) => {
            // The external descriptor check has already checked this type.
            guard types[idx] is Some(FuncType(ft)) else { continue }
            validate_bracketed_func_name(
              7,
              name,
              ft,
              types,
              resource_ids,
              names.resources,
            )
            if (
                importing &&
                functype_uses_disallowed_resources(
                  ft,
                  types,
                  names.resource_types,
                )
              ) ||
              !functype_valid_in_interface(ft, types, resource_ids, named_types) {
              raise SectionParseError(
                7,
                "func not valid to be used as \{direction}",
              )
            }
          }
          _ => ()
        }
      }
    }
  }
}

///|
fn validate_externdesc(
  desc : @component.ExternDesc,
  type_table : Array[@component.TypeDef?],
  core_type_bound : Int32,
  value_bound~ : Int32,
) -> Unit raise ComponentValidationError {
  match desc {
    CoreModuleType(tyidx) => check_typeidx(tyidx, core_type_bound)
    FuncType(tyidx) => {
      check_typeidx(tyidx, type_table.length())
      match type_table[tyidx] {
        Some(FuncType(_)) => ()
        Some(_) | None => raise TypeIndexNotFuncType(tyidx)
      }
    }
    ComponentType(tyidx) => {
      check_typeidx(tyidx, type_table.length())
      match type_table[tyidx] {
        Some(ComponentType(_)) => ()
        Some(_) | None => raise TypeIndexNotComponentType(tyidx)
      }
    }
    InstanceType(tyidx) => {
      check_typeidx(tyidx, type_table.length())
      match type_table[tyidx] {
        Some(InstanceType(_)) | Some(InstanceTypeEmpty) => ()
        Some(_) | None => raise TypeIndexNotInstanceType(tyidx)
      }
    }
    Type(b) =>
      match b {
        Eq(tyidx) => check_typeidx(tyidx, type_table.length())
        SubResource => ()
      }
    Value(b) =>
      match b {
        Eq(v) => if v < 0 || v >= value_bound { raise InvalidValueIndex(v) }
        Type(vt) => validate_valtype(vt, type_table)
      }
  }
}
