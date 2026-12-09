///|
/// WIT -> Component Model AST builder backed by the shared Component encoder.

///|
priv struct TypeEnv {
  mut next_typeidx : Int32
  named_typeidx : Map[String, Int32]
  resources : Map[String, Bool]
  cache : Map[String, Int32]
  decls : Array[@component.InstanceDecl]
}

///|
fn TypeEnv::TypeEnv() -> TypeEnv {
  {
    next_typeidx: 0,
    named_typeidx: Map([]),
    resources: Map([]),
    cache: Map([]),
    decls: [],
  }
}

///|
fn TypeEnv::alloc_type(self : TypeEnv, typedef : @component.TypeDef) -> Int32 {
  let idx = self.next_typeidx
  self.next_typeidx += 1
  self.decls.push(Type(typedef))
  idx
}

///|
fn TypeEnv::alloc_alias_outer(self : TypeEnv, outer_typeidx : Int32) -> Int32 {
  let idx = self.next_typeidx
  self.next_typeidx += 1
  self.decls.push(
    AliasOuter(@component.Sort::Type.to_decl_alias_kind(), 1, outer_typeidx),
  )
  idx
}

///|
fn TypeEnv::export_type(
  self : TypeEnv,
  name : String,
  bound : @component.TypeBound,
) -> Int32 {
  self.decls.push(Export(name, [], Type(bound)))
  let idx = self.next_typeidx
  self.next_typeidx += 1
  self.named_typeidx.set(name, idx)
  idx
}

///|
fn TypeEnv::export_resource(self : TypeEnv, name : String) -> Int32 {
  let idx = self.export_type(name, SubResource)
  self.resources.set(name, true)
  idx
}

///|
fn wit_prim_from_id(name : String) -> @component.PrimValType? {
  if name == "error-context" {
    None
  } else {
    @component.PrimValType::from_name(name)
  }
}

///|
fn typeexpr_key_of_valtype(vt : @component.ValType) -> String {
  match vt {
    Prim(p) => "p:" + p.opcode().to_string()
    TypeIdx(i) => "t:" + i.to_string()
  }
}

///|
fn ensure_compound_type(
  env : TypeEnv,
  key : String,
  typedef : @component.TypeDef,
) -> Int32 {
  match env.cache.get(key) {
    Some(i) => i
    None => {
      let idx = env.alloc_type(typedef)
      env.cache.set(key, idx)
      idx
    }
  }
}

///|
fn lower_valtype_in_typedef(
  env : TypeEnv,
  t : TypeExpr,
) -> @component.ValType raise WitError {
  match t {
    Id(n) =>
      if n == "_" {
        raise EncodeError("wildcard `_` is only allowed in `result<_, E>`")
      } else {
        match wit_prim_from_id(n) {
          Some(p) => Prim(p)
          None =>
            if env.resources.get(n) is Some(true) {
              let ridx = env.named_typeidx
                .get(n)
                .unwrap_or_else(() => {
                  raise EncodeError("unknown resource `" + n + "`")
                })
              TypeIdx(ensure_compound_type(env, "own:\{ridx}", Own(ridx)))
            } else {
              match env.named_typeidx.get(n) {
                Some(i) => TypeIdx(i)
                None =>
                  raise EncodeError(
                    "unknown type `" + n + "` in type definition",
                  )
              }
            }
        }
      }
    Record(fields) => {
      let lowered : Array[@component.RecordField] = []
      for f in fields {
        lowered.push({ label: f.0, ty: lower_valtype_in_typedef(env, f.1), })
      }
      let key = "record:" +
        lowered
        .map(f => f.label + "=" + typeexpr_key_of_valtype(f.ty))
        .join(",")
      TypeIdx(ensure_compound_type(env, key, Record(lowered)))
    }
    Apply(name, args) =>
      match name {
        "list" => {
          if args.length() < 1 {
            raise EncodeError("list<T> requires an element type")
          }
          let elem = lower_valtype_in_typedef(env, args[0])
          let key = "list:" + typeexpr_key_of_valtype(elem)
          TypeIdx(ensure_compound_type(env, key, List(elem)))
        }
        "tuple" => {
          let elems : Array[@component.ValType] = []
          for a in args {
            elems.push(lower_valtype_in_typedef(env, a))
          }
          let key = "tuple:" + elems.map(typeexpr_key_of_valtype).join(",")
          TypeIdx(ensure_compound_type(env, key, Tuple(elems)))
        }
        "option" => {
          if args.length() != 1 {
            raise EncodeError("option<T> requires exactly one type argument")
          }
          let inner = lower_valtype_in_typedef(env, args[0])
          let key = "option:" + typeexpr_key_of_valtype(inner)
          TypeIdx(ensure_compound_type(env, key, Option(inner)))
        }
        "map" => {
          if args.length() != 2 {
            raise EncodeError("map<K, V> requires key and value types")
          }
          let k = lower_valtype_in_typedef(env, args[0])
          let v = lower_valtype_in_typedef(env, args[1])
          let key = "map:" +
            typeexpr_key_of_valtype(k) +
            "," +
            typeexpr_key_of_valtype(v)
          TypeIdx(ensure_compound_type(env, key, MapType(k, v)))
        }
        "result" => {
          let ok = if args.length() >= 1 {
            match args[0] {
              Id("_") => None
              other => Some(lower_valtype_in_typedef(env, other))
            }
          } else {
            None
          }
          let err = if args.length() >= 2 {
            match args[1] {
              Id("_") => None
              other => Some(lower_valtype_in_typedef(env, other))
            }
          } else {
            None
          }
          let key = "result:" +
            ok.map_or("".to_string(), typeexpr_key_of_valtype) +
            "|" +
            err.map_or("".to_string(), typeexpr_key_of_valtype)
          TypeIdx(ensure_compound_type(env, key, Result(ok, err)))
        }
        "future" => {
          let payload = if args.length() >= 1 {
            Some(lower_valtype_in_typedef(env, args[0]))
          } else {
            None
          }
          let key = "future:" +
            payload.map_or("".to_string(), typeexpr_key_of_valtype)
          TypeIdx(ensure_compound_type(env, key, Future(payload)))
        }
        "stream" => {
          let payload = if args.length() >= 1 {
            Some(lower_valtype_in_typedef(env, args[0]))
          } else {
            None
          }
          let key = "stream:" +
            payload.map_or("".to_string(), typeexpr_key_of_valtype)
          TypeIdx(ensure_compound_type(env, key, Stream(payload)))
        }
        "borrow" | "own" =>
          match args {
            [Id(resource)] => {
              guard env.named_typeidx.get(resource) is Some(ridx) else {
                raise EncodeError("unknown type `\{resource}` in \{name}<>")
              }
              let typedef : @component.TypeDef = if name == "borrow" {
                Borrow(ridx)
              } else {
                Own(ridx)
              }
              TypeIdx(ensure_compound_type(env, "\{name}:\{ridx}", typedef))
            }
            [_] => raise EncodeError("\{name}<> expects a type identifier")
            _ =>
              raise EncodeError("\{name}<T> requires exactly one type argument")
          }
        _ =>
          raise EncodeError(
            "unsupported type constructor `" + name + "` in type definition",
          )
      }
  }
}

///|
fn lower_valtype_in_value(
  env : TypeEnv,
  t : TypeExpr,
) -> @component.ValType raise WitError {
  match t {
    Id(n) =>
      match wit_prim_from_id(n) {
        Some(p) => Prim(p)
        None =>
          if env.resources.get(n) is Some(true) {
            let ridx = env.named_typeidx
              .get(n)
              .unwrap_or_else(() => {
                raise EncodeError("unknown resource `" + n + "`")
              })
            let key = "own:" + ridx.to_string()
            TypeIdx(ensure_compound_type(env, key, Own(ridx)))
          } else {
            match env.named_typeidx.get(n) {
              Some(i) => TypeIdx(i)
              None =>
                raise EncodeError(
                  "unknown type `" + n + "` in function signature",
                )
            }
          }
      }
    _ => lower_valtype_in_typedef(env, t)
  }
}

///|
fn build_instancetype_typedef(
  decls : Array[@component.InstanceDecl],
) -> @component.TypeDef {
  if decls.is_empty() {
    InstanceTypeEmpty
  } else {
    InstanceType(decls)
  }
}

///|
fn build_interface_instancetype_full(
  iface : Interface,
  imported_types : Array[(String, Int32, Bool)],
) -> @component.TypeDef raise WitError {
  // imported_types: (local_name, outer_typeidx, is_resource)
  let env = TypeEnv()

  // Re-export imported types/resources via alias outer + type export.
  for (local_name, outer_ti, is_res) in imported_types {
    let alias_idx = env.alloc_alias_outer(outer_ti)
    env.export_type(local_name, Eq(alias_idx)) |> ignore
    if is_res {
      env.resources.set(local_name, true)
    }
  }

  let local_types : Map[String, InterfaceItem] = Map([])
  for item in iface.items {
    let name = match item {
      TypeAlias(t) => t.name
      Record(r) => r.name
      Variant(v) => v.name
      Flags(f) => f.name
      Enum(e) => e.name
      Resource(r) => r.name
      _ => continue
    }
    local_types.set(name, item)
  }

  fn collect_deps(t : TypeExpr, deps : Set[String]) -> Unit {
    match t {
      Id(name) =>
        if wit_prim_from_id(name) is None && local_types.contains(name) {
          deps.insert(name)
        }
      Apply(_, args) =>
        for arg in args {
          collect_deps(arg, deps)
        }
      Record(fields) =>
        for (_, ty) in fields {
          collect_deps(ty, deps)
        }
    }
  }

  let roots : Array[String] = []
  let deps_map : Map[String, Array[String]] = Map([])
  for (name, item) in local_types {
    // Bare aliases and local resources are emitted early only when reachable
    // from another type definition; otherwise they keep their WIT section position.
    if item is TypeAlias({ ty: Id(_), .. }) || item is Resource(_) {
      let deps : Set[String] = Set([])
      if item is TypeAlias(t) {
        collect_deps(t.ty, deps)
      }
      deps_map.set(name, deps.to_array())
      continue
    }
    let deps : Set[String] = Set([])
    match item {
      TypeAlias(t) => collect_deps(t.ty, deps)
      Record(r) =>
        for (_, ty) in r.fields {
          collect_deps(ty, deps)
        }
      Variant(v) =>
        for c in v.cases {
          if c.payload is Some(ty) {
            collect_deps(ty, deps)
          }
        }
      _ => ()
    }
    roots.push(name)
    deps_map.set(name, deps.to_array())
  }
  let order = topo_sort_graph(
    roots,
    deps_map,
    name => "cycle in interface types at `" + name + "`",
    make_error=msg => EncodeError(msg),
  )

  for name in order {
    match local_types.get(name) {
      Some(TypeAlias(t)) =>
        match t.ty {
          Id(rhs) =>
            match wit_prim_from_id(rhs) {
              Some(p) => {
                let base = env.alloc_type(DefValType(p))
                env.export_type(t.name, Eq(base)) |> ignore
              }
              None => {
                let target = env.named_typeidx
                  .get(rhs)
                  .unwrap_or_else(() => {
                    raise EncodeError("unknown type `" + rhs + "`")
                  })
                env.export_type(t.name, Eq(target)) |> ignore
                if env.resources.get(rhs) is Some(true) {
                  env.resources.set(t.name, true)
                }
              }
            }
          Record(fields) => {
            let lowered : Array[@component.RecordField] = [
              for (label, ty) in fields => {
                { label, ty: lower_valtype_in_typedef(env, ty), }
              }
            ]
            let base = env.alloc_type(Record(lowered))
            env.export_type(t.name, Eq(base)) |> ignore
          }
          Apply(nm, args) => {
            let td : @component.TypeDef = match nm {
              "list" => {
                if args.length() < 1 {
                  raise EncodeError("list<T> requires an element type")
                }
                List(lower_valtype_in_typedef(env, args[0]))
              }
              "map" => {
                if args.length() != 2 {
                  raise EncodeError("map<K, V> requires key and value types")
                }
                MapType(
                  lower_valtype_in_typedef(env, args[0]),
                  lower_valtype_in_typedef(env, args[1]),
                )
              }
              "tuple" =>
                Tuple([ for a in args => lower_valtype_in_typedef(env, a) ])
              "option" => {
                if args.length() != 1 {
                  raise EncodeError(
                    "option<T> requires exactly one type argument",
                  )
                }
                Option(lower_valtype_in_typedef(env, args[0]))
              }
              "result" => {
                let ok = if args.length() >= 1 {
                  match args[0] {
                    Id("_") => None
                    other => Some(lower_valtype_in_typedef(env, other))
                  }
                } else {
                  None
                }
                let err = if args.length() >= 2 {
                  match args[1] {
                    Id("_") => None
                    other => Some(lower_valtype_in_typedef(env, other))
                  }
                } else {
                  None
                }
                Result(ok, err)
              }
              "future" => {
                let payload = if args.length() >= 1 {
                  Some(lower_valtype_in_typedef(env, args[0]))
                } else {
                  None
                }
                Future(payload)
              }
              "stream" => {
                let payload = if args.length() >= 1 {
                  Some(lower_valtype_in_typedef(env, args[0]))
                } else {
                  None
                }
                Stream(payload)
              }
              "borrow" | "own" =>
                match args {
                  [Id(resource)] => {
                    guard env.named_typeidx.get(resource) is Some(ridx) else {
                      raise EncodeError("unknown type `\{resource}` in \{nm}<>")
                    }
                    if nm == "borrow" {
                      Borrow(ridx)
                    } else {
                      Own(ridx)
                    }
                  }
                  [_] => raise EncodeError("\{nm}<> expects a type identifier")
                  _ =>
                    raise EncodeError(
                      "\{nm}<T> requires exactly one type argument",
                    )
                }
              _ =>
                raise EncodeError(
                  "unsupported type alias RHS for `" + t.name + "`",
                )
            }
            let base = env.alloc_type(td)
            env.export_type(t.name, Eq(base)) |> ignore
          }
        }
      Some(Record(r)) => {
        let fields : Array[@component.RecordField] = [
          for (label, ty) in r.fields => {
            { label, ty: lower_valtype_in_typedef(env, ty), }
          }
        ]
        let base = env.alloc_type(Record(fields))
        env.export_type(r.name, Eq(base)) |> ignore
      }
      Some(Variant(v)) => {
        let cases : Array[@component.VariantCase] = []
        for c in v.cases {
          let payload = match c.payload {
            None => None
            Some(t) => Some(lower_valtype_in_typedef(env, t))
          }
          cases.push({ label: c.name, ty: payload, refines: None, })
        }
        let base = env.alloc_type(Variant(cases))
        env.export_type(v.name, Eq(base)) |> ignore
      }
      Some(Flags(f)) => {
        let base = env.alloc_type(Flags(f.flags))
        env.export_type(f.name, Eq(base)) |> ignore
      }
      Some(Enum(e)) => {
        let base = env.alloc_type(Enum(e.cases))
        env.export_type(e.name, Eq(base)) |> ignore
      }
      Some(Resource(r)) =>
        if !env.named_typeidx.contains(r.name) {
          env.export_resource(r.name) |> ignore
        }
      _ => ()
    }
  }

  // Emit any remaining pure `type a = b` aliases (topologically ordered) and resources.
  let bare_roots : Array[String] = []
  for it in iface.items {
    if it is TypeAlias(t) &&
      t.ty is Id(_) &&
      !env.named_typeidx.contains(t.name) {
      bare_roots.push(t.name)
    }
  }
  if !bare_roots.is_empty() {
    let bare_order = topo_sort_graph(
      bare_roots,
      deps_map,
      name => "cycle in interface types at `" + name + "`",
      make_error=msg => EncodeError(msg),
    )
    for name in bare_order {
      match local_types.get(name) {
        Some(Resource(r)) =>
          if !env.named_typeidx.contains(r.name) {
            env.export_resource(r.name) |> ignore
          }
        Some(TypeAlias(t)) =>
          if t.ty is Id(rhs) && !env.named_typeidx.contains(t.name) {
            match wit_prim_from_id(rhs) {
              Some(p) => {
                let base = env.alloc_type(DefValType(p))
                env.export_type(t.name, Eq(base)) |> ignore
              }
              None => {
                let target = env.named_typeidx
                  .get(rhs)
                  .unwrap_or_else(() => {
                    raise EncodeError("unknown type `" + rhs + "`")
                  })
                env.export_type(t.name, Eq(target)) |> ignore
                if env.resources.get(rhs) is Some(true) {
                  env.resources.set(t.name, true)
                }
              }
            }
          }
        _ => ()
      }
    }
  }

  for it in iface.items {
    if it is Resource(r) && !env.named_typeidx.contains(r.name) {
      env.export_resource(r.name) |> ignore
    }
  }

  for it in iface.items {
    match it {
      Func(f) => {
        let params : Array[@component.Param] = []
        for p in f.params {
          params.push({ label: p.0, ty: lower_valtype_in_value(env, p.1), })
        }
        let result = if f.results.length() == 0 {
          None
        } else if f.results.length() == 1 {
          Some(lower_valtype_in_value(env, f.results[0].1))
        } else {
          raise EncodeError(
            "unsupported WIT function results (expected 0 or 1 result): `" +
            f.name +
            "`",
          )
        }
        let ft_idx = env.alloc_type(
          FuncType({ is_async: f.is_async, params, result, }),
        )
        env.decls.push(Export(f.name, [], FuncType(ft_idx)))
      }
      Resource(r) =>
        for m in r.methods {
          let self_ty = lower_valtype_in_value(
            env,
            Apply("borrow", [Id(r.name)]),
          )
          let params : Array[@component.Param] = [
            { label: "self", ty: self_ty, },
          ]
          for p in m.params {
            params.push({ label: p.0, ty: lower_valtype_in_value(env, p.1), })
          }
          let result = if m.results.length() == 0 {
            None
          } else if m.results.length() == 1 {
            Some(lower_valtype_in_value(env, m.results[0].1))
          } else {
            raise EncodeError(
              "unsupported WIT method results (expected 0 or 1 result): `" +
              m.name +
              "`",
            )
          }
          let ft_idx = env.alloc_type(
            FuncType({ is_async: m.is_async, params, result, }),
          )
          env.decls.push(
            Export("[method]" + r.name + "." + m.name, [], FuncType(ft_idx)),
          )
        }
      _ => ()
    }
  }
  build_instancetype_typedef(env.decls)
}

///|
fn Interface::declares_resource(self : Interface, name : String) -> Bool {
  self.items.any(item => item is Resource(resource) && resource.name == name)
}

///|
fn build_interface_instancetype_types_only(
  iface : Interface,
) -> @component.TypeDef raise WitError {
  let items : Array[InterfaceItem] = []
  for it in iface.items {
    match it {
      TypeAlias(_) | Record(_) | Variant(_) | Flags(_) | Enum(_) =>
        items.push(it)
      Resource(r) => items.push(Resource({ name: r.name, methods: [], }))
      _ => ()
    }
  }
  build_interface_instancetype_full({ name: iface.name, items, }, [])
}

///|
fn build_componenttype_wrapper_for_interface(
  iface : Interface,
  pkg_key : String,
  pkg_name : String,
  pkg_version : String?,
  iface_map : Map[String, Interface],
) -> @component.TypeDef raise WitError {
  let deps : Map[String, Array[(String, String?)]] = Map([])
  for it in iface.items {
    if it is Use(u) {
      let (pkg_key_opt, name, _) = split_use_path(u.path)
      let dep_key = pkg_key_opt.unwrap_or(pkg_key)
      let iface_key = dep_key + "#" + name
      let list = deps.get(iface_key).unwrap_or([])
      for pair in u.names {
        list.push(pair)
      }
      deps.set(iface_key, list)
    }
  }
  let decls : Array[@component.ComponentDecl] = []
  let mut next_typeidx = 0
  let mut next_instanceidx = 0
  let imported_types : Array[(String, Int32, Bool)] = []
  let type_kind = @component.Sort::Type.to_decl_alias_kind()

  // Encode dependencies as imported instances and alias their type exports.
  for (iface_key, names) in deps.iter() {
    let dep_iface = iface_map
      .get(iface_key)
      .unwrap_or_else(() => {
        raise EncodeError("unknown interface `" + iface_key + "`")
      })
    let hash = find_last_code_unit(iface_key, '#')
    let dep_pkg_key = match hash {
      Some(i) => slice_ascii(iface_key, 0, i)
      None => iface_key
    }
    let dep_iface_name = match hash {
      Some(i) => slice_ascii(iface_key, i + 1, iface_key.length())
      None => dep_iface.name
    }
    let (dep_pkg_name, dep_ver) = split_pkg_key(dep_pkg_key)
    let dep_full = iface_full_name(dep_pkg_name, dep_iface_name, dep_ver)
    decls.push(Type(build_interface_instancetype_types_only(dep_iface)))
    let dep_inst_typeidx = next_typeidx
    next_typeidx += 1
    decls.push(Import(dep_full, [], InstanceType(dep_inst_typeidx)))
    let dep_inst_idx = next_instanceidx
    next_instanceidx += 1
    for pair in names {
      let remote = pair.0
      let local_name = pair.1.unwrap_or(remote)
      decls.push(AliasInstanceExport(type_kind, dep_inst_idx, remote))
      let outer_ti = next_typeidx
      next_typeidx += 1
      imported_types.push(
        (local_name, outer_ti, dep_iface.declares_resource(remote)),
      )
    }
  }

  decls.push(Type(build_interface_instancetype_full(iface, imported_types)))
  let my_inst_typeidx = next_typeidx
  let full = iface_full_name(pkg_name, iface.name, pkg_version)
  decls.push(Export(full, [], InstanceType(my_inst_typeidx)))
  ComponentType(decls)
}

///|
fn build_componenttype_inner_for_world(
  world : World,
  cur_pkg_key : String,
  iface_map : Map[String, Interface],
) -> @component.TypeDef raise WitError {
  let decls : Array[@component.ComponentDecl] = []
  let declared : Set[(String, Bool)] = Set([])
  let entries : Array[(IfaceRef, Bool)] = []
  for wi in world.items {
    match wi {
      Import(path) | Export(path) => {
        let ref_ = use_path_to_iface_ref(cur_pkg_key, path)
        let importing = wi is Import(_)
        let key = (iface_key(ref_), importing)
        if declared.contains(key) {
          raise EncodeError(
            "duplicate interface `" +
            path.raw +
            "` in world `" +
            world.name +
            "`",
          )
        }
        declared.insert(key)
        entries.push((ref_, importing))
      }
      _ =>
        raise EncodeError(
          "unsupported world item for component encoding (only `import`/`export` of interfaces is supported): `" +
          world.name +
          "`",
        )
    }
  }
  let instances : Map[(String, Bool), Int32] = Map([])
  let visiting : Set[(String, Bool)] = Set([])
  let mut next_type = 0
  fn emit_instance(ref_ : IfaceRef, importing : Bool) -> Int32 raise WitError {
    let key = (iface_key(ref_), importing)
    if instances.get(key) is Some(idx) {
      return idx
    }
    if visiting.contains(key) {
      raise EncodeError(
        "cyclic interface dependency in world `" + world.name + "`",
      )
    }
    visiting.insert(key)
    guard iface_map.get(ref_.pkg_key + "#" + ref_.name) is Some(iface) else {
      raise EncodeError(
        "unknown interface `" + key.0 + "` in world `" + world.name + "`",
      )
    }
    let imported_types = []
    for item in iface.items {
      if item is Use(use_) {
        let src = use_path_to_iface_ref(ref_.pkg_key, use_.path)
        // An exported interface uses its exported dependencies when present.
        // Imported interfaces always draw their types from imports.
        let src_idx = emit_instance(
          src,
          importing || !declared.contains((iface_key(src), false)),
        )
        let src_iface = iface_map[src.pkg_key + "#" + src.name]
        for (remote, rename) in use_.names {
          let is_resource = src_iface.declares_resource(remote)
          decls.push(
            AliasInstanceExport(
              @component.Sort::Type.to_decl_alias_kind(),
              src_idx,
              remote,
            ),
          )
          imported_types.push(
            (rename.unwrap_or(remote), next_type, is_resource),
          )
          next_type += 1
        }
      }
    }
    let (pkg, ver) = split_pkg_key(ref_.pkg_key)
    let full = iface_full_name(pkg, ref_.name, ver)
    decls.push(Type(build_interface_instancetype_full(iface, imported_types)))
    decls.push(
      if importing {
        Import(full, [], InstanceType(next_type))
      } else {
        Export(full, [], InstanceType(next_type))
      },
    )
    next_type += 1
    let idx = instances.length()
    instances.set(key, idx)
    visiting.remove(key) |> ignore
    idx
  }
  for (ref_, importing) in entries {
    ignore(emit_instance(ref_, importing))
  }
  ComponentType(decls)
}

///|
fn build_componenttype_wrapper_for_world(
  world : World,
  cur_pkg_key : String,
  pkg_name : String,
  pkg_version : String?,
  iface_map : Map[String, Interface],
) -> @component.TypeDef raise WitError {
  let inner = build_componenttype_inner_for_world(world, cur_pkg_key, iface_map)
  let full = world_full_name(pkg_name, world.name, pkg_version)
  ComponentType([Type(inner), Export(full, [], ComponentType(0))])
}

///|
fn pkg_key_of(pkg : Package) -> String raise WitError {
  let name = match pkg.name {
    Some(n) => n
    None => raise EncodeError("missing `package` header")
  }
  match pkg.version {
    Some(v) => name + "@" + v
    None => name
  }
}

///|
fn split_pkg_key(key : String) -> (String, String?) {
  match find_last_code_unit(key, '@') {
    Some(i) if i > 0 && i + 1 < key.length() =>
      (slice_ascii(key, 0, i), Some(slice_ascii(key, i + 1, key.length())))
    _ => (key, None)
  }
}

///|
fn iface_full_name(pkg_name : String, iface : String, ver : String?) -> String {
  match ver {
    Some(v) => pkg_name + "/" + iface + "@" + v
    None => pkg_name + "/" + iface
  }
}

///|
fn world_full_name(pkg_name : String, world : String, ver : String?) -> String {
  match ver {
    Some(v) => pkg_name + "/" + world + "@" + v
    None => pkg_name + "/" + world
  }
}

///|
fn make_wit_type_export(name : String, typeidx : Int32) -> @component.Export {
  {
    name: Plain(@utf8.encode(name)),
    attributes: [],
    sortidx: { sort: Type, idx: typeidx, },
    desc: None,
  }
}

///|
fn build_wit_package_wrappers(
  res : ResolveResult,
) -> Array[(String, @component.TypeDef)] raise WitError {
  let root_key = pkg_key_of(res.root)
  let (root_pkg_name, root_pkg_ver) = split_pkg_key(root_key)
  let iface_map : Map[String, Interface] = Map([])
  let all : Array[Package] = [res.root]
  for d in res.deps {
    all.push(d)
  }
  for pkg in all {
    let pkg_key = pkg_key_of(pkg)
    for it in pkg.items {
      if it is Interface(i) {
        iface_map.set(pkg_key + "#" + i.name, i)
      }
    }
  }

  let root_ifaces : Array[Interface] = []
  let root_worlds : Array[World] = []
  for it in res.root.items {
    match it {
      Interface(i) => root_ifaces.push(i)
      World(w) => root_worlds.push(w)
      _ => ()
    }
  }
  root_ifaces.sort_by((a, b) => a.name.compare(b.name))
  root_worlds.sort_by((a, b) => a.name.compare(b.name))

  let wrappers = []
  for iface in root_ifaces {
    let wrapper = build_componenttype_wrapper_for_interface(
      iface, root_key, root_pkg_name, root_pkg_ver, iface_map,
    )
    wrappers.push((iface.name, wrapper))
  }
  for world in root_worlds {
    let wrapper = build_componenttype_wrapper_for_world(
      world, root_key, root_pkg_name, root_pkg_ver, iface_map,
    )
    wrappers.push((world.name, wrapper))
  }
  wrappers
}

///|
pub fn encode_wit_component_wasm(res : ResolveResult) -> Bytes raise WitError {
  let sections : Array[@component.ComponentSection] = []
  for i, pair in build_wit_package_wrappers(res) {
    let (name, wrapper) = pair
    sections.push(Type([wrapper]))
    sections.push(Export([make_wit_type_export(name, 2 * i)]))
  }
  @component.encode_component_sections(sections)
}
