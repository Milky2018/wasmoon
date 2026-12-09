///|
/// Resource reachability, effective type size, and nesting-depth metrics on
/// Component Model type definitions.

///|
fn valtype_refers_to_resource(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() || visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let any = match type_table[idx] {
          None => false
          Some(td) => typedef_refers_to_resource(td, type_table, visiting)
        }
        ignore(visiting.remove(idx))
        any
      }
  }
}

///|
fn functype_refers_to_resource(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  if ft.params.any(p => valtype_refers_to_resource(p.ty, type_table, visiting)) {
    return true
  }
  match ft.result {
    Some(r) => valtype_refers_to_resource(r, type_table, visiting)
    None => false
  }
}

///|
fn instance_decls_refer_to_resource(
  decls : Array[@component.InstanceDecl],
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  for d in decls {
    match d {
      Type(td) =>
        if typedef_refers_to_resource(td, type_table, visiting) {
          return true
        }
      Export(_, _, desc) =>
        if externdesc_refers_to_resource(desc, type_table, visiting) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn component_decls_refer_to_resource(
  decls : Array[@component.ComponentDecl],
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  for d in decls {
    match d {
      Type(td) =>
        if typedef_refers_to_resource(td, type_table, visiting) {
          return true
        }
      Import(_, _, desc) | Export(_, _, desc) =>
        if externdesc_refers_to_resource(desc, type_table, visiting) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn externdesc_refers_to_resource(
  desc : @component.ExternDesc,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match desc {
    Type(Eq(idx)) =>
      valtype_refers_to_resource(TypeIdx(idx), type_table, visiting)
    Type(SubResource) => true
    FuncType(tyidx) =>
      match type_table.get(tyidx).bind(v => v) {
        Some(FuncType(ft)) =>
          functype_refers_to_resource(ft, type_table, visiting)
        _ => false
      }
    InstanceType(tyidx) =>
      match type_table.get(tyidx).bind(v => v) {
        Some(InstanceType(decls)) =>
          instance_decls_refer_to_resource(decls, type_table, visiting)
        _ => false
      }
    ComponentType(tyidx) =>
      match type_table.get(tyidx).bind(v => v) {
        Some(ComponentType(decls)) =>
          component_decls_refer_to_resource(decls, type_table, visiting)
        _ => false
      }
    _ => false
  }
}

///|
fn typedef_refers_to_resource(
  td : @component.TypeDef,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match td {
    ResourceType(_, _, _, _) | Own(_) | Borrow(_) => true
    DefValType(_) => false
    Tuple(tys) =>
      tys.any(t => valtype_refers_to_resource(t, type_table, visiting))
    Record(fields) =>
      fields.any(f => valtype_refers_to_resource(f.ty, type_table, visiting))
    Variant(cases) =>
      cases.any(c => {
        c.ty is Some(t) && valtype_refers_to_resource(t, type_table, visiting)
      })
    Option(v) | List(v) | FixedList(v, _) =>
      valtype_refers_to_resource(v, type_table, visiting)
    MapType(k, v) =>
      valtype_refers_to_resource(k, type_table, visiting) ||
      valtype_refers_to_resource(v, type_table, visiting)
    Result(ok, err) =>
      (ok is Some(v) && valtype_refers_to_resource(v, type_table, visiting)) ||
      (err is Some(e) && valtype_refers_to_resource(e, type_table, visiting))
    Stream(Some(inner)) | Future(Some(inner)) =>
      valtype_refers_to_resource(inner, type_table, visiting)
    Stream(None) | Future(None) => false
    FuncType(ft) => functype_refers_to_resource(ft, type_table, visiting)
    ComponentType(decls) =>
      component_decls_refer_to_resource(decls, type_table, visiting)
    InstanceType(decls) =>
      instance_decls_refer_to_resource(decls, type_table, visiting)
    _ => false
  }
}

///|
/// Compute a conservative effective type size for component/instance types to
/// reject pathological graphs that explode when expanded (limit: 100_000).
fn clamp_type_size(size : Int32) -> Int32 {
  if size > 100000 {
    100001
  } else {
    size
  }
}

///|
fn add_type_size(acc : Int32, delta : Int32) -> Int32 {
  if acc > 100000 {
    return 100001
  }
  clamp_type_size(acc + clamp_type_size(delta))
}

///|
fn local_type_size_of(idx : Int32, local_sizes : Array[Int32]) -> Int32 {
  if idx >= 0 && idx < local_sizes.length() {
    local_sizes[idx]
  } else {
    1
  }
}

///|
fn externdesc_type_size(
  desc : @component.ExternDesc,
  local_sizes : Array[Int32],
) -> Int32 {
  match desc {
    ComponentType(tyidx)
    | InstanceType(tyidx)
    | FuncType(tyidx)
    | Type(Eq(tyidx)) => local_type_size_of(tyidx, local_sizes)
    Value(Type(TypeIdx(tyidx))) => local_type_size_of(tyidx, local_sizes)
    CoreModuleType(_) | Type(SubResource) | Value(_) => 1
  }
}

///|
fn record_outer_type_alias_size(
  kind : Int32,
  count : Int32,
  idx : Int32,
  size_outers : Array[Array[Int32]],
  local_sizes : Array[Int32],
) -> Unit {
  if kind == 0x03 {
    let s = if count == 0 {
      local_type_size_of(idx, local_sizes)
    } else if count >= 1 && count <= size_outers.length() {
      local_type_size_of(idx, size_outers[count - 1])
    } else {
      1
    }
    local_sizes.push(s)
  }
}

///|
fn effective_component_decls_size(
  decls : Array[@component.ComponentDecl],
  size_outers : Array[Array[Int32]],
) -> Int32 {
  let local_sizes : Array[Int32] = []
  let child_outers : Array[Array[Int32]] = [local_sizes, ..size_outers]
  let mut total = 1
  for d in decls {
    match d {
      Type(t) =>
        local_sizes.push(
          effective_typedef_size_with_outers(t, local_sizes, child_outers),
        )
      AliasOuter(kind, count, idx) =>
        record_outer_type_alias_size(kind, count, idx, size_outers, local_sizes)
      AliasInstanceExport(0x03, _, _) => local_sizes.push(1)
      Import(_, _, desc) | Export(_, _, desc) => {
        let s = externdesc_type_size(desc, local_sizes)
        total = add_type_size(total, s)
        if desc is Type(_) {
          local_sizes.push(s)
        }
      }
      _ => ()
    }
    if total > 100000 {
      return 100001
    }
  }
  total
}

///|
fn effective_instance_decls_size(
  decls : Array[@component.InstanceDecl],
  size_outers : Array[Array[Int32]],
) -> Int32 {
  let local_sizes : Array[Int32] = []
  let child_outers : Array[Array[Int32]] = [local_sizes, ..size_outers]
  let mut total = 1
  for d in decls {
    match d {
      Type(t) =>
        local_sizes.push(
          effective_typedef_size_with_outers(t, local_sizes, child_outers),
        )
      AliasOuter(kind, count, idx) =>
        record_outer_type_alias_size(kind, count, idx, size_outers, local_sizes)
      AliasInstanceExport(0x03, _, _) => local_sizes.push(1)
      Export(_, _, desc) => {
        let s = externdesc_type_size(desc, local_sizes)
        total = add_type_size(total, s)
        if desc is Type(_) {
          local_sizes.push(s)
        }
      }
      _ => ()
    }
    if total > 100000 {
      return 100001
    }
  }
  total
}

///|
fn effective_typedef_size(
  td : @component.TypeDef,
  local_sizes : Array[Int32],
  outer_sizes~ : Array[Array[Int32]] = [],
) -> Int32 {
  effective_typedef_size_with_outers(
    td,
    local_sizes,
    [local_sizes, ..outer_sizes],
  )
}

///|
fn effective_typedef_size_with_outers(
  td : @component.TypeDef,
  local_sizes : Array[Int32],
  size_outers : Array[Array[Int32]],
) -> Int32 {
  fn valtype_size(ty : @component.ValType) -> Int32 {
    match ty {
      Prim(_) => 1
      TypeIdx(idx) => local_type_size_of(idx, local_sizes)
    }
  }

  match td {
    ComponentType(decls) => effective_component_decls_size(decls, size_outers)
    InstanceType(decls) => effective_instance_decls_size(decls, size_outers)
    DefValType(_) => 1
    FuncType(ft) => {
      let mut total = 1
      for p in ft.params {
        total = add_type_size(total, valtype_size(p.ty))
        if total > 100000 {
          return 100001
        }
      }
      match ft.result {
        Some(r) => add_type_size(total, valtype_size(r))
        None => total
      }
    }
    Tuple(tys) => {
      let mut total = 1
      for t in tys {
        total = add_type_size(total, valtype_size(t))
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Record(fields) => {
      let mut total = 1
      for f in fields {
        total = add_type_size(total, valtype_size(f.ty))
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Variant(cases) => {
      let mut total = 1
      for c in cases {
        if c.ty is Some(t) {
          total = add_type_size(total, valtype_size(t))
        }
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Option(v) | List(v) | FixedList(v, _) => add_type_size(1, valtype_size(v))
    MapType(k, v) =>
      add_type_size(add_type_size(1, valtype_size(k)), valtype_size(v))
    Future(Some(v)) | Stream(Some(v)) => add_type_size(1, valtype_size(v))
    Result(ok, err) => {
      let mut total = 1
      if ok is Some(v) {
        total = add_type_size(total, valtype_size(v))
      }
      if err is Some(v) {
        total = add_type_size(total, valtype_size(v))
      }
      total
    }
    Flags(labels) | Enum(labels) => add_type_size(1, labels.length())
    _ => 1
  }
}

///|
/// Compute a conservative nesting depth for defined types (limit: 100).
fn valtype_nesting_depth(
  ty : @component.ValType,
  type_depths : Array[Int32],
) -> Int32 {
  match ty {
    Prim(_) => 0
    TypeIdx(idx) =>
      if idx >= 0 && idx < type_depths.length() {
        type_depths[idx]
      } else {
        0
      }
  }
}

///|
fn effective_typedef_depth(
  td : @component.TypeDef,
  type_depths : Array[Int32],
) -> Int32 {
  match td {
    DefValType(_) | FuncType(_) => 1
    List(v) | FixedList(v, _) | Option(v) | Future(Some(v)) | Stream(Some(v)) =>
      1 + valtype_nesting_depth(v, type_depths)
    MapType(k, v) => {
      let kd = valtype_nesting_depth(k, type_depths)
      let vd = valtype_nesting_depth(v, type_depths)
      1 + (if vd > kd { vd } else { kd })
    }
    Result(ok, err) => {
      let ok_d = match ok {
        Some(v) => valtype_nesting_depth(v, type_depths)
        None => 0
      }
      let err_d = match err {
        Some(v) => valtype_nesting_depth(v, type_depths)
        None => 0
      }
      1 + (if err_d > ok_d { err_d } else { ok_d })
    }
    Tuple(tys) => {
      let mut max_child = 0
      for v in tys {
        let d = valtype_nesting_depth(v, type_depths)
        if d > max_child {
          max_child = d
        }
      }
      1 + max_child
    }
    Record(fields) => {
      let mut max_child = 0
      for f in fields {
        let d = valtype_nesting_depth(f.ty, type_depths)
        if d > max_child {
          max_child = d
        }
      }
      1 + max_child
    }
    Variant(cases) => {
      let mut max_child = 0
      for c in cases {
        if c.ty is Some(v) {
          let d = valtype_nesting_depth(v, type_depths)
          if d > max_child {
            max_child = d
          }
        }
      }
      1 + max_child
    }
    _ => 1
  }
}
