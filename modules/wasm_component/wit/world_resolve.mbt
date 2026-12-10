///|
/// World resolution, include renames, and toplevel-use desugaring.

///|
fn resolve_world_in_package(
  pkg_key : String,
  world : World,
  pkgs : Map[String, Package],
  local_worlds : Map[String, World],
  iface_type_exports : Map[String, Map[String, TypeBinding]],
  iface_deps : Map[String, Array[IfaceRef]],
  resolved_worlds : Map[String, World],
  local_resolved_worlds : Map[String, World],
) -> World raise WitError {
  // 1) Expand includes.
  let mut items : Array[WorldItem] = []
  for wi in world.items {
    match wi {
      Include(inc) => {
        let included = resolve_world_ref(
          pkg_key,
          inc.path,
          local_worlds,
          pkgs,
          resolved_worlds,
          local_resolved_worlds,
        )
        let mut inc_items = included.items
        match inc.renames {
          Some(rs) => inc_items = apply_include_renames(inc_items, rs)
          None => ()
        }
        items = merge_world_items(items, inc_items)
      }
      _ => items.push(wi)
    }
  }

  // 2) Validate world-level `use` against target interface exports.
  // Also track required interfaces for transitive imports.
  let existing_imports : Map[String, IfaceRef] = Map([])
  let existing_exports : Map[String, IfaceRef] = Map([])
  let export_deps : Map[String, IfaceRef] = Map([])
  for wi in items {
    match wi {
      Import(p) | Export(p) => {
        let r = use_path_to_iface_ref(pkg_key, p)
        get_iface_type_exports(r, pkgs, iface_type_exports) |> ignore
        if wi is Export(_) {
          existing_exports.set(iface_key(r), r)
          for dep in iface_deps.get(iface_key(r)).unwrap_or([]) {
            export_deps.set(iface_key(dep), dep)
          }
        } else {
          existing_imports.set(iface_key(r), r)
        }
      }
      Use(u) => {
        let r = use_path_to_iface_ref(pkg_key, u.path)
        let exports = get_iface_type_exports(r, pkgs, iface_type_exports)
        for pair in u.names {
          let (n, _) = pair
          if exports.get(n) is None {
            raise ResolveError("unknown name `" + n + "` in use " + u.path.raw)
          }
        }
        existing_imports.set(iface_key(r), r)
      }
      ImportInlineInterface(_, iface) | ExportInlineInterface(_, iface) => {
        for ii in iface.items {
          match ii {
            Use(u) => {
              let r = use_path_to_iface_ref(pkg_key, u.path)
              let exports = get_iface_type_exports(r, pkgs, iface_type_exports)
              for pair in u.names {
                let (n, _) = pair
                if exports.get(n) is None {
                  raise ResolveError(
                    "unknown name `" + n + "` in use " + u.path.raw,
                  )
                }
              }
              if wi is ExportInlineInterface(_, _) {
                export_deps.set(iface_key(r), r)
              } else {
                existing_imports.set(iface_key(r), r)
              }
            }
            _ => ()
          }
        }
        validate_inline_interface_types(
          iface, iface_type_exports, pkgs, pkg_key,
        )
      }
      ImportFunc(f) | ExportFunc(f) =>
        // World-level function signatures can refer to world-defined types; validate later.
        f |> ignore
      _ => ()
    }
  }

  // 3) Add transitive interface imports implied by `use`.
  // Once an export takes a dependency from an import, the whole dependency
  // chain draws its types from imports.
  for (key, _) in existing_exports {
    ignore(export_deps.remove(key))
  }
  let imported_by_exports = compute_iface_closure(export_deps, iface_deps)
  for (key, dep) in imported_by_exports {
    if existing_exports.contains(key) {
      raise ResolveError(
        "world \{world.name} requires both the imported and exported interface `\{key}`",
      )
    }
    existing_imports.set(key, dep)
  }

  // An imported interface always draws its types from other imports, even
  // when the world also exports one of those interfaces.
  let imports = compute_iface_closure(existing_imports, iface_deps)
  let import_list = topo_sort_ifaces(imports, iface_deps)

  // Rebuild world items with new interface imports at the front.
  let rebuilt : Array[WorldItem] = []
  for r in import_list {
    rebuilt.push(Import({ raw: iface_ref_to_use_path(pkg_key, r), }))
  }
  // Keep non-interface-import items in original order, skipping old interface imports.
  for wi in items {
    if !(wi is Import(_)) {
      rebuilt.push(wi)
    }
  }
  // Validate world-local type definitions and world-level function signatures.
  validate_world_types(world.name, rebuilt, pkg_key, iface_type_exports, pkgs)
  |> ignore
  { name: world.name, items: rebuilt, }
}

///|
fn resolve_world_ref(
  cur_pkg_key : String,
  path : UsePath,
  local_worlds : Map[String, World],
  pkgs : Map[String, Package],
  resolved_worlds : Map[String, World],
  local_resolved_worlds : Map[String, World],
) -> World raise WitError {
  cur_pkg_key |> ignore
  match split_use_path(path) {
    (None, name, _) =>
      match local_resolved_worlds.get(name) {
        Some(w) => w
        None =>
          match local_worlds.get(name) {
            Some(_) =>
              raise ResolveError(
                "internal: world `" + name + "` not resolved yet",
              )
            None =>
              raise ResolveError("unknown world `" + name + "` in include")
          }
      }
    (Some(pkg_key), name, _) => {
      pkgs
      .get(pkg_key)
      .unwrap_or_else(() => {
        raise ResolveError("unknown package `" + pkg_key + "`")
      })
      |> ignore
      let k = pkg_key + "/" + name
      resolved_worlds
      .get(k)
      .unwrap_or_else(() => {
        raise ResolveError(
          "unknown world `" + name + "` in package `" + pkg_key + "`",
        )
      })
    }
  }
}

///|
fn apply_include_renames(
  items : Array[WorldItem],
  renames : Array[(String, String)],
) -> Array[WorldItem] raise WitError {
  let map : Map[String, String] = Map([])
  for pair in renames {
    let (from, to) = pair
    map.set(from, to)
  }
  // Ensure all renames match a renamable item.
  for pair in renames {
    let (from, _) = pair
    let mut found = false
    for wi in items {
      match wi {
        ImportFunc(f) => if f.name == from { found = true }
        ExportFunc(f) => if f.name == from { found = true }
        ImportInlineInterface(nm, _) => if nm == from { found = true }
        ExportInlineInterface(nm, _) => if nm == from { found = true }
        _ => ()
      }
    }
    if !found {
      raise ResolveError("no import or export kebab-name `" + from + "`")
    }
  }
  let out : Array[WorldItem] = []
  for wi in items {
    match wi {
      ImportFunc(f) =>
        match map.get(f.name) {
          Some(nm) =>
            out.push(
              ImportFunc({
                name: nm,
                is_async: f.is_async,
                params: f.params,
                results: f.results,
              }),
            )
          None => out.push(wi)
        }
      ExportFunc(f) =>
        match map.get(f.name) {
          Some(nm) =>
            out.push(
              ExportFunc({
                name: nm,
                is_async: f.is_async,
                params: f.params,
                results: f.results,
              }),
            )
          None => out.push(wi)
        }
      ImportInlineInterface(nm, iface) =>
        match map.get(nm) {
          Some(nn) => out.push(ImportInlineInterface(nn, iface))
          None => out.push(wi)
        }
      ExportInlineInterface(nm, iface) =>
        match map.get(nm) {
          Some(nn) => out.push(ExportInlineInterface(nn, iface))
          None => out.push(wi)
        }
      _ => out.push(wi)
    }
  }
  out
}

///|
fn merge_world_items(
  a : Array[WorldItem],
  b : Array[WorldItem],
) -> Array[WorldItem] {
  let seen : Map[String, Bool] = Map([])
  let out : Array[WorldItem] = []
  for wi in a {
    let k = world_item_key(wi)
    if k != "" {
      seen.set(k, true)
    }
    out.push(wi)
  }
  for wi in b {
    let k = world_item_key(wi)
    if k == "" || seen.get(k) is None {
      if k != "" {
        seen.set(k, true)
      }
      out.push(wi)
    }
  }
  out
}

///|
fn world_item_key(wi : WorldItem) -> String {
  match wi {
    Import(p) => "import:" + p.raw
    Export(p) => "export:" + p.raw
    ImportFunc(f) => "import-func:" + f.name
    ExportFunc(f) => "export-func:" + f.name
    ImportInlineInterface(nm, _) => "import-iface:" + nm
    ExportInlineInterface(nm, _) => "export-iface:" + nm
    TypeAlias(t) => "type:" + t.name
    Record(r) => "record:" + r.name
    Resource(r) => "resource:" + r.name
    Variant(v) => "variant:" + v.name
    Flags(f) => "flags:" + f.name
    Enum(e) => "enum:" + e.name
    _ => ""
  }
}

///|
fn compute_iface_closure(
  roots : Map[String, IfaceRef],
  iface_deps : Map[String, Array[IfaceRef]],
) -> Map[String, IfaceRef] raise WitError {
  let out : Map[String, IfaceRef] = Map([])
  let state : Map[String, VisitState] = Map([])
  fn dfs(k : String, r : IfaceRef) -> Unit raise WitError {
    match state.get(k) {
      Some(Done) => return
      Some(Visiting) =>
        raise ResolveError(
          "cycle in transitive interface dependencies involving `" + k + "`",
        )
      None => ()
    }
    state.set(k, Visiting)
    out.set(k, r)
    let deps = iface_deps.get(k).unwrap_or([])
    for d in deps {
      let dk = iface_key(d)
      dfs(dk, d)
    }
    state.set(k, Done)
  }

  for (k, r) in roots {
    dfs(k, r)
  }
  out
}

///|
fn topo_sort_ifaces(
  ifaces : Map[String, IfaceRef],
  iface_deps : Map[String, Array[IfaceRef]],
) -> Array[IfaceRef] raise WitError {
  let keys : Array[String] = []
  for kv in ifaces {
    let (k, _) = kv
    keys.push(k)
  }
  keys.sort()
  let deps_map : Map[String, Array[String]] = Map([])
  for k in keys {
    let ds : Array[String] = []
    for d in iface_deps.get(k).unwrap_or([]) {
      let dk = iface_key(d)
      if ifaces.get(dk) is Some(_) {
        ds.push(dk)
      }
    }
    deps_map.set(k, ds)
  }
  let sorted_keys = topo_sort_graph(keys, deps_map, fn(k) {
    "cycle in world interface imports involving `" + k + "`"
  })
  let out : Array[IfaceRef] = []
  for k in sorted_keys {
    out.push(
      ifaces
      .get(k)
      .unwrap_or_else(() => raise ResolveError("internal: missing iface ref")),
    )
  }
  out
}

///|
fn iface_ref_to_use_path(cur_pkg_key : String, r : IfaceRef) -> String {
  if r.pkg_key == cur_pkg_key {
    return r.name
  }
  // Convert `pkg_key` back to `pkg_name@ver` split.
  match find_last_code_unit(r.pkg_key, 64) {
    Some(i) => {
      let pkg_name = slice_ascii(r.pkg_key, 0, i)
      let ver = slice_ascii(r.pkg_key, i + 1, r.pkg_key.length())
      pkg_name + "/" + r.name + "@" + ver
    }
    None => r.pkg_key + "/" + r.name
  }
}

///|
fn validate_inline_interface_types(
  iface : InlineInterface,
  iface_type_exports : Map[String, Map[String, TypeBinding]],
  pkgs : Map[String, Package],
  pkg_key : String,
) -> Unit raise WitError {
  let scope = TypeNamespace("inline interface")
  scope.define_items(iface.items)
  for item in iface.items {
    if item is Use(use_) {
      scope.import_use(use_, pkg_key, pkgs, iface_type_exports) |> ignore
    }
  }
  scope.validate_items(iface.items)
}

///|
fn validate_world_types(
  world_name : String,
  items : Array[WorldItem],
  pkg_key : String,
  iface_type_exports : Map[String, Map[String, TypeBinding]],
  pkgs : Map[String, Package],
) -> Unit raise WitError {
  let declarations : Array[InterfaceItem] = []
  for item in items {
    if item.interface_declaration() is Some(declaration) {
      declarations.push(declaration)
    }
  }
  let scope = TypeNamespace("world `" + world_name + "`")
  scope.define_items(declarations)
  for item in declarations {
    if item is Use(use_) {
      scope.import_use(use_, pkg_key, pkgs, iface_type_exports) |> ignore
    }
  }
  let exports = TypeNamespace("exports of world `" + world_name + "`")
  for item in items {
    match item {
      ImportFunc(function_) => scope.add_name(function_.name)
      ImportInlineInterface(name, _) => scope.add_name(name)
      ExportFunc(function_) => exports.add_name(function_.name)
      ExportInlineInterface(name, _) => exports.add_name(name)
      _ => ()
    }
  }
  scope.validate_items(declarations)
  for item in items {
    if item is (ImportFunc(function_) | ExportFunc(function_)) {
      scope.validate_func_sig(function_)
    }
  }
}

///|
fn collect_toplevel_aliases(pkg : Package) -> Map[String, UsePath] {
  let m : Map[String, UsePath] = Map([])
  for it in pkg.items {
    if it is ToplevelUse(u) {
      let name = match u.as_name {
        Some(n) => n
        None => infer_toplevel_use_name(u.path)
      }
      m.set(name, u.path)
    }
  }
  m
}

///|
fn infer_toplevel_use_name(p : UsePath) -> String {
  // Inferred name is the last path segment before any `@version`.
  let raw = p.raw
  let mut base = raw
  if find_last_code_unit(raw, 64) is Some(i) && i > 0 {
    base = slice_ascii(raw, 0, i)
  }
  match find_last_code_unit(base, 47) {
    Some(i) => slice_ascii(base, i + 1, base.length())
    None => base
  }
}

///|
fn resolve_toplevel_alias(
  aliases : Map[String, UsePath],
  path : UsePath,
) -> UsePath {
  if find_last_code_unit(path.raw, 47) is Some(_) {
    return path
  }
  match aliases.get(path.raw) {
    Some(p) => p
    None => path
  }
}

///|
fn desugar_interface_aliases(
  iface : Interface,
  aliases : Map[String, UsePath],
) -> Interface {
  let items : Array[InterfaceItem] = []
  for it in iface.items {
    match it {
      Use(u) =>
        items.push(
          Use({ path: resolve_toplevel_alias(aliases, u.path), names: u.names, }),
        )
      _ => items.push(it)
    }
  }
  { name: iface.name, items, }
}

///|
fn desugar_world_aliases(w : World, aliases : Map[String, UsePath]) -> World {
  let items : Array[WorldItem] = []
  for it in w.items {
    match it {
      Import(p) => items.push(Import(resolve_toplevel_alias(aliases, p)))
      Export(p) => items.push(Export(resolve_toplevel_alias(aliases, p)))
      Include(inc) =>
        items.push(
          Include({
            path: resolve_toplevel_alias(aliases, inc.path),
            renames: inc.renames,
          }),
        )
      Use(u) =>
        items.push(
          Use({ path: resolve_toplevel_alias(aliases, u.path), names: u.names, }),
        )
      ImportInlineInterface(nm, iface) =>
        items.push(
          ImportInlineInterface(
            nm,
            desugar_inline_iface_aliases(iface, aliases),
          ),
        )
      ExportInlineInterface(nm, iface) =>
        items.push(
          ExportInlineInterface(
            nm,
            desugar_inline_iface_aliases(iface, aliases),
          ),
        )
      _ => items.push(it)
    }
  }
  { name: w.name, items, }
}

///|
fn desugar_inline_iface_aliases(
  iface : InlineInterface,
  aliases : Map[String, UsePath],
) -> InlineInterface {
  let items : Array[InterfaceItem] = []
  for it in iface.items {
    match it {
      Use(u) =>
        items.push(
          Use({ path: resolve_toplevel_alias(aliases, u.path), names: u.names, }),
        )
      _ => items.push(it)
    }
  }
  { items, }
}

///|
fn merge_packages(acc : Package?, pkg : Package) -> Package raise WitError {
  match acc {
    None => pkg
    Some(a) => {
      let name = match (a.name, pkg.name) {
        (Some(x), Some(y)) =>
          if x == y {
            Some(x)
          } else {
            raise ResolveError("conflicting package names")
          }
        (Some(x), None) => Some(x)
        (None, Some(y)) => Some(y)
        (None, None) => None
      }
      let version = match (a.version, pkg.version) {
        (Some(x), Some(y)) =>
          if x == y {
            Some(x)
          } else {
            raise ResolveError("conflicting package versions")
          }
        (Some(x), None) => Some(x)
        (None, Some(y)) => Some(y)
        (None, None) => None
      }
      let items = a.items + pkg.items
      let nested = a.nested + pkg.nested
      { name, version, items, nested, }
    }
  }
}

///|
/// Split a `use-path` into (package_key?, name, version?).
/// - Unqualified paths like `poll` => (None, "poll", None)
/// - Qualified paths like `wasi:io/poll@0.2.9` => (Some("wasi:io@0.2.9"), "poll", Some("0.2.9"))
fn split_use_path(path : UsePath) -> (String?, String, String?) {
  let raw = path.raw
  let mut base = raw
  let mut ver : String? = None
  // Version is a trailing `@...` with no further `/`.
  // '@' (64)
  if find_last_code_unit(raw, 64) is Some(i) && i > 0 && i + 1 < raw.length() {
    ver = Some(slice_ascii(raw, i + 1, raw.length()))
    base = slice_ascii(raw, 0, i)
  }
  // '/' (47)
  match find_last_code_unit(base, 47) {
    Some(i) => {
      let pkg_name = slice_ascii(base, 0, i)
      let name = slice_ascii(base, i + 1, base.length())
      let pkg_key = match ver {
        Some(v) => pkg_name + "@" + v
        None => pkg_name
      }
      (Some(pkg_key), name, ver)
    }
    None => (None, base, ver)
  }
}

///|
fn find_last_code_unit(s : String, cu : Int32) -> Int32? {
  let mut found : Int32? = None
  for i in 0..<s.length() {
    if s.code_unit_at(i).to_int() == cu {
      found = Some(i)
    }
  }
  found
}

///|
fn slice_ascii(s : String, start : Int32, end : Int32) -> String {
  let clamped_end = if end < s.length() { end } else { s.length() }
  if start >= clamped_end {
    ""
  } else {
    s[start:clamped_end].to_owned()
  }
}

///|
