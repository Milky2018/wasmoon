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
          Some(List(v)) | Some(FixedList(v, _)) =>
            valtype_uses_disallowed_resources(
              v, type_table, allowed_resource_type_idxs, visiting,
            )
          Some(MapType(k, v)) =>
            valtype_uses_disallowed_resources(
              k, type_table, allowed_resource_type_idxs, visiting,
            ) ||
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
              List(v) | FixedList(v, _) =>
                valtype_valid_in_interface(
                  v, type_table, resource_ids, named_types, visiting,
                )
              MapType(k, v) =>
                valtype_valid_in_interface(
                  k, type_table, resource_ids, named_types, visiting,
                ) &&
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
    ty, type_table, resource_ids, named_types, visiting,
  )
}

///|
fn valtype_valid_for_type_import_export_inner(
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
            if td is FuncType(ft) {
              return functype_valid_in_interface(
                ft, type_table, resource_ids, named_types,
              )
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
                  if !valtype_valid_for_type_import_export_inner(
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
                      if !valtype_valid_for_type_import_export_inner(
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
                valtype_valid_for_type_import_export_inner(
                  v, type_table, resource_ids, named_types, visiting,
                )
              Result(ok_v, err_v) => {
                let ok_ok = match ok_v {
                  None => true
                  Some(v) =>
                    valtype_valid_for_type_import_export_inner(
                      v, type_table, resource_ids, named_types, visiting,
                    )
                }
                let err_ok = match err_v {
                  None => true
                  Some(v) =>
                    valtype_valid_for_type_import_export_inner(
                      v, type_table, resource_ids, named_types, visiting,
                    )
                }
                ok_ok && err_ok
              }
              List(v) | FixedList(v, _) =>
                valtype_valid_for_type_import_export_inner(
                  v, type_table, resource_ids, named_types, visiting,
                )
              MapType(k, v) =>
                valtype_valid_for_type_import_export_inner(
                  k, type_table, resource_ids, named_types, visiting,
                ) &&
                valtype_valid_for_type_import_export_inner(
                  v, type_table, resource_ids, named_types, visiting,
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
                      inner, type_table, resource_ids, named_types, visiting,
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
fn typedef_children_valid_in_interface(
  td : @component.TypeDef,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  named_types : Map[Int32, Int32],
) -> Bool {
  match td {
    Record(fields) =>
      fields.all(f => {
        valtype_valid_in_interface(
          f.ty,
          type_table,
          resource_ids,
          named_types,
          Map([]),
        )
      })
    Variant(cases) =>
      cases.all(c => {
        match c.ty {
          None => true
          Some(t) =>
            valtype_valid_in_interface(
              t,
              type_table,
              resource_ids,
              named_types,
              Map([]),
            )
        }
      })
    Flags(_) | Enum(_) => true
    _ => false
  }
}

///|
fn instancetype_valid_for_use_as_interface(
  tyidx : Int32,
  type_table : Array[@component.TypeDef?],
  type_outers : Array[Array[@component.TypeDef?]],
  enclosing_named_types~ : Map[Int32, Int32] = Map([]),
  as_instance~ : Bool = true,
  named_check_idx~ : Int32 = -1,
) -> Bool {
  if tyidx < 0 || tyidx >= type_table.length() {
    return true
  }
  let check_idx = if named_check_idx >= 0 { named_check_idx } else { tyidx }
  let effective_as_instance = as_instance ||
    enclosing_named_types.get(check_idx) is Some(_)
  match type_table[tyidx] {
    Some(InstanceTypeEmpty) => true
    Some(InstanceType(decls)) => {
      let local_type_table : Array[@component.TypeDef?] = []
      let local_resource_ids : Array[Int32?] = []
      let local_named_types : Map[Int32, Int32] = Map([])
      let unexportable_aliases : Map[Int32, Bool] = Map([])
      let mut next_rid = 0
      fn push_local(td : @component.TypeDef?) -> Int32 {
        let idx = local_type_table.length()
        local_type_table.push(td)
        match td {
          Some(ResourceType(_, _, _, _)) => {
            local_resource_ids.push(Some(next_rid))
            next_rid += 1
          }
          _ => local_resource_ids.push(None)
        }
        idx
      }

      for d in decls {
        match d {
          Type(t) => ignore(push_local(Some(t)))
          AliasOuter(kind, count, idx) =>
            if kind == 0x03 {
              if count == 0 {
                let src_td = local_type_table.get(idx).bind(v => v)
                let new_idx = push_local(src_td)
                if local_named_types.get(idx) is Some(_) {
                  local_named_types.set(new_idx, 1)
                }
                if unexportable_aliases.get(idx) == Some(true) {
                  unexportable_aliases.set(new_idx, true)
                }
              } else if count == 1 && idx >= 0 && idx < type_table.length() {
                let outer_td = type_table[idx]
                let outer_valid = valtype_valid_for_type_import_export(
                  TypeIdx(idx),
                  type_table,
                  [],
                  enclosing_named_types,
                  Map([]),
                )
                match outer_td {
                  Some(InstanceType(_)) | Some(InstanceTypeEmpty) =>
                    if !instancetype_valid_for_use_as_interface(
                        idx,
                        type_table,
                        type_outers,
                        enclosing_named_types~,
                        as_instance=effective_as_instance,
                      ) {
                      let new_idx = push_local(Some(Flags(["bad"])))
                      unexportable_aliases.set(new_idx, true)
                    } else {
                      ignore(push_local(Some(InstanceTypeEmpty)))
                    }
                  Some(ResourceType(_, _, _, _)) => {
                    let new_idx = push_local(
                      Some(ResourceType(-1, 0x7f, None, HostDefined)),
                    )
                    if outer_valid {
                      local_named_types.set(new_idx, 1)
                    } else {
                      unexportable_aliases.set(new_idx, true)
                    }
                  }
                  Some(FuncType(ft)) =>
                    if outer_valid {
                      ignore(
                        push_local(
                          Some(
                            FuncType({
                              is_async: ft.is_async,
                              params: [],
                              result: None,
                            }),
                          ),
                        ),
                      )
                    } else {
                      let new_idx = push_local(Some(Flags(["bad"])))
                      unexportable_aliases.set(new_idx, true)
                    }
                  Some(td) =>
                    if outer_valid {
                      ignore(push_local(Some(DefValType(U32))))
                    } else if effective_as_instance &&
                      typedef_children_valid_in_interface(
                        td,
                        type_table,
                        [],
                        enclosing_named_types,
                      ) {
                      ignore(push_local(Some(Flags(["unnamed"]))))
                    } else {
                      let new_idx = push_local(Some(Flags(["bad"])))
                      unexportable_aliases.set(new_idx, true)
                    }
                  None => ignore(push_local(None))
                }
              } else {
                let outer_tbl_opt = if count >= 1 &&
                  count <= type_outers.length() {
                  Some(type_outers[count - 1])
                } else {
                  None
                }
                match outer_tbl_opt {
                  Some(outer_tbl) if idx >= 0 && idx < outer_tbl.length() => {
                    let anon_valid = valtype_valid_for_type_import_export(
                      TypeIdx(idx),
                      outer_tbl,
                      [],
                      Map([]),
                      Map([]),
                    )
                    match outer_tbl[idx] {
                      Some(FuncType(ft)) if anon_valid =>
                        ignore(
                          push_local(
                            Some(
                              FuncType({
                                is_async: ft.is_async,
                                params: [],
                                result: None,
                              }),
                            ),
                          ),
                        )
                      Some(_) if anon_valid =>
                        ignore(push_local(Some(DefValType(U32))))
                      Some(td) if effective_as_instance &&
                        typedef_children_valid_in_interface(
                          td,
                          outer_tbl,
                          [],
                          Map([]),
                        ) => ignore(push_local(Some(Flags(["unnamed"]))))
                      _ => {
                        let new_idx = push_local(Some(Flags(["bad"])))
                        unexportable_aliases.set(new_idx, true)
                      }
                    }
                  }
                  _ => ignore(push_local(None))
                }
              }
            }
          AliasInstanceExport(kind, _inst, _name) =>
            if kind == 0x03 {
              let new_idx = push_local(Some(DefValType(U32)))
              local_named_types.set(new_idx, 1)
            }
          Export(_name, _attributes, desc) =>
            match desc {
              Type(bound) =>
                match bound {
                  Eq(src) => {
                    if unexportable_aliases.get(src) == Some(true) {
                      return false
                    }
                    let new_idx = if src >= 0 && src < local_type_table.length() {
                      push_local(local_type_table[src])
                    } else {
                      push_local(None)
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
                    if !effective_as_instance {
                      ignore(local_named_types.remove(new_idx))
                    }
                    if local_type_table[new_idx] is Some(InstanceType(_)) &&
                      !instancetype_valid_for_use_as_interface(
                        new_idx,
                        local_type_table,
                        [local_type_table, ..type_outers],
                        enclosing_named_types=local_named_types,
                        as_instance=false,
                      ) {
                      return false
                    }
                  }
                  SubResource => {
                    let new_idx = push_local(
                      Some(ResourceType(-1, 0x7f, None, HostDefined)),
                    )
                    if as_instance {
                      local_named_types.set(new_idx, 1)
                    }
                  }
                }
              FuncType(ft_idx) => {
                if unexportable_aliases.get(ft_idx) == Some(true) {
                  return false
                }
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
              }
              Value(Type(vt)) => {
                if vt is TypeIdx(vidx) &&
                  unexportable_aliases.get(vidx) == Some(true) {
                  return false
                }
                if !valtype_valid_in_interface(
                    vt,
                    local_type_table,
                    local_resource_ids,
                    local_named_types,
                    Map([]),
                  ) {
                  return false
                }
              }
              InstanceType(sub_idx) => {
                if unexportable_aliases.get(sub_idx) == Some(true) {
                  return false
                }
                if !instancetype_valid_for_use_as_interface(
                    sub_idx,
                    local_type_table,
                    [local_type_table, ..type_outers],
                    enclosing_named_types=local_named_types,
                    as_instance=effective_as_instance,
                  ) {
                  return false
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
  borrow_aliases~ : Map[Int32, Bool] = Map([]),
) -> Bool {
  match ty {
    Prim(_) => false
    TypeIdx(idx) =>
      if borrow_aliases.get(idx) is Some(contains_borrow) {
        contains_borrow
      } else if idx < 0 || idx >= type_table.length() {
        false
      } else if visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let any = match type_table[idx] {
          Some(Borrow(_)) => true
          Some(Tuple(xs)) =>
            xs.any(v => {
              valtype_contains_borrow(v, type_table, visiting, borrow_aliases~)
            })
          Some(Record(fields)) =>
            fields.any(f => {
              valtype_contains_borrow(
                f.ty,
                type_table,
                visiting,
                borrow_aliases~,
              )
            })
          Some(Variant(cases)) => {
            let mut any = false
            for c in cases {
              match c.ty {
                None => ()
                Some(v) =>
                  if valtype_contains_borrow(
                      v,
                      type_table,
                      visiting,
                      borrow_aliases~,
                    ) {
                    any = true
                    break
                  }
              }
            }
            any
          }
          Some(Option(v)) =>
            valtype_contains_borrow(v, type_table, visiting, borrow_aliases~)
          Some(Result(ok, err)) => {
            let ok_any = match ok {
              None => false
              Some(v) =>
                valtype_contains_borrow(
                  v,
                  type_table,
                  visiting,
                  borrow_aliases~,
                )
            }
            let err_any = match err {
              None => false
              Some(v) =>
                valtype_contains_borrow(
                  v,
                  type_table,
                  visiting,
                  borrow_aliases~,
                )
            }
            ok_any || err_any
          }
          Some(List(v)) | Some(FixedList(v, _)) =>
            valtype_contains_borrow(v, type_table, visiting, borrow_aliases~)
          Some(MapType(k, v)) =>
            valtype_contains_borrow(k, type_table, visiting, borrow_aliases~) ||
            valtype_contains_borrow(v, type_table, visiting, borrow_aliases~)
          Some(Stream(v)) | Some(Future(v)) =>
            match v {
              None => false
              Some(inner) =>
                valtype_contains_borrow(
                  inner,
                  type_table,
                  visiting,
                  borrow_aliases~,
                )
            }
          Some(Own(idx2)) =>
            valtype_contains_borrow(
              TypeIdx(idx2),
              type_table,
              visiting,
              borrow_aliases~,
            )
          _ => false
        }
        visiting.remove(idx) |> ignore
        any
      }
  }
}

///|
fn valtype_is_char(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(Char) => true
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() || visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let is_c = match type_table[idx] {
          Some(DefValType(Char)) => true
          _ => false
        }
        ignore(visiting.remove(idx))
        is_c
      }
  }
}

///|
priv struct TypeValidationScope {
  cfg : ComponentValidationConfig
  type_outers : Array[Array[@component.TypeDef?]]
  type_outer_depths : Array[Int32]
  size_outers : Array[Array[Int32]]
  component_depth : Int32
  core_type_outers : Array[Array[CoreTypeEntry?]]
  slot_arena : SlotArena?
  slot_scope_id : Int32
  export_scopes : Array[DeclExportScope]
}

///|
fn TypeValidationScope::valtype_is_char_in_scope(
  self : TypeValidationScope,
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  if valtype_is_char(ty, type_table, Map([])) {
    return true
  }
  if ty is TypeIdx(idx) &&
    self.slot_arena is Some(arena) &&
    arena.get_slot(self.slot_scope_id, idx) is Some(slot) &&
    SlotSigResolver::new(arena).resolve_slot(slot) is Prim(Char) {
    return true
  }
  false
}

///|
fn TypeValidationScope::valtype_contains_borrow_in_scope(
  self : TypeValidationScope,
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  if valtype_contains_borrow(
      ty,
      type_table,
      Map([]),
      borrow_aliases=self.export_scopes[0].borrows,
    ) {
    return true
  }
  if ty is TypeIdx(idx) &&
    self.slot_arena is Some(arena) &&
    arena.get_slot(self.slot_scope_id, idx) is Some(slot) &&
    typesig_contains_borrow(SlotSigResolver::new(arena).resolve_slot(slot)) {
    return true
  }
  false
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
      if len == 0 {
        raise SectionParseError(7, "fixed-length list must not be empty")
      }
      if len < 0 || len > 1_073_741_824 {
        raise SectionParseError(
          7, "fixed-length list element count exceeds limit of 1073741824",
        )
      }
      validate_valtype(v, type_table)
    }
    MapType(key, value) => {
      validate_valtype(key, type_table)
      validate_valtype(value, type_table)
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
    Stream(payload) | Future(payload) =>
      if payload is Some(ty) {
        validate_valtype(ty, type_table)
        if td is Stream(_) && self.valtype_is_char_in_scope(ty, type_table) {
          raise SectionParseError(7, "`stream<char>` is not valid")
        }
        if self.valtype_contains_borrow_in_scope(ty, type_table) {
          raise SectionParseError(
            7, "future or stream payload cannot contain a borrow",
          )
        }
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
          if self.valtype_contains_borrow_in_scope(r, type_table) {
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
priv struct DeclLocalInstanceExport {
  contains_borrow : Bool
  sort : @component.Sort
  td : @component.TypeDef?
  resource_id : Int32?
  sub_exports : Map[String, DeclLocalInstanceExport]?
}

///|
priv enum DeclInstanceAlias {
  Outer(Int32, Int32)
  FromExport(Map[String, DeclLocalInstanceExport])
}

///|
priv struct DeclExportScope {
  types : Array[@component.TypeDef?]
  borrows : Map[Int32, Bool]
  instance_aliases : Map[Int32, DeclInstanceAlias]
}

///|
fn extract_decl_local_instance_exports(
  idx : Int32,
  scopes : ArrayView[DeclExportScope],
  next_rid : Ref[Int32],
) -> Map[String, DeclLocalInstanceExport]? {
  let owner = scopes[0]
  // An aliased instance body interprets all of its outer indices at its
  // definition site, even when the instance is exported from another scope.
  match owner.instance_aliases.get(idx) {
    Some(Outer(depth, src)) =>
      return extract_decl_local_instance_exports(src, scopes[depth:], next_rid)
    Some(FromExport(exports)) => return Some(exports)
    None => ()
  }
  let inst_td = owner.types.get(idx).bind(v => v)
  match inst_td {
    Some(InstanceTypeEmpty) => Some(Map([]))
    Some(InstanceType(decls)) => {
      let local_types : Array[@component.TypeDef?] = []
      let local_rids : Array[Int32?] = []
      let local_insts : Array[Map[String, DeclLocalInstanceExport]?] = []
      let exports : Map[String, DeclLocalInstanceExport] = Map([])
      let local_borrows : Map[Int32, Bool] = Map([])
      let instance_aliases : Map[Int32, DeclInstanceAlias] = Map([])
      let child_scopes : Array[DeclExportScope] = [
        { types: local_types, borrows: local_borrows, instance_aliases, },
        ..scopes,
      ]
      for d in decls {
        match d {
          Type(t) => {
            local_types.push(Some(t))
            local_rids.push(None)
          }
          AliasOuter(0x03, count, idx) => {
            let td = child_scopes
              .get(count)
              .bind(owner => {
                let contains_borrow = valtype_contains_borrow(
                  TypeIdx(idx),
                  owner.types,
                  Map([]),
                  borrow_aliases=owner.borrows,
                )
                let local_idx = local_types.length()
                local_borrows.set(local_idx, contains_borrow)
                let td = owner.types.get(idx).bind(v => v)
                if td is Some(InstanceType(_) | InstanceTypeEmpty) {
                  instance_aliases.set(local_idx, Outer(count, idx))
                }
                td
              })
            local_types.push(td)
            local_rids.push(None)
          }
          AliasInstanceExport(0x03, inst_idx, ename) =>
            match
              local_insts.get(inst_idx).bind(v => v).bind(m => m.get(ename)) {
              Some(item) => {
                local_borrows.set(local_types.length(), item.contains_borrow)
                if item.sub_exports is Some(exports) {
                  instance_aliases.set(
                    local_types.length(),
                    FromExport(exports),
                  )
                }
                local_types.push(item.td)
                local_rids.push(item.resource_id)
              }
              None => {
                local_types.push(None)
                local_rids.push(None)
              }
            }
          AliasInstanceExport(0x05, inst_idx, ename) => {
            let sub = local_insts
              .get(inst_idx)
              .bind(v => v)
              .bind(m => m.get(ename))
              .bind(item => item.sub_exports)
            local_insts.push(sub)
          }
          Export(ename, _, desc) => {
            let sort = sort_of_externdesc(desc)
            match desc {
              Type(SubResource) => {
                let rid = next_rid.val
                next_rid.val += 1
                let rtd : @component.TypeDef = ResourceType(
                  -1,
                  0x7f,
                  None,
                  HostDefined,
                )
                local_types.push(Some(rtd))
                local_rids.push(Some(rid))
                exports.set(ename, {
                  contains_borrow: false,
                  sort,
                  td: Some(rtd),
                  resource_id: Some(rid),
                  sub_exports: None,
                })
              }
              Type(Eq(src)) => {
                let td = local_types.get(src).bind(v => v)
                let rid = local_rids.get(src).bind(v => v)
                let contains_borrow = valtype_contains_borrow(
                  TypeIdx(src),
                  local_types,
                  Map([]),
                  borrow_aliases=local_borrows,
                )
                local_borrows.set(local_types.length(), contains_borrow)
                let sub_exports = if td
                  is Some(InstanceType(_) | InstanceTypeEmpty) {
                  instance_aliases.set(local_types.length(), Outer(0, src))
                  extract_decl_local_instance_exports(
                    src,
                    child_scopes[:],
                    next_rid,
                  )
                } else {
                  None
                }
                local_types.push(td)
                local_rids.push(rid)
                exports.set(ename, {
                  contains_borrow,
                  sort,
                  td,
                  resource_id: rid,
                  sub_exports,
                })
              }
              InstanceType(sub_tyidx) => {
                let sub_td = local_types.get(sub_tyidx).bind(v => v)
                let sub_map = extract_decl_local_instance_exports(
                  sub_tyidx,
                  child_scopes[:],
                  next_rid,
                )
                local_insts.push(sub_map)
                exports.set(ename, {
                  contains_borrow: false,
                  sort,
                  td: sub_td,
                  resource_id: None,
                  sub_exports: sub_map,
                })
              }
              FuncType(ft_idx) =>
                exports.set(ename, {
                  contains_borrow: false,
                  sort,
                  td: local_types.get(ft_idx).bind(v => v),
                  resource_id: None,
                  sub_exports: None,
                })
              _ =>
                exports.set(ename, {
                  contains_borrow: false,
                  sort,
                  td: None,
                  resource_id: None,
                  sub_exports: None,
                })
            }
          }
          _ => ()
        }
      }
      Some(exports)
    }
    _ => None
  }
}

///|
fn TypeValidationScope::validate_declarations(
  self : TypeValidationScope,
  decls : Iter[@component.ComponentDecl],
  component~ : Bool,
) -> Unit raise ComponentValidationError {
  let types : Array[@component.TypeDef?] = []
  let local_sizes : Array[Int32] = []
  let local_depths : Array[Int32] = []
  let core_types : Array[CoreTypeEntry?] = []
  let child_type_outers : Array[Array[@component.TypeDef?]] = [
    types,
    ..self.type_outers,
  ]
  let child_size_outers : Array[Array[Int32]] = [
    local_sizes,
    ..self.size_outers,
  ]
  let local_borrow_aliases : Map[Int32, Bool] = Map([])
  let instance_aliases : Map[Int32, DeclInstanceAlias] = Map([])
  let child_export_scopes : Array[DeclExportScope] = [
    { types, borrows: local_borrow_aliases, instance_aliases, },
    ..self.export_scopes,
  ]
  let nested_scope : TypeValidationScope = {
    cfg: self.cfg,
    type_outers: child_type_outers,
    type_outer_depths: [self.component_depth] + self.type_outer_depths,
    size_outers: child_size_outers,
    component_depth: self.component_depth,
    core_type_outers: [core_types] + self.core_type_outers,
    slot_arena: None,
    slot_scope_id: -1,
    export_scopes: child_export_scopes,
  }
  let resource_ids : Array[Int32?] = []
  let import_named_types : Map[Int32, Int32] = Map([])
  let export_named_types : Map[Int32, Int32] = Map([])
  let unexportable_eq_targets : Map[Int32, Bool] = Map([])
  let unusable_func_targets : Map[Int32, Bool] = Map([])
  let unusable_inst_targets : Map[Int32, Bool] = Map([])
  let local_instances : Array[(Map[String, DeclLocalInstanceExport]?, Bool)] = []
  let next_decl_rid : Ref[Int32] = Ref(0)
  let mut local_value_count = 0
  let imports = TypeInterfaceNames()
  let exports = TypeInterfaceNames()
  let core_subtype_pool = CoreSubtypePool::new()
  for decl in decls {
    match decl {
      CoreType(bytes) =>
        for
          entry in parse_single_component_core_type(
            bytes,
            core_types,
            self.core_type_outers,
            core_subtype_pool,
            allow_prefixed=component,
            check_outer_bounds=true,
            raise_detail_error=true,
          ) {
          core_types.push(Some(entry))
        }
      AliasOuter(kind, count, idx) =>
        if kind == 0x03 {
          if count == 0 {
            check_typeidx(idx, types.length())
            let new_idx = types.length()
            types.push(types[idx])
            resource_ids.push(resource_ids[idx])
            local_sizes.push(local_type_size_of(idx, local_sizes))
            local_depths.push(local_depths.get(idx).unwrap_or(1))
            if import_named_types.get(idx) is Some(_) {
              import_named_types.set(new_idx, 1)
            }
            if export_named_types.get(idx) is Some(_) {
              export_named_types.set(new_idx, 1)
            }
            if local_borrow_aliases.get(idx) == Some(true) {
              local_borrow_aliases.set(new_idx, true)
            }
            if unexportable_eq_targets.get(idx) == Some(true) {
              unexportable_eq_targets.set(new_idx, true)
            }
            if unusable_func_targets.get(idx) == Some(true) {
              unusable_func_targets.set(new_idx, true)
            }
            if unusable_inst_targets.get(idx) == Some(true) {
              unusable_inst_targets.set(new_idx, true)
            }
            if instance_aliases.get(idx) is Some(source) {
              instance_aliases.set(new_idx, source)
            }
          } else {
            let outer = outer_type_of_alias(self.type_outers, count, idx)
            let outer_tbl = self.type_outers[count - 1]
            if self.type_outer_depths[count - 1] < self.component_depth &&
              outer is Some(td) &&
              typedef_refers_to_resource(td, outer_tbl, Map([])) {
              raise SectionParseError(7, "transitively refers to resources")
            }
            let local_idx = types.length()
            let outer_borrows = self.export_scopes[count - 1].borrows
            let has_borrow = valtype_contains_borrow(
                TypeIdx(idx),
                outer_tbl,
                Map([]),
                borrow_aliases=outer_borrows,
              ) ||
              (
                count == 1 &&
                self.slot_arena is Some(arena) &&
                arena.get_slot(self.slot_scope_id, idx) is Some(slot) &&
                typesig_contains_borrow(
                  SlotSigResolver::new(arena).resolve_slot(slot),
                )
              )
            if has_borrow {
              local_borrow_aliases.set(local_idx, true)
            }
            let is_char = valtype_is_char(TypeIdx(idx), outer_tbl, Map([])) ||
              (
                count == 1 &&
                self.slot_arena is Some(arena) &&
                arena.get_slot(self.slot_scope_id, idx) is Some(slot) &&
                SlotSigResolver::new(arena).resolve_slot(slot) is Prim(Char)
              )
            let outer_rid = if outer is Some(ResourceType(_, _, _, _)) {
              let rid = next_decl_rid.val
              next_decl_rid.val += 1
              Some(rid)
            } else {
              None
            }
            let sanitized_td : @component.TypeDef? = match outer {
              None => None
              Some(ResourceType(_, _, _, _)) =>
                Some(ResourceType(-1, 0x7f, None, HostDefined))
              Some(ComponentType(_)) => Some(ComponentType([]))
              Some(InstanceType(_)) | Some(InstanceTypeEmpty) => {
                instance_aliases.set(local_idx, Outer(count, idx))
                let deeper_outers : Array[Array[@component.TypeDef?]] = [
                  for i in count..<self.type_outers.length() => {
                    self.type_outers[i]
                  }
                ]
                if component {
                  if !instancetype_valid_for_use_as_interface(
                      idx,
                      outer_tbl,
                      deeper_outers,
                      enclosing_named_types=Map([]),
                      as_instance=false,
                    ) {
                    unexportable_eq_targets.set(local_idx, true)
                  }
                  if !instancetype_valid_for_use_as_interface(
                      idx,
                      outer_tbl,
                      deeper_outers,
                      enclosing_named_types=Map([]),
                      as_instance=true,
                    ) {
                    unusable_inst_targets.set(local_idx, true)
                  }
                }
                Some(InstanceTypeEmpty)
              }
              Some(FuncType(ft)) => {
                if component &&
                  !functype_valid_in_interface(ft, outer_tbl, [], Map([])) {
                  unexportable_eq_targets.set(local_idx, true)
                  unusable_func_targets.set(local_idx, true)
                }
                let sanitized_params : Array[@component.Param] = [
                  for p in ft.params => { label: p.label, ty: Prim(U32), }
                ]
                Some(
                  FuncType({
                    is_async: ft.is_async,
                    params: sanitized_params,
                    result: ft.result.map(_ => Prim(U32)),
                  }),
                )
              }
              Some(Record(_) | Variant(_) | Flags(_) | Enum(_) as td) => {
                if component &&
                  !typedef_children_valid_in_interface(
                    td,
                    outer_tbl,
                    [],
                    Map([]),
                  ) {
                  unexportable_eq_targets.set(local_idx, true)
                }
                Some(Flags(["outer-nominal"]))
              }
              Some(_) =>
                if !component ||
                  valtype_valid_in_interface(
                    TypeIdx(idx),
                    outer_tbl,
                    [],
                    Map([]),
                    Map([]),
                  ) {
                  Some(DefValType(if is_char { Char } else { U32 }))
                } else {
                  unexportable_eq_targets.set(local_idx, true)
                  Some(Flags(["outer-compound"]))
                }
            }
            let s = if count <= self.size_outers.length() {
              local_type_size_of(idx, self.size_outers[count - 1])
            } else {
              1
            }
            types.push(sanitized_td)
            resource_ids.push(outer_rid)
            local_sizes.push(s)
            local_depths.push(1)
          }
        } else if kind == 0x110 {
          if count == 0 {
            check_core_typeidx(idx, core_types.length())
            core_types.push(core_types[idx])
          } else {
            core_types.push(
              outer_core_type_of_alias(self.core_type_outers, count, idx),
            )
          }
        } else {
          raise SectionParseError(7, "outer alias may only refer to types")
        }
      AliasInstanceExport(kind, inst_idx, export_name) => {
        if kind != 0x03 && kind != 0x05 && kind != 0x02 {
          raise SectionParseError(
            7, "alias export may only refer to types or instances",
          )
        }
        if inst_idx < 0 || inst_idx >= local_instances.length() {
          raise InvalidInstanceIndex(inst_idx)
        }
        let (inst_map_opt, inst_is_import) = local_instances[inst_idx]
        let expected_sort : @component.Sort = if kind == 0x03 {
          Type
        } else if kind == 0x05 {
          Instance
        } else {
          Value
        }
        let found_item = match inst_map_opt {
          Some(inst_map) =>
            match inst_map.get(export_name) {
              Some(item) => {
                if item.sort != expected_sort {
                  raise AliasTargetMismatch("instance export \{export_name}")
                }
                Some(item)
              }
              None => raise MissingInstanceExport(inst_idx, export_name)
            }
          None => None
        }
        if kind == 0x03 {
          let new_idx = types.length()
          match found_item {
            Some(item) => {
              if item.contains_borrow {
                local_borrow_aliases.set(new_idx, true)
              }
              let td = match item.td {
                Some(ResourceType(_, _, _, _)) =>
                  Some(
                    @component.TypeDef::ResourceType(
                      -1,
                      0x7f,
                      None,
                      HostDefined,
                    ),
                  )
                Some(InstanceType(_) | InstanceTypeEmpty) => {
                  if item.sub_exports is Some(exports) {
                    instance_aliases.set(new_idx, FromExport(exports))
                  }
                  Some(InstanceTypeEmpty)
                }
                Some(DefValType(p)) => Some(DefValType(p))
                Some(_) => Some(DefValType(U32))
                None => None
              }
              types.push(td)
              resource_ids.push(item.resource_id)
              if item.resource_id is Some(_) {
                if inst_is_import {
                  imports.resource_types.set(new_idx, 1)
                }
                exports.resource_types.set(new_idx, 1)
              }
            }
            None => {
              types.push(None)
              resource_ids.push(None)
            }
          }
          local_sizes.push(1)
          local_depths.push(1)
          if inst_is_import {
            import_named_types.set(new_idx, 1)
          }
          export_named_types.set(new_idx, 1)
        } else if kind == 0x05 {
          local_instances.push(
            (found_item.bind(item => item.sub_exports), inst_is_import),
          )
        } else {
          local_value_count += 1
        }
      }
      Type(td) => {
        nested_scope.validate_typedef(td, allow_resource_defs=false)
        let size = effective_typedef_size_with_outers(
          td, local_sizes, child_size_outers,
        )
        if size > 100000 {
          raise SectionParseError(7, "effective type size exceeds the limit")
        }
        let depth = effective_typedef_depth(td, local_depths)
        if depth > 100 {
          raise SectionParseError(7, "type nesting is too deep")
        }
        types.push(Some(td))
        resource_ids.push(None)
        local_sizes.push(size)
        local_depths.push(depth)
      }
      Import(name, attributes, desc) | Export(name, attributes, desc) => {
        let importing = decl is Import(_, _, _)
        let direction = if importing { "import" } else { "export" }
        let names = if importing { imports } else { exports }
        let active_named_types = if importing {
          import_named_types
        } else {
          export_named_types
        }
        validate_extern_name_string(name, self.cfg)
        validate_name_attributes_string(
          7,
          name,
          attributes,
          sort_of_externdesc(desc),
          self.cfg,
        )
        let key = if self.cfg.wit_names {
          wit_conflict_key(name)
        } else {
          ascii_lower_key(name)
        }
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
        if self.cfg.wit_names &&
          parse_bracket_resource_name(name) is Some(_) &&
          !(desc is FuncType(_)) {
          raise SectionParseError(7, "is not a func")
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
        if desc is CoreModuleType(tyidx) &&
          !(core_types[tyidx] is Some(Module(_))) {
          raise CoreTypeIndexNotModuleType(tyidx)
        }
        match desc {
          Type(bound) => {
            let new_idx = types.length()
            match bound {
              Eq(idx) => {
                if component && unexportable_eq_targets.get(idx) == Some(true) {
                  raise SectionParseError(
                    7,
                    "type not valid to be used as \{direction}",
                  )
                }
                if instance_aliases.get(idx) is Some(source) {
                  instance_aliases.set(new_idx, source)
                }
                if local_borrow_aliases.get(idx) is Some(contains_borrow) {
                  local_borrow_aliases.set(new_idx, contains_borrow)
                }
                types.push(types[idx])
                resource_ids.push(resource_ids[idx])
                local_sizes.push(local_type_size_of(idx, local_sizes))
                local_depths.push(local_depths.get(idx).unwrap_or(1))
                if types[idx] is Some(ResourceType(_, _, _, _)) {
                  names.resources.set(name, new_idx)
                  names.resource_types.set(new_idx, 1)
                }
              }
              SubResource => {
                let rid = next_decl_rid.val
                next_decl_rid.val += 1
                types.push(Some(ResourceType(-1, 0x7f, None, HostDefined)))
                resource_ids.push(Some(rid))
                local_sizes.push(1)
                local_depths.push(1)
                names.resources.set(name, new_idx)
                names.resource_types.set(new_idx, 1)
              }
            }
            if importing {
              import_named_types.set(new_idx, 1)
            }
            export_named_types.set(new_idx, 1)
            if component {
              if !valtype_valid_for_type_import_export(
                  TypeIdx(new_idx),
                  types,
                  resource_ids,
                  active_named_types,
                  Map([]),
                ) {
                raise SectionParseError(
                  7,
                  "type not valid to be used as \{direction}",
                )
              }
              if (
                  types[new_idx] is Some(InstanceType(_)) ||
                  types[new_idx] is Some(InstanceTypeEmpty)
                ) &&
                !instancetype_valid_for_use_as_interface(
                  new_idx,
                  types,
                  child_type_outers,
                  enclosing_named_types=active_named_types,
                  as_instance=false,
                  named_check_idx=match bound {
                    Eq(src_idx) => src_idx
                    SubResource => new_idx
                  },
                ) {
                raise SectionParseError(
                  7,
                  "type not valid to be used as \{direction}",
                )
              }
            }
          }
          FuncType(idx) => {
            guard types[idx] is Some(FuncType(ft)) else { continue }
            validate_bracketed_func_name(
              7,
              name,
              ft,
              types,
              resource_ids,
              names.resources,
            )
            if component {
              if unusable_func_targets.get(idx) == Some(true) ||
                (
                  importing &&
                  functype_uses_disallowed_resources(
                    ft,
                    types,
                    names.resource_types,
                  )
                ) ||
                !functype_valid_in_interface(
                  ft, types, resource_ids, active_named_types,
                ) {
                raise SectionParseError(
                  7,
                  "func not valid to be used as \{direction}",
                )
              }
            }
          }
          Value(Type(vt)) =>
            if component &&
              !valtype_valid_in_interface(
                vt,
                types,
                resource_ids,
                active_named_types,
                Map([]),
              ) {
              raise SectionParseError(
                7,
                "value not valid to be used as \{direction}",
              )
            }
          InstanceType(inst_tyidx) => {
            if component &&
              (
                unusable_inst_targets.get(inst_tyidx) == Some(true) ||
                !instancetype_valid_for_use_as_interface(
                  inst_tyidx,
                  types,
                  child_type_outers,
                  enclosing_named_types=active_named_types,
                  as_instance=true,
                )
              ) {
              raise SectionParseError(
                7,
                "instance not valid to be used as \{direction}",
              )
            }
            if importing {
              import_named_types.set(inst_tyidx, 1)
            }
            export_named_types.set(inst_tyidx, 1)
            let sub_map = extract_decl_local_instance_exports(
              inst_tyidx,
              child_export_scopes[:],
              next_decl_rid,
            )
            local_instances.push((sub_map, importing))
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
