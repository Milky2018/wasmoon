///|
/// WebAssembly Component Model validator (partial).
///
/// This currently focuses on:
/// - basic typeidx bounds checks for parsed component types/imports/exports/canon
/// - basic index-space bounds checks for export/alias/instance references
///
/// It is intentionally incomplete; as runtime/linker work lands we can grow this
/// into a full spec-compliant validator.

///|
#derive(Debug, Eq)
pub(all) suberror ComponentValidationError {
  InvalidTypeIndex(Int32)
  TypeIndexNotFuncType(Int32)
  TypeIndexNotComponentType(Int32)
  TypeIndexNotInstanceType(Int32)
  TypeIndexNotDefinedType(Int32)
  TypeIndexNotResourceType(Int32)
  InvalidFuncIndex(Int32)
  InvalidValueIndex(Int32)
  InvalidComponentIndex(Int32)
  InvalidInstanceIndex(Int32)
  InvalidCoreFuncIndex(Int32)
  InvalidCoreModuleIndex(Int32)
  InvalidCoreInstanceIndex(Int32)
  InvalidCoreTypeIndex(Int32)
  CoreTypeIndexNotModuleType(Int32)
  InvalidCoreTableIndex(Int32)
  InvalidCoreMemoryIndex(Int32)
  InvalidCoreGlobalIndex(Int32)
  InvalidCoreTagIndex(Int32)
  DuplicateCanonOption(String)
  MissingCanonOption(String)
  CanonExpectedFuncType(Int32)
  CanonAsyncTypeMismatch(Int32)
  CanonMemoryNot32Bit(Int32)
  CanonCoreFuncTypeMismatch(String)
  CanonOptionNotAllowed(String)
  UnsupportedCoreSort(Int32)
  UnsupportedComponentImport
  UnsupportedComponentExport
  ExportedImportedFunc(Int32)
  InvalidKebabName(String)
  DuplicateImportName(String)
  DuplicateExportName(String)
  FuncParamNameConflict(String, String)
  DuplicateInstantiationArg(String)
  MissingInstanceExport(Int32, String)
  MissingCoreInstanceExport(Int32, String)
  MissingComponentImport(String)
  ComponentImportTypeMismatch(String)
  MissingExpectedExport(String)
  AscribedExportTypeIncompatible
  AliasTargetMismatch(String)
  SectionParseError(Int32, String)
  UnsupportedSection(Int32, String)
  MalformedSection(Int32, String)
  CoreModuleParseError(String)
  CoreModuleError(String)
}

///|
fn section_decode_error(
  section : Int32,
  error : @component.ComponentParseError,
  context~ : String = "",
) -> ComponentValidationError {
  let message = context + error.to_string()
  if error.is_unsupported() {
    UnsupportedSection(section, message)
  } else {
    MalformedSection(section, message)
  }
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for ComponentValidationError with fn output(self, logger) {
  // Keep the existing CLI detail text when exposing a more precise error kind.
  let diagnostic = match self {
    UnsupportedSection(section, message) => SectionParseError(section, message)
    CoreModuleParseError(message) => CoreModuleError(message)
    other => other
  }
  logger.write_string(@types.compact_show_repr(Repr(diagnostic).to_string()))
}

///|
/// Validation knobs for component-model validation.
///
/// This validator currently mixes:
/// - generic component-model structural validation, and
/// - wasm-tools' WIT-encoding-specific name rules (kebab-case / package names).
///
/// Some upstream suites (e.g. wasmtime) use non-kebab import names like "I1".
/// Keep this configurable so we can validate both suites.
pub struct ComponentValidationConfig {
  wit_names : Bool
  component_implements : Bool
}

///|
pub fn ComponentValidationConfig::ComponentValidationConfig(
  wit_names : Bool,
  component_implements~ : Bool = true,
) -> ComponentValidationConfig {
  { wit_names, component_implements, }
}

///|
pub fn ComponentValidationConfig::default() -> ComponentValidationConfig {
  ComponentValidationConfig(true)
}

///|
/// Evidence that a component completed structural validation successfully.
///
/// The constructor is package-private. Runtime instantiation boundaries accept
/// this type instead of a raw component so validation failure cannot be
/// swallowed before execution.
struct ValidatedComponent {
  component_bytes : Bytes
}

///|
/// Return the immutable binary snapshot covered by this validation evidence.
///
/// `Bytes` has no mutation interface, so returning the stored value cannot
/// invalidate the evidence or affect later instantiations.
pub fn ValidatedComponent::component_bytes(self : ValidatedComponent) -> Bytes {
  self.component_bytes
}

///|
priv struct Counts {
  mut func : Int32
  mut value : Int32
  mut component : Int32
  mut instance : Int32
  mut core_func : Int32
  mut core_module : Int32
  mut core_instance : Int32
  mut core_type : Int32
  mut core_table : Int32
  mut core_memory : Int32
  mut core_global : Int32
  mut core_tag : Int32
}

///|
priv enum CoreExternType {
  Func(@types.FuncType)
  Table(@types.TableType)
  Memory(@types.MemoryType)
  Global(@types.GlobalType)
  Tag(@types.FuncType)
}

///|
/// Core module type import signature extracted from the component core-type section.
priv struct CoreModuleTypeImport {
  mod_name : String
  name : String
  ty : CoreExternType
}

///|
priv struct InstanceSig {
  exports : Map[String, @component.Sort]
  nested : Map[String, InstanceSig]
}

///|
#derive(Eq)
priv struct ParamShape {
  name : String
  ty : TypeSig
}

///|
#derive(Eq)
priv struct FuncSigShape {
  params : Array[ParamShape]
  result : TypeSig?
}

///|
priv enum ExportedTypeInfo {
  Existing(Int32)
  Resource(Int32)
  Opaque
}

///|
/// Structural signature for type imports (used to validate instantiation args).
#derive(Debug, Eq)
priv enum TypeSig {
  Prim(@component.PrimValType)
  Tuple(Array[TypeSig])
  Record(Array[TypeFieldSig])
  Variant(Array[TypeCaseSig])
  Option(TypeSig)
  Result(TypeSig?, TypeSig?)
  List(TypeSig)
  Flags(Array[String])
  Enum(Array[String])
  Resource(Int32)
  Own(Int32)
  Borrow(Int32)
  Other
}

///|
#derive(Debug, Eq)
priv struct TypeFieldSig {
  name : String
  ty : TypeSig
}

///|
#derive(Debug, Eq)
priv struct TypeCaseSig {
  name : String
  ty : TypeSig?
}

///|
fn typeidx_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  known_sigs~ : Map[Int32, TypeSig] = Map([]),
) -> Int32? {
  for i in 0..<type_table.length() {
    if type_sig_of_typeidx(i, type_table, resource_ids, known_sigs~) == sig {
      return Some(i)
    }
  }
  None
}

///|
fn typeidx_of_typesig_prefer_named(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> Int32? {
  if preferred_named_types is Some(named_types) {
    for (idx, _marker) in named_types.iter() {
      if idx >= 0 &&
        idx < type_table.length() &&
        type_sig_of_typeidx(idx, type_table, resource_ids) == sig {
        return Some(idx)
      }
    }
  }
  typeidx_of_typesig(sig, type_table, resource_ids)
}

///|
fn valtype_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.ValType? {
  match sig {
    Prim(p) => Some(Prim(p))
    _ =>
      match
        typeidx_of_typesig_prefer_named(
          sig, type_table, resource_ids, preferred_named_types,
        ) {
        Some(idx) => Some(TypeIdx(idx))
        None => None
      }
  }
}

///|
fn typedef_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.TypeDef? {
  match sig {
    Prim(p) => Some(DefValType(p))
    Tuple(ts) => {
      let out : Array[@component.ValType] = []
      for t in ts {
        match
          valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
          Some(v) => out.push(v)
          None => return None
        }
      }
      Some(Tuple(out))
    }
    Record(fields) => {
      let out : Array[@component.RecordField] = []
      for f in fields {
        match
          valtype_of_typesig(
            f.ty,
            type_table,
            resource_ids,
            preferred_named_types,
          ) {
          Some(v) => out.push({ label: f.name, ty: v, })
          None => return None
        }
      }
      Some(Record(out))
    }
    Variant(cases) => {
      let out : Array[@component.VariantCase] = []
      for c in cases {
        let ty = match c.ty {
          None => None
          Some(t) =>
            match
              valtype_of_typesig(
                t, type_table, resource_ids, preferred_named_types,
              ) {
              Some(v) => Some(v)
              None => return None
            }
        }
        out.push({ label: c.name, ty, refines: None, })
      }
      Some(Variant(out))
    }
    Option(t) =>
      match
        valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
        Some(v) => Some(Option(v))
        None => None
      }
    Result(ok, err) => {
      let ok_v = match ok {
        None => None
        Some(t) =>
          match
            valtype_of_typesig(
              t, type_table, resource_ids, preferred_named_types,
            ) {
            Some(v) => Some(v)
            None => return None
          }
      }
      let err_v = match err {
        None => None
        Some(t) =>
          match
            valtype_of_typesig(
              t, type_table, resource_ids, preferred_named_types,
            ) {
            Some(v) => Some(v)
            None => return None
          }
      }
      Some(Result(ok_v, err_v))
    }
    List(t) =>
      match
        valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
        Some(v) => Some(List(v))
        None => None
      }
    Flags(labels) => Some(Flags(labels))
    Enum(labels) => Some(Enum(labels))
    Own(rid) =>
      match
        typeidx_of_typesig_prefer_named(
          Resource(rid),
          type_table,
          resource_ids,
          preferred_named_types,
        ) {
        Some(idx) => Some(Own(idx))
        None => None
      }
    Borrow(rid) =>
      match
        typeidx_of_typesig_prefer_named(
          Resource(rid),
          type_table,
          resource_ids,
          preferred_named_types,
        ) {
        Some(idx) => Some(Borrow(idx))
        None => None
      }
    _ => None
  }
}

///|
fn typesig_contains(sig : TypeSig, hay : Array[TypeSig]) -> Bool {
  hay.contains(sig)
}

///|
fn typesig_valid_in_interface(sig : TypeSig, named : Array[TypeSig]) -> Bool {
  match sig {
    Prim(_) | Other => true
    Resource(_) | Flags(_) | Enum(_) => typesig_contains(sig, named)
    Own(rid) | Borrow(rid) => typesig_contains(Resource(rid), named)
    Record(fields) =>
      if !typesig_contains(sig, named) {
        false
      } else {
        fields.all(f => typesig_valid_in_interface(f.ty, named))
      }
    Variant(cases) =>
      if !typesig_contains(sig, named) {
        false
      } else {
        for c in cases {
          match c.ty {
            None => ()
            Some(t) => if !typesig_valid_in_interface(t, named) { return false }
          }
        }
        true
      }
    Tuple(ts) => ts.all(t => typesig_valid_in_interface(t, named))
    Option(t) => typesig_valid_in_interface(t, named)
    Result(ok, err) => {
      match ok {
        None => ()
        Some(t) => if !typesig_valid_in_interface(t, named) { return false }
      }
      match err {
        None => ()
        Some(t) => if !typesig_valid_in_interface(t, named) { return false }
      }
      true
    }
    List(t) => typesig_valid_in_interface(t, named)
  }
}

///|
fn funcsig_valid_in_interface(
  sig : FuncSigShape,
  named : Array[TypeSig],
) -> Bool {
  for p in sig.params {
    if !typesig_valid_in_interface(p.ty, named) {
      return false
    }
  }
  match sig.result {
    None => true
    Some(r) => typesig_valid_in_interface(r, named)
  }
}

///|
fn InstanceSig::InstanceSig() -> InstanceSig {
  { exports: Map([]), nested: Map([]), }
}

///|
/// Convert a core index-space (including imports) into a type for validation.
/// Returns None when the index is out of bounds or for kinds we don't model yet.
fn core_func_type_of_idx(
  m : @types.Module,
  func_idx : Int32,
) -> @types.FuncType? {
  // The module here has not been validated -- this is what decides whether
  // it will be -- so a type index naming a struct is an answer of `None`,
  // not a crash (ISS-396). The `None` return was already the way to say
  // "cannot model this"; a wrong-kind index is one more of those.
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Func(tyidx) {
      if imported == func_idx {
        return m.func_type_at(tyidx)
      }
      imported += 1
    }
  }
  let local_idx = func_idx - imported
  if local_idx < 0 || local_idx >= m.funcs.length() {
    return None
  }
  let tyidx = m.funcs[local_idx]
  m.func_type_at(tyidx)
}

///|
fn core_table_type_of_idx(
  m : @types.Module,
  table_idx : Int32,
) -> @types.TableType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Table(tt) {
      if imported == table_idx {
        return Some(tt)
      }
      imported += 1
    }
  }
  let local_idx = table_idx - imported
  if local_idx < 0 || local_idx >= m.tables.length() {
    return None
  }
  Some(m.tables[local_idx].type_)
}

///|
fn core_memory_type_of_idx(
  m : @types.Module,
  mem_idx : Int32,
) -> @types.MemoryType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Memory(mt) {
      if imported == mem_idx {
        return Some(mt)
      }
      imported += 1
    }
  }
  let local_idx = mem_idx - imported
  if local_idx < 0 || local_idx >= m.memories.length() {
    return None
  }
  Some(m.memories[local_idx])
}

///|
fn core_global_type_of_idx(
  m : @types.Module,
  global_idx : Int32,
) -> @types.GlobalType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Global(gt) {
      if imported == global_idx {
        return Some(gt)
      }
      imported += 1
    }
  }
  let local_idx = global_idx - imported
  if local_idx < 0 || local_idx >= m.globals.length() {
    return None
  }
  Some(m.globals[local_idx].type_)
}

///|
fn core_tag_type_of_idx(m : @types.Module, tag_idx : Int32) -> @types.FuncType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Tag(type_idx) {
      if imported == tag_idx {
        return m.func_type_at(type_idx)
      }
      imported += 1
    }
  }
  let local_idx = tag_idx - imported
  if local_idx < 0 || local_idx >= m.tags.length() {
    return None
  }
  m.func_type_at(m.tags[local_idx].type_idx)
}

///|
fn core_export_type_of_module(
  m : @types.Module,
  ex : @types.Export,
) -> CoreExternType? {
  match ex.desc {
    Func(func_idx) =>
      match core_func_type_of_idx(m, func_idx) {
        Some(ft) => Some(Func(ft))
        None => None
      }
    Table(table_idx) =>
      core_table_type_of_idx(m, table_idx).map(fn(tt) { Table(tt) })
    Memory(mem_idx) =>
      core_memory_type_of_idx(m, mem_idx).map(fn(mt) { Memory(mt) })
    Global(global_idx) =>
      core_global_type_of_idx(m, global_idx).map(fn(gt) { Global(gt) })
    Tag(tag_idx) => core_tag_type_of_idx(m, tag_idx).map(ft => Tag(ft))
  }
}

///|
fn core_import_type_of_module(
  m : @types.Module,
  desc : @types.ImportDesc,
) -> CoreExternType? {
  match desc {
    Func(tyidx) =>
      match m.func_type_at(tyidx) {
        Some(ft) => Some(Func(ft))
        None => None
      }
    Table(tt) => Some(Table(tt))
    Memory(mt) => Some(Memory(mt))
    Global(gt) => Some(Global(gt))
    Tag(type_idx) => m.func_type_at(type_idx).map(ft => Tag(ft))
  }
}

///|
fn limits_import_compatible(
  expected : @types.Limits,
  provided : @types.Limits,
) -> Bool {
  if provided.min < expected.min {
    return false
  }
  match expected.max {
    None => true
    Some(emax) =>
      match provided.max {
        Some(pmax) => pmax <= emax
        None => false
      }
  }
}

///|
fn core_import_compatible(
  expected : CoreExternType,
  provided : CoreExternType,
) -> Bool {
  match (expected, provided) {
    (Func(a), Func(b)) | (Tag(a), Tag(b)) => a == b
    (Global(a), Global(b)) => a == b
    (Table(a), Table(b)) =>
      a.elem_type == b.elem_type &&
      a.is_table64 == b.is_table64 &&
      limits_import_compatible(a.limits, b.limits)
    (Memory(a), Memory(b)) =>
      a.is_memory64 == b.is_memory64 &&
      a.is_shared == b.is_shared &&
      a.page_size_log2 == b.page_size_log2 &&
      limits_import_compatible(a.limits, b.limits)
    _ => false
  }
}

///|
fn core_kind_of_extern_type(ty : CoreExternType) -> Int32 {
  match ty {
    Func(_) => 0x00
    Table(_) => 0x01
    Memory(_) => 0x02
    Global(_) => 0x03
    Tag(_) => 0x04
  }
}

///|
/// Core module import signature keyed by "<module>::<name>".
fn core_module_import_sig_of_module(
  m : @types.Module,
) -> Map[String, CoreExternType] {
  let out : Map[String, CoreExternType] = Map([])
  for imp in m.imports {
    if core_import_type_of_module(m, imp.desc) is Some(ty) {
      out.set("\{imp.mod_name}::\{imp.name}", ty)
    }
  }
  out
}

///|
fn core_module_import_sig_of_type(
  sig : Array[CoreModuleTypeImport],
) -> Map[String, CoreExternType] {
  let out : Map[String, CoreExternType] = Map([])
  for imp in sig {
    out.set("\{imp.mod_name}::\{imp.name}", imp.ty)
  }
  out
}

///|
fn CoreModuleIndexEntry::import_signature(
  self : CoreModuleIndexEntry,
) -> Map[String, CoreExternType]? {
  match self.definition {
    Some(module_) => Some(core_module_import_sig_of_module(module_))
    None => self.import_types.map(core_module_import_sig_of_type)
  }
}

///|
fn check_core_module_provider(
  module_name : String,
  field : String,
  expected : CoreExternType?,
  providers : Map[String, Int32],
  core_instances : Array[CoreInstanceIndexEntry],
) -> Unit raise ComponentValidationError {
  guard providers.get(module_name) is Some(index) else {
    raise CoreModuleError(
      "module import `\{module_name}::\{field}` not defined",
    )
  }
  guard core_instances.get(index) is Some(provider) else {
    raise InvalidCoreInstanceIndex(index)
  }
  guard expected is Some(expected) else { return }
  if provider.export_kinds is Some(kinds) {
    guard kinds.get(field) is Some(kind) else {
      raise CoreModuleError(
        "module import `\{module_name}::\{field}` not defined",
      )
    }
    if kind != core_kind_of_extern_type(expected) {
      raise CoreModuleError(
        "module import `\{module_name}::\{field}` has the wrong type",
      )
    }
  }
  if provider.export_types is Some(types) &&
    types.get(field) is Some(actual) &&
    !core_import_compatible(expected, actual) {
    raise CoreModuleError(
      "module import `\{module_name}::\{field}` has the wrong type",
    )
  }
}

///|
/// For core module types, imports are contravariant: a provided module may
/// require fewer (or more general) imports than the type describes.
fn check_core_module_import_subtype(
  actual : Map[String, CoreExternType]?,
  expected : Map[String, CoreExternType],
) -> Unit raise ComponentValidationError {
  if actual is Some(map) {
    for (key, actual_ty) in map.iter() {
      match expected.get(key) {
        None => raise ComponentImportTypeMismatch("import \{key}")
        Some(expected_ty) =>
          if !core_import_compatible(actual_ty, expected_ty) {
            raise ComponentImportTypeMismatch("import \{key}")
          }
      }
    }
  }
}

///|
fn Counts::Counts() -> Counts {
  {
    func: 0,
    value: 0,
    component: 0,
    instance: 0,
    core_func: 0,
    core_module: 0,
    core_instance: 0,
    core_type: 0,
    core_table: 0,
    core_memory: 0,
    core_global: 0,
    core_tag: 0,
  }
}

///|
const LOWER_KEBAB = reb"[a-z][a-z0-9]*(-[a-z0-9]+)*"

///|
/// Each segment uses a single letter case. Only the first must start with a letter.
const KEBAB = reb"([a-z][a-z0-9]*|[A-Z][A-Z0-9]*)(-([a-z0-9]+|[A-Z0-9]+))*"

///|
const CANON_VERSION = reb"[1-9][0-9]*|0\.[1-9][0-9]*|0\.0\.(0|[1-9][0-9]*)"

///|
const SEMVER = reb"[0-9]+\.[0-9]+\.[0-9]+(-[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?(\+[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?"

///|
const DIGEST = reb"sha(256|384|512)-[a-zA-Z0-9+/?]+={0,2}"

///|
fn is_kebab_case(name : Bytes) -> Bool {
  name =~ (reb"^" + KEBAB + reb"$")
}

///|
fn is_package_name(name : Bytes) -> Bool {
  lexmatch name with longest {
    (reb"^" + LOWER_KEBAB + reb":" + LOWER_KEBAB + reb"/" + KEBAB, after=tail) =>
      tail.is_empty() || tail =~ (reb"^@" + (SEMVER | CANON_VERSION) + reb"$")
    _ => false
  }
}

///|
fn is_bracket_resource_name(name : Bytes) -> Bool {
  name =~ (reb"^\[constructor\]" + KEBAB + reb"$") ||
  name =~ (reb"^\[(method|static)\]" + KEBAB + reb"\." + KEBAB + reb"$")
}

///|
fn is_dependency_range(range : BytesView) -> Bool {
  for rest = range, saw_constraint = false, saw_upper = false {
    lexmatch rest with longest {
      (reb"^ +", after=tail) => continue tail, saw_constraint, saw_upper
      (reb"^>=" + SEMVER + reb"( +|$)", after=tail) =>
        if saw_upper {
          return false
        } else {
          continue tail, true, false
        }
      (reb"^<" + SEMVER + reb"( +|$)", after=tail) => continue tail, true, true
      reb"^$" => return saw_constraint
      _ => return false
    }
  }
}

///|
fn is_unlocked_dep_name(name : Bytes) -> Bool {
  lexmatch name with longest {
    (reb"^unlocked-dep=<" + LOWER_KEBAB + reb":" + LOWER_KEBAB, after=tail) =>
      match tail {
        b">" | b"@*>" => true
        _ =>
          tail.strip_prefix(b"@{") is Some(body) &&
          body.strip_suffix(b"}>") is Some(range) &&
          is_dependency_range(range)
      }
    _ => false
  }
}

///|
fn is_integrity_name(name : BytesView) -> Bool {
  guard name.strip_prefix(b"integrity=<") is Some(body) &&
    body.strip_suffix(b">") is Some(value) else {
    return false
  }
  for rest = value, saw_digest = false {
    lexmatch rest with longest {
      (reb"^ +", after=tail) => continue tail, saw_digest
      (reb"^" + DIGEST + reb"( +|$)", after=tail) => continue tail, true
      reb"^$" => return saw_digest
      _ => return false
    }
  }
}

///|
fn has_optional_integrity(suffix : BytesView) -> Bool {
  suffix.is_empty() ||
  (suffix.strip_prefix(b",") is Some(name) && is_integrity_name(name))
}

///|
fn is_url_name(name : Bytes) -> Bool {
  lexmatch name {
    (reb"^url=<[^<>]*>", after=suffix) => has_optional_integrity(suffix)
    _ => false
  }
}

///|
fn is_locked_dep_name(name : Bytes) -> Bool {
  lexmatch name {
    (reb"^locked-dep=<" + LOWER_KEBAB + reb":" + LOWER_KEBAB, after=tail) =>
      lexmatch tail {
        (reb"^>", after=suffix) => has_optional_integrity(suffix)
        (reb"^@" + SEMVER + reb">", after=suffix) =>
          has_optional_integrity(suffix)
        _ => false
      }
    _ => false
  }
}

///|
fn validate_name_bytes(name : Bytes) -> Unit raise ComponentValidationError {
  if !is_kebab_case(name) &&
    !is_package_name(name) &&
    !is_bracket_resource_name(name) {
    raise InvalidKebabName(name.to_string())
  }
}

///|
fn validate_import_name_bytes(
  name : Bytes,
) -> Unit raise ComponentValidationError {
  // Component imports allow WIT dependency specifiers like `locked-dep=...`,
  // `unlocked-dep=...`, `url=...`, and `integrity=...`.
  if !is_kebab_case(name) &&
    !is_package_name(name) &&
    !is_bracket_resource_name(name) &&
    !is_unlocked_dep_name(name) &&
    !is_locked_dep_name(name) &&
    !is_url_name(name) &&
    !is_integrity_name(name) {
    raise InvalidKebabName(name.to_string())
  }
}

///|
priv struct CoreTypeReader {
  data : Bytes
  mut pos : Int32
}

///|
fn CoreTypeReader::CoreTypeReader(data : Bytes) -> CoreTypeReader {
  { data, pos: 0, }
}

///|
fn CoreTypeReader::is_eof(self : CoreTypeReader) -> Bool {
  self.pos >= self.data.length()
}

///|
fn CoreTypeReader::read_u8(
  self : CoreTypeReader,
) -> Int32 raise ComponentValidationError {
  if self.pos >= self.data.length() {
    raise SectionParseError(3, "unexpected end of core type payload")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn CoreTypeReader::read_leb_u32(
  self : CoreTypeReader,
) -> Int32 raise ComponentValidationError {
  @binary.read_u32(self, CoreTypeReader::read_u8, () => {
    SectionParseError(3, "leb128 too large")
  })
}

///|
fn CoreTypeReader::read_bytes(
  self : CoreTypeReader,
  n : Int32,
) -> Bytes raise ComponentValidationError {
  let start = self.pos
  if n < 0 || n > self.data.length() - start {
    raise SectionParseError(3, "unexpected end of core type payload")
  }
  self.pos += n
  self.data[start:self.pos].to_owned()
}

///|
fn ascii_bytes_to_string(bytes : Bytes) -> String? {
  let buf = StringBuilder::StringBuilder()
  for b in bytes {
    let n = b.to_int()
    if n >= 0x80 {
      return None
    }
    buf.write_char(n.unsafe_to_char())
  }
  Some(buf.to_string())
}

///|
fn CoreTypeReader::read_name(
  self : CoreTypeReader,
) -> String raise ComponentValidationError {
  let len = self.read_leb_u32()
  @utf8.decode(self.read_bytes(len), ignore_bom=false) catch {
    _ => raise SectionParseError(3, "invalid UTF-8")
  }
}

///|
fn CoreTypeReader::read_func_type_header(
  self : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  let form = self.read_u8()
  if form == 0x60 {
    return
  }
  // Inside a module type, 0x50 starts a non-final subtype, not a module type.
  if form is (0x50 | 0x4f) {
    let supers = self.read_leb_u32()
    for _ in 0..<supers {
      self.read_leb_u32() |> ignore
    }
    match self.read_u8() {
      0x60 if supers == 0 => return
      0x60 | 0x5f | 0x5e | 0x5d | 0x65 | 0x4c | 0x4d =>
        raise UnsupportedSection(3, "unsupported core subtype")
      tag =>
        raise MalformedSection(
          3,
          "invalid leading byte for core composite type: \{tag}",
        )
    }
  }
  raise UnsupportedSection(3, "unsupported core functype form: \{form}")
}

///|
fn CoreTypeReader::skip_func_type(
  self : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  self.read_func_type_header()
  self.skip_func_type_body()
}

///|
fn CoreTypeReader::skip_func_type_body(
  self : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  let nparams = self.read_leb_u32()
  for _i in 0..<nparams {
    self.read_core_valtype() |> ignore
  }
  let nresults = self.read_leb_u32()
  for _i in 0..<nresults {
    self.read_core_valtype() |> ignore
  }
}

///|
fn CoreTypeReader::read_core_valtype(
  self : CoreTypeReader,
) -> @types.ValueType raise ComponentValidationError {
  let op = self.read_u8()
  fn abstract_ref(
    heap : Int32,
    nullable : Bool,
  ) -> @types.ValueType raise ComponentValidationError {
    match @types.ValueType::from_abstract_heap_type(heap, nullable) {
      Some(value) => value
      None => raise UnsupportedSection(3, "unsupported core heap type: \{heap}")
    }
  }
  match op {
    0x7f => I32
    0x7e => I64
    0x7d => F32
    0x7c => F64
    0x7b => V128
    0x63 | 0x64 => {
      let mut heap = 0L
      let mut shift = 0
      while true {
        let byte = self.read_u8()
        let payload = byte & 0x7f
        if shift == 28 &&
          ((byte & 0x80) != 0 || (payload > 0x0f && payload < 0x70)) {
          raise SectionParseError(3, "heap type LEB128 out of range")
        }
        heap = heap | (payload.to_int64() << shift)
        shift += 7
        if (byte & 0x80) == 0 {
          if (byte & 0x40) != 0 {
            heap = heap | (-1L << shift)
          }
          break
        }
      }
      if heap >= 0L || heap < -64L {
        raise UnsupportedSection(
          3,
          "unsupported concrete core heap type: \{heap}",
        )
      }
      abstract_ref(heap.to_int(), op == 0x63)
    }
    _ => abstract_ref(op - 128, true)
  }
}

///|
fn CoreTypeReader::read_core_functype(
  self : CoreTypeReader,
) -> @types.FuncType raise ComponentValidationError {
  self.read_func_type_header()
  let nparams = self.read_leb_u32()
  let params : Array[@types.ValueType] = []
  for _i in 0..<nparams {
    params.push(self.read_core_valtype())
  }
  let nresults = self.read_leb_u32()
  let results : Array[@types.ValueType] = []
  for _i in 0..<nresults {
    results.push(self.read_core_valtype())
  }
  {
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  }
}

///|
fn CoreTypeReader::read_extern_type_sig(
  self : CoreTypeReader,
  kind : Int32,
  func_types : Array[@types.FuncType?],
  func_type_bound : Int32,
  capture : Bool,
) -> CoreExternType? raise ComponentValidationError {
  match kind {
    0x00 => {
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= func_type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      func_types.get(idx).bind(ty => ty).map(ft => Func(ft))
    }
    0x01 => {
      // tabletype: elemtype + limits
      let elem_ty = self.read_core_valtype()
      let flags = self.read_u8()
      let min = self.read_leb_u32()
      let max = if (flags & 0x01) != 0 {
        Some(self.read_leb_u32())
      } else {
        None
      }
      if !capture {
        return None
      }
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: match max {
          Some(v) => Some(v.to_int64())
          None => None
        },
      }
      Some(Table({ elem_type: elem_ty, limits, is_table64: false, }))
    }
    0x02 => {
      // memtype: flags + limits (track memory64 when present)
      let flags = self.read_u8()
      let min = self.read_leb_u32()
      if min > 65536 {
        raise SectionParseError(3, "memory size out of bounds")
      }
      let max = if (flags & 0x01) != 0 {
        let maxv = self.read_leb_u32()
        if maxv > 65536 || maxv < min {
          raise SectionParseError(3, "memory size out of bounds")
        }
        Some(maxv)
      } else {
        None
      }
      if !capture {
        return None
      }
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: match max {
          Some(v) => Some(v.to_int64())
          None => None
        },
      }
      let is_memory64 = (flags & 0x04) != 0
      Some(
        Memory({
          limits,
          is_memory64,
          is_shared: (flags & 0x02) != 0,
          page_size_log2: 16,
        }),
      )
    }
    0x03 => {
      // globaltype: valtype + mut
      let vt = self.read_core_valtype()
      let mut_ = self.read_u8()
      let mutable = mut_ != 0
      if capture {
        Some(Global({ value_type: vt, mutable, }))
      } else {
        None
      }
    }
    0x04 => {
      if self.read_u8() != 0 {
        raise SectionParseError(3, "invalid tag attribute")
      }
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= func_type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      func_types.get(idx).bind(ty => ty).map(ft => Tag(ft))
    }
    _ => raise SectionParseError(3, "unknown core extern kind: \{kind}")
  }
}
