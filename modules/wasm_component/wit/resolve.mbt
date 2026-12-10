///|
pub(all) struct ResolveResult {
  root : Package
  deps : Array[Package]
}

///|
/// Apply file-scoped `toplevel-use` aliases to all paths within this document and
/// remove the resolved `toplevel-use` items.
pub fn desugar_toplevel_use(doc : Package) -> Package raise WitError {
  let aliases = collect_toplevel_aliases(doc)
  let items : Array[TopItem] = []
  for it in doc.items {
    match it {
      ToplevelUse(_) => ()
      Interface(i) =>
        items.push(Interface(desugar_interface_aliases(i, aliases)))
      World(w) => items.push(World(desugar_world_aliases(w, aliases)))
    }
  }
  let nested : Array[Package] = []
  for p in doc.nested {
    nested.push(desugar_toplevel_use(p))
  }
  { name: doc.name, version: doc.version, items, nested, }
}

///|
/// Merge multiple WIT documents (e.g. all `*.wit` files in a directory) into one package.
/// Note: for correct `toplevel-use` scoping, each document is desugared individually first.
pub fn merge_package_files(docs : Array[Package]) -> Package raise WitError {
  let mut merged : Package? = None
  for d in docs {
    let dd = desugar_toplevel_use(d)
    merged = Some(merge_packages(merged, dd))
  }
  merged.unwrap_or({ name: None, version: None, items: [], nested: [], })
}

///|
/// Parse+resolve a root package against a flat list of dependency packages, producing:
/// - `root`: the resolved root package (no nested packages)
/// - `deps`: all other resolved packages (no nested packages), in topological order.
///
/// The default CLI output can inline `deps` into `root.nested`.
pub fn resolve_package(
  root : Package,
  deps : Array[Package],
) -> ResolveResult raise WitError {
  let root_doc = desugar_toplevel_use(root)
  if root_doc.name is None {
    raise ResolveError(
      "no `package` header was found in any WIT file for this package",
    )
  }
  let pkgs : Map[String, Package] = Map([])
  add_pkg_recursive_strict(pkgs, root_doc)
  for d in deps {
    add_pkg_recursive_strict(pkgs, desugar_toplevel_use(d))
  }
  let order = topo_sort_packages(pkgs)

  // Global interface dependency information for world transitive-import computation.
  let iface_type_exports : Map[String, Map[String, TypeBinding]] = Map([]) // iface_key -> exported type/resource names
  let iface_deps : Map[String, Array[IfaceRef]] = Map([]) // iface_key -> direct interface deps
  let resolved_pkgs : Map[String, Package] = Map([])
  let resolved_worlds : Map[String, World] = Map([]) // world_key -> resolved world
  for key in order {
    let pkg = pkgs
      .get(key)
      .unwrap_or_else(() => {
        raise ResolveError("internal: missing package `" + key + "`")
      })
    let (pkg_out, worlds_out) = resolve_one_package(
      key, pkg, pkgs, iface_type_exports, iface_deps, resolved_worlds,
    )
    resolved_pkgs.set(key, pkg_out)
    for (wk, wv) in worlds_out {
      resolved_worlds.set(wk, wv)
    }
  }
  let root_key = package_key(root_doc)
  let root_pkg = resolved_pkgs
    .get(root_key)
    .unwrap_or_else(() => {
      raise ResolveError("internal: missing resolved root package")
    })
  let out_deps : Array[Package] = []
  for k in order {
    if k != root_key {
      out_deps.push(
        resolved_pkgs
        .get(k)
        .unwrap_or_else(() => {
          raise ResolveError("internal: missing resolved package `" + k + "`")
        }),
      )
    }
  }
  { root: root_pkg, deps: out_deps, }
}

// ============================================================
// World import helpers
// ============================================================

///|
/// "Importize" a world: drop all original imports and convert exports into imports.
///
/// The resulting world describes the interface needed to *import* a component
/// that implements the original world's exports.
pub fn importize_world(world : World, out_name : String) -> World {
  let items : Array[WorldItem] = []
  for wi in world.items {
    match wi {
      Import(_) | ImportFunc(_) | ImportInlineInterface(_, _) =>
        // Drop original imports.
        ()
      Export(p) => items.push(Import(p))
      ExportFunc(f) => items.push(ImportFunc(f))
      ExportInlineInterface(n, iface) =>
        items.push(ImportInlineInterface(n, iface))
      // Keep non import/export items (types, includes, use, etc.) so any
      // exported signatures that reference them remain valid.
      _ => items.push(wi)
    }
  }
  { name: out_name, items, }
}

///|
/// Build a "printable" resolved package that contains only non-world top items
/// plus a single importized world (and inlined `deps` as `nested`).
pub fn importize_resolved_package(
  res : ResolveResult,
  world_name : String,
  out_world_name~ : String? = None,
) -> Package raise WitError {
  let mut target : World? = None
  let items : Array[TopItem] = []
  for it in res.root.items {
    match it {
      World(w) => if w.name == world_name { target = Some(w) } else { () }
      _ => items.push(it)
    }
  }
  let w = target.unwrap_or_else(() => {
    raise ResolveError("unknown world `" + world_name + "`")
  })
  let out_name = out_world_name.unwrap_or(world_name + "-importized")
  let out_world = importize_world(w, out_name)
  items.push(World(out_world))
  { name: res.root.name, version: res.root.version, items, nested: res.deps, }
}

///|
/// Importize the first world found in a decoded/parsed package.
///
/// This is primarily used for `--importize` with a component binary input.
pub fn importize_first_world_in_package(
  pkg : Package,
  out_world_name~ : String? = None,
) -> Package raise WitError {
  let mut target : World? = None
  let items : Array[TopItem] = []
  for it in pkg.items {
    match it {
      World(w) => if target is None { target = Some(w) } else { () }
      _ => items.push(it)
    }
  }
  let w = target.unwrap_or_else(() => {
    raise ResolveError("no world found in input")
  })
  let out_name = out_world_name.unwrap_or(w.name + "-importized")
  let out_world = importize_world(w, out_name)
  items.push(World(out_world))
  { name: pkg.name, version: pkg.version, items, nested: pkg.nested, }
}

///|
priv struct IfaceRef {
  pkg_key : String
  name : String
}

///|
fn iface_key(r : IfaceRef) -> String {
  r.pkg_key + "/" + r.name
}

///|
fn add_pkg_recursive_strict(
  pkgs : Map[String, Package],
  pkg : Package,
) -> Unit raise WitError {
  if pkg.name is None {
    raise ResolveError("dependency package missing `package ...;` declaration")
  }
  let key = package_key(pkg)
  match pkgs.get(key) {
    Some(_) => ()
    None => pkgs.set(key, pkg)
  }
  for n in pkg.nested {
    add_pkg_recursive_strict(pkgs, n)
  }
}

///|
fn package_key(pkg : Package) -> String raise WitError {
  match pkg.name {
    Some(n) =>
      match pkg.version {
        Some(v) => n + "@" + v
        None => n
      }
    None => raise ResolveError("package missing name")
  }
}

///|
fn topo_sort_packages(
  pkgs : Map[String, Package],
) -> Array[String] raise WitError {
  let keys : Array[String] = []
  for (k, _) in pkgs {
    keys.push(k)
  }
  keys.sort()
  let deps_map : Map[String, Array[String]] = Map([])
  for k in keys {
    let pkg = pkgs
      .get(k)
      .unwrap_or_else(() => {
        raise ResolveError("internal: missing package `" + k + "`")
      })
    deps_map.set(k, collect_package_deps(k, pkg))
  }
  topo_sort_graph(keys, deps_map, fn(k) {
    "cycle in package deps involving `" + k + "`"
  })
}

///|
fn collect_package_deps(pkg_key : String, pkg : Package) -> Array[String] {
  let set : Map[String, Bool] = Map([])
  for it in pkg.items {
    match it {
      Interface(i) =>
        for item in i.items {
          collect_pkg_deps_from_interface_item(pkg_key, item, set)
        }
      World(w) =>
        for item in w.items {
          collect_pkg_deps_from_world_item(pkg_key, item, set)
        }
      ToplevelUse(u) =>
        match split_use_path(u.path) {
          (Some(k), _, _) => if k != pkg_key { set.set(k, true) }
          _ => ()
        }
    }
  }
  let out : Array[String] = []
  for (k, _) in set {
    out.push(k)
  }
  out.sort()
  out
}

///|
fn collect_pkg_deps_from_interface_item(
  pkg_key : String,
  item : InterfaceItem,
  out : Map[String, Bool],
) -> Unit {
  if item is Use(u) && split_use_path(u.path) is (Some(k), _, _) && k != pkg_key {
    out.set(k, true)
  }
}

///|
fn collect_pkg_deps_from_world_item(
  pkg_key : String,
  item : WorldItem,
  out : Map[String, Bool],
) -> Unit {
  match item {
    Import(p) | Export(p) =>
      match split_use_path(p) {
        (Some(k), _, _) => if k != pkg_key { out.set(k, true) }
        _ => ()
      }
    Include(inc) =>
      match split_use_path(inc.path) {
        (Some(k), _, _) => if k != pkg_key { out.set(k, true) }
        _ => ()
      }
    Use(u) =>
      match split_use_path(u.path) {
        (Some(k), _, _) => if k != pkg_key { out.set(k, true) }
        _ => ()
      }
    ImportInlineInterface(_, iface) | ExportInlineInterface(_, iface) =>
      for ii in iface.items {
        collect_pkg_deps_from_interface_item(pkg_key, ii, out)
      }
    _ => ()
  }
}

///|
priv enum VisitState {
  Visiting
  Done
}

///|
fn topo_sort_graph(
  keys : Array[String],
  deps_map : Map[String, Array[String]],
  cycle_msg : (String) -> String,
  make_error~ : (String) -> WitError = msg => ResolveError(msg),
) -> Array[String] raise WitError {
  let state : Map[String, VisitState] = Map([])
  let out : Array[String] = []
  fn dfs(k : String) -> Unit raise WitError {
    match state.get(k) {
      Some(Done) => return
      Some(Visiting) => raise make_error(cycle_msg(k))
      None => ()
    }
    state.set(k, Visiting)
    let ds = deps_map.get(k).unwrap_or([])
    for dep in ds {
      if deps_map.contains(dep) {
        dfs(dep)
      }
    }
    state.set(k, Done)
    out.push(k)
  }

  for k in keys {
    dfs(k)
  }
  out
}

///|
fn resolve_one_package(
  pkg_key : String,
  pkg : Package,
  pkgs : Map[String, Package],
  iface_type_exports : Map[String, Map[String, TypeBinding]],
  iface_deps : Map[String, Array[IfaceRef]],
  resolved_worlds : Map[String, World],
) -> (Package, Array[(String, World)]) raise WitError {
  // Collect local interface/world definitions and check duplicates.
  let ifaces : Map[String, Interface] = Map([])
  let worlds : Map[String, World] = Map([])
  for it in pkg.items {
    match it {
      Interface(i) =>
        if ifaces.get(i.name) is Some(_) {
          raise ResolveError(
            "duplicate interface `" + i.name + "` in package `" + pkg_key + "`",
          )
        } else {
          ifaces.set(i.name, i)
        }
      World(w) =>
        if worlds.get(w.name) is Some(_) {
          raise ResolveError(
            "duplicate world `" + w.name + "` in package `" + pkg_key + "`",
          )
        } else {
          worlds.set(w.name, w)
        }
      ToplevelUse(_) => () // removed by desugaring
    }
  }

  // Topo-sort interfaces based on local `use` edges.
  let iface_names : Array[String] = []
  for (n, _) in ifaces {
    iface_names.push(n)
  }
  iface_names.sort()
  let iface_edges : Map[String, Array[String]] = Map([])
  let iface_direct_deps : Map[String, Array[IfaceRef]] = Map([])
  for n in iface_names {
    let iface = ifaces
      .get(n)
      .unwrap_or_else(() => raise ResolveError("internal: missing interface"))
    let local_edges : Array[String] = []
    let deps_arr : Array[IfaceRef] = []
    for item in iface.items {
      if item is Use(u) {
        let dep = use_path_to_iface_ref(pkg_key, u.path)
        deps_arr.push(dep)
        if dep.pkg_key == pkg_key {
          local_edges.push(dep.name)
        }
      }
    }
    local_edges.sort()
    iface_edges.set(n, local_edges)
    iface_direct_deps.set(n, deps_arr)
  }
  let iface_order = topo_sort_graph(iface_names, iface_edges, fn(k) {
    "cycle in interface `use` involving `" + k + "`"
  })

  // Resolve interfaces in topo order.
  let resolved_ifaces : Map[String, Interface] = Map([])
  for name in iface_order {
    let iface = ifaces
      .get(name)
      .unwrap_or_else(() => raise ResolveError("internal: missing interface"))
    let (type_exports, deps_arr) = resolve_interface_in_package(
      pkg_key, iface, pkgs, iface_type_exports,
    )
    iface_type_exports.set(iface_key({ pkg_key, name, }), type_exports)
    iface_deps.set(iface_key({ pkg_key, name, }), deps_arr)
    resolved_ifaces.set(name, iface)
  }

  // Topo-sort worlds based on local `include` edges.
  let world_names : Array[String] = []
  for (n, _) in worlds {
    world_names.push(n)
  }
  world_names.sort()
  let world_edges : Map[String, Array[String]] = Map([])
  for n in world_names {
    let w = worlds
      .get(n)
      .unwrap_or_else(() => raise ResolveError("internal: missing world"))
    let edges : Array[String] = []
    for wi in w.items {
      if wi is Include(inc) && split_use_path(inc.path) is (None, wn, _) {
        edges.push(wn)
      }
    }
    edges.sort()
    world_edges.set(n, edges)
  }
  let world_order = topo_sort_graph(world_names, world_edges, fn(k) {
    "cycle in world `include` involving `" + k + "`"
  })

  // Resolve worlds in topo order so local `include` targets are already resolved.
  let local_resolved_worlds : Map[String, World] = Map([])
  let worlds_out : Array[(String, World)] = []
  for wn in world_order {
    let w = worlds
      .get(wn)
      .unwrap_or_else(() => raise ResolveError("internal: missing world"))
    let rw = resolve_world_in_package(
      pkg_key, w, pkgs, worlds, iface_type_exports, iface_deps, resolved_worlds,
      local_resolved_worlds,
    )
    local_resolved_worlds.set(wn, rw)
    worlds_out.push((pkg_key + "/" + wn, rw))
  }
  let out_items : Array[TopItem] = []
  for n in iface_order {
    out_items.push(
      Interface(
        resolved_ifaces
        .get(n)
        .unwrap_or_else(() => {
          raise ResolveError("internal: missing resolved interface")
        }),
      ),
    )
  }
  for n in world_order {
    out_items.push(
      World(
        local_resolved_worlds
        .get(n)
        .unwrap_or_else(() => {
          raise ResolveError("internal: missing resolved world")
        }),
      ),
    )
  }
  let out_pkg : Package = {
    name: pkg.name,
    version: pkg.version,
    items: out_items,
    nested: [],
  }
  (out_pkg, worlds_out)
}

///|
priv enum TypeContents {
  Plain
  Character
  ContainsHandle
  ContainsBorrow
}

///|
priv enum TypeBinding {
  Alias(TypeExpr)
  Members(Array[TypeExpr])
  Resolving
  Resolved(TypeContents)
}

///|
priv struct TypeNamespace {
  names : Map[String, Bool]
  types : Map[String, TypeBinding]
  context : String
}

///|
fn TypeNamespace::TypeNamespace(context : String) -> TypeNamespace {
  { names: Map([]), types: Map([]), context, }
}

///|
fn TypeNamespace::add_name(
  self : TypeNamespace,
  name : String,
  binding? : TypeBinding,
) -> Unit raise WitError {
  if self.names.get(name) is Some(_) {
    raise ResolveError("duplicate name `" + name + "` in " + self.context)
  }
  self.names.set(name, true)
  if binding is Some(ty) {
    self.types.set(name, ty)
  }
}

///|
fn TypeNamespace::define_items(
  self : TypeNamespace,
  items : Array[InterfaceItem],
) -> Unit raise WitError {
  for item in items {
    match item {
      Func(f) => self.add_name(f.name)
      TypeAlias(t) => self.add_name(t.name, binding=Alias(t.ty))
      Record(r) =>
        self.add_name(r.name, binding=Members(r.fields.map(f => f.1)))
      Resource(r) => self.add_name(r.name, binding=Resolved(ContainsHandle))
      Variant(v) =>
        self.add_name(
          v.name,
          binding=Members(v.cases.filter_map(c => c.payload)),
        )
      Flags(f) => self.add_name(f.name, binding=Resolved(Plain))
      Enum(e) => self.add_name(e.name, binding=Resolved(Plain))
      Use(_) => ()
    }
  }
}

///|
fn TypeNamespace::import_use(
  self : TypeNamespace,
  use_ : UseItem,
  pkg_key : String,
  pkgs : Map[String, Package],
  iface_type_exports : Map[String, Map[String, TypeBinding]],
) -> IfaceRef raise WitError {
  let target = use_path_to_iface_ref(pkg_key, use_.path)
  let exports = get_iface_type_exports(target, pkgs, iface_type_exports)
  for (name, renamed) in use_.names {
    guard exports.get(name) is Some(binding) else {
      raise ResolveError("unknown name `" + name + "` in use " + use_.path.raw)
    }
    self.add_name(renamed.unwrap_or(name), binding~)
  }
  target
}

///|
fn TypeNamespace::validate_items(
  self : TypeNamespace,
  items : Array[InterfaceItem],
) -> Unit raise WitError {
  for (name, _) in self.types {
    self.resolve_named_type(name) |> ignore
  }
  for item in items {
    match item {
      Resource(r) =>
        for method_ in r.methods {
          self.validate_func_sig(method_)
        }
      Func(f) => self.validate_func_sig(f)
      _ => ()
    }
  }
}

///|
fn WorldItem::interface_declaration(self : WorldItem) -> InterfaceItem? {
  match self {
    TypeAlias(t) => Some(TypeAlias(t))
    Record(r) => Some(Record(r))
    Resource(r) => Some(Resource(r))
    Variant(v) => Some(Variant(v))
    Flags(f) => Some(Flags(f))
    Enum(e) => Some(Enum(e))
    Use(u) => Some(Use(u))
    _ => None
  }
}

///|
fn resolve_interface_in_package(
  pkg_key : String,
  iface : Interface,
  pkgs : Map[String, Package],
  iface_type_exports : Map[String, Map[String, TypeBinding]],
) -> (Map[String, TypeBinding], Array[IfaceRef]) raise WitError {
  let scope = TypeNamespace("interface `" + iface.name + "`")
  scope.define_items(iface.items)
  let dependencies : Array[IfaceRef] = []
  for item in iface.items {
    if item is Use(use_) {
      dependencies.push(
        scope.import_use(use_, pkg_key, pkgs, iface_type_exports),
      )
    }
  }
  scope.validate_items(iface.items)
  (scope.types, dependencies)
}

///|
fn get_iface_type_exports(
  target : IfaceRef,
  pkgs : Map[String, Package],
  iface_type_exports : Map[String, Map[String, TypeBinding]],
) -> Map[String, TypeBinding] raise WitError {
  // Validate that the target interface exists and is resolved.
  let pkg = pkgs
    .get(target.pkg_key)
    .unwrap_or_else(() => {
      raise ResolveError("unknown package `" + target.pkg_key + "`")
    })
  // Only resolved interfaces are inserted into this table.
  if iface_type_exports.get(iface_key(target)) is Some(exports) {
    return exports
  }
  let mut found = false
  for it in pkg.items {
    if it is Interface(i) && i.name == target.name {
      found = true
    }
  }
  if !found {
    raise ResolveError(
      "unknown interface `" +
      target.name +
      "` in package `" +
      target.pkg_key +
      "`",
    )
  }
  raise ResolveError(
    "internal: interface `" + target.name + "` not resolved yet",
  )
}

///|
fn use_path_to_iface_ref(cur_pkg_key : String, path : UsePath) -> IfaceRef {
  match split_use_path(path) {
    (None, name, _) => { pkg_key: cur_pkg_key, name, }
    (Some(k), name, _) => { pkg_key: k, name, }
  }
}

///|
fn TypeNamespace::validate_func_sig(
  self : TypeNamespace,
  f : FuncDecl,
) -> Unit raise WitError {
  for p in f.params {
    self.type_contents(p.1) |> ignore
  }
  for r in f.results {
    if self.type_contents(r.1) is ContainsBorrow {
      raise ResolveError("function result cannot contain a borrow")
    }
  }
}

///|
/// Resolve forward references once. The result travels with the type across `use` aliases.
fn TypeNamespace::resolve_named_type(
  self : TypeNamespace,
  name : String,
) -> TypeContents raise WitError {
  let contents = match self.types.get(name) {
    None => raise ResolveError("unknown type `" + name + "`")
    Some(Resolving) =>
      raise ResolveError(
        "recursive type definition involving `" + name + "` in " + self.context,
      )
    Some(Resolved(contents)) => return contents
    Some(Alias(ty)) => {
      self.types.set(name, Resolving)
      self.type_contents(ty)
    }
    Some(Members(members)) => {
      self.types.set(name, Resolving)
      self.aggregate_contents(members.iter())
    }
  }
  self.types.set(name, Resolved(contents))
  contents
}

///|
fn TypeNamespace::type_contents(
  self : TypeNamespace,
  t : TypeExpr,
) -> TypeContents raise WitError {
  match t {
    Id("char") => Character
    Id("error-context") => ContainsHandle
    Id(n) =>
      if is_builtin_type(n) {
        Plain
      } else {
        self.resolve_named_type(unescape_type_name(n))
      }
    Apply("map", args) => {
      guard args is [key, value] else {
        raise ResolveError("map<K, V> requires key and value types")
      }
      guard key is Id(n) && is_map_key_type(n) else {
        raise ResolveError(
          "a WIT map key must be an integer, bool, char, or string",
        )
      }
      if self.type_contents(value) is (ContainsHandle | ContainsBorrow) {
        raise ResolveError(
          "a WIT map value cannot contain a handle, future, stream, or error-context",
        )
      }
      Plain
    }
    Apply("future" | "stream" as name, args) => {
      for arg in args {
        match self.type_contents(arg) {
          ContainsBorrow =>
            raise ResolveError(name + " payload cannot contain a borrow")
          Character if name == "stream" =>
            raise ResolveError("stream<char> is not valid")
          _ => ()
        }
      }
      ContainsHandle
    }
    Apply("own" | "borrow" as name, args) => {
      self.aggregate_contents(args.iter()) |> ignore
      if name == "borrow" {
        ContainsBorrow
      } else {
        ContainsHandle
      }
    }
    Apply("tuple" | "list" | "option" | "result", args) =>
      self.aggregate_contents(args.iter())
    Apply(name, _) =>
      raise ResolveError("unknown type constructor `" + name + "`")
    Record(fields) => self.aggregate_contents(fields.iter().map(f => f.1))
  }
}

///|
fn TypeNamespace::aggregate_contents(
  self : TypeNamespace,
  types : Iter[TypeExpr],
) -> TypeContents raise WitError {
  // Validate every child. A composite containing char is not itself char.
  let mut contents : TypeContents = Plain
  for ty in types {
    match self.type_contents(ty) {
      ContainsBorrow => contents = ContainsBorrow
      ContainsHandle if contents is Plain => contents = ContainsHandle
      _ => ()
    }
  }
  contents
}

///|
fn is_builtin_type(n : String) -> Bool {
  n == "_" || @component.PrimValType::from_name(n) is Some(_)
}

///|
fn is_map_key_type(n : String) -> Bool {
  n == "u8" ||
  n == "u16" ||
  n == "u32" ||
  n == "u64" ||
  n == "s8" ||
  n == "s16" ||
  n == "s32" ||
  n == "s64" ||
  n == "char" ||
  n == "bool" ||
  n == "string"
}
