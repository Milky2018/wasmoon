///|
/// Each segment uses a single letter case. Only the first must start with a letter.
const KEBAB = reb"([a-z][a-z0-9]*|[A-Z][A-Z0-9]*)(-([a-z0-9]+|[A-Z0-9]+))*"

///|
const CANON_VERSION = reb"[1-9][0-9]*|0\.[1-9][0-9]*|0\.0\.(0|[1-9][0-9]*)"

///|
const SEMVER = reb"[0-9]+\.[0-9]+\.[0-9]+(-[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?(\+[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?"

///|
const STRICT_SEMVER = reb"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?(\+[0-9a-zA-Z\-]+(\.[0-9a-zA-Z\-]+)*)?"

///|
const PKG_PATH = reb"[a-z][a-z0-9]*(-[a-z0-9]+)*:[a-z][a-z0-9]*(-[a-z0-9]+)*/([a-z][a-z0-9]*|[A-Z][A-Z0-9]*)(-([a-z0-9]+|[A-Z0-9]+))*"

///|
const DEP_PKG_ID = reb"[a-z][a-z0-9]*(-[a-z0-9]+)*:[a-z][a-z0-9]*(-[a-z0-9]+)*(/([a-z][a-z0-9]*|[A-Z][A-Z0-9]*)(-([a-z0-9]+|[A-Z0-9]+))*)?"

///|
const DIGEST = reb"sha(256|384|512)-[a-zA-Z0-9+/?]+={0,2}"

///|
fn is_kebab_case(name : Bytes) -> Bool {
  name =~ (reb"^" + KEBAB + reb"$")
}

///|
fn is_package_name(name : Bytes) -> Bool {
  lexmatch name with longest {
    (reb"^" + PKG_PATH, after=tail) =>
      tail.is_empty() ||
      tail =~ (reb"^@" + (STRICT_SEMVER | CANON_VERSION) + reb"$")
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
    (reb"^unlocked-dep=<" + DEP_PKG_ID, after=tail) =>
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
  lexmatch name with longest {
    (reb"^locked-dep=<" + DEP_PKG_ID, after=tail) =>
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
  ignore(@utf8.decode(name, ignore_bom=false)) catch {
    _ => raise InvalidKebabName(name.to_string())
  }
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
  ignore(@utf8.decode(name, ignore_bom=false)) catch {
    _ => raise InvalidKebabName(name.to_string())
  }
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
fn versioned_name_bytes(bytes : Bytes, ver : Bytes) -> Bytes {
  if ver.is_empty() {
    bytes
  } else {
    bytes + b"@" + ver
  }
}

///|
fn validate_import_name(
  name : @component.ImportName,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  if !cfg.wit_names {
    return
  }
  validate_import_name_bytes(importname_to_bytes(name))
}

///|
fn validate_export_name(
  name : @component.ExportName,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  if !cfg.wit_names {
    return
  }
  validate_name_bytes(exportname_to_bytes(name))
}

///|
fn importname_to_string(name : @component.ImportName) -> String? {
  ascii_bytes_to_string(importname_to_bytes(name))
}

///|
fn exportname_to_string(name : @component.ExportName) -> String? {
  ascii_bytes_to_string(exportname_to_bytes(name))
}

///|
fn importname_to_bytes(name : @component.ImportName) -> Bytes {
  match name {
    Plain(bytes) => bytes
    WithVersion(bytes, ver) => versioned_name_bytes(bytes, ver)
  }
}

///|
fn exportname_to_bytes(name : @component.ExportName) -> Bytes {
  match name {
    Plain(bytes) => bytes
    WithVersion(bytes, ver) => versioned_name_bytes(bytes, ver)
  }
}

///|
fn utf8_bytes_of_string(s : String) -> Bytes {
  let bytes = @buffer.Buffer(capacity=s.length())
  for char in s {
    bytes.write_char_utf8(char)
  }
  bytes.to_bytes()
}

///|
fn validate_name_attributes(
  section : Int32,
  name : Bytes,
  attributes : Array[@component.NameAttribute],
  sort : @component.Sort,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  let mut has_implements = false
  let mut has_version = false
  let mut has_external_id = false
  for attribute in attributes {
    match attribute {
      Implements(interface_name) => {
        if !cfg.component_implements {
          raise SectionParseError(
            section, "the `cm-implements` feature is not active",
          )
        }
        if has_implements {
          raise SectionParseError(section, "duplicate `implements` attribute")
        }
        has_implements = true
        if !(sort is Instance) {
          raise SectionParseError(
            section, "only instances can have an `implements`",
          )
        }
        if !is_kebab_case(name) {
          raise SectionParseError(
            section, "name is not valid with `implements`",
          )
        }
        if interface_name.length() == 0 {
          raise SectionParseError(section, "not a valid name")
        }
        if !is_package_name(interface_name) {
          raise SectionParseError(
            section, "`implements` value must be an interface",
          )
        }
      }
      VersionSuffix(version) => {
        if has_version {
          raise SectionParseError(
            section, "duplicate `versionsuffix` attribute",
          )
        }
        has_version = true
        if !(sort is Instance) {
          raise SectionParseError(
            section, "only instances can have an `versionsuffix`",
          )
        }
        guard name.rev_find(b"@") is Some(at) else {
          raise SectionParseError(section, "invalid version suffix")
        }
        let base = name[at + 1:]
        if !(base =~ (reb"^" + CANON_VERSION + reb"$")) ||
          !((base.to_owned() + version) =~ (reb"^" + STRICT_SEMVER + reb"$")) {
          raise SectionParseError(section, "invalid version suffix")
        }
      }
      ExternalId(_) => {
        if has_external_id {
          raise SectionParseError(section, "duplicate `external-id` attribute")
        }
        has_external_id = true
      }
    }
  }
}

///|
fn validate_name_attributes_string(
  section : Int32,
  name : String,
  attributes : Array[@component.NameAttribute],
  sort : @component.Sort,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  validate_name_attributes(
    section,
    utf8_bytes_of_string(name),
    attributes,
    sort,
    cfg,
  )
}

///|
fn ascii_lower_key(s : String) -> String {
  let buf = StringBuilder::StringBuilder()
  for c in s {
    let n = c.to_int()
    if n >= 0x41 && n <= 0x5A {
      if (n + 0x20).to_char() is Some(ch) {
        buf.write_char(ch)
      }
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
fn wit_name_conflict_base(name : String) -> String {
  lexmatch name {
    (re"^\[(method|static)\]", after=rest) =>
      match rest.split_once(".") {
        Some((res_view, member_view)) => {
          let res = ascii_lower_key(res_view.to_owned())
          let member_clean = ascii_lower_key(
            member_view.replace_all(old=".", new="").to_owned(),
          )
          if res == member_clean {
            res
          } else {
            "[member]" + res + "." + member_clean
          }
        }
        None => name
      }
    _ => name
  }
}

///|
fn wit_conflict_key(name : String) -> String {
  let base = wit_name_conflict_base(name)
  // Names with embedded opaque payloads (base64/url) are case-sensitive.
  if base.has_prefix("integrity=<") ||
    base.has_prefix("locked-dep=") ||
    base.has_prefix("unlocked-dep=") ||
    base.has_prefix("url=") {
    base
  } else {
    ascii_lower_key(base)
  }
}

///|
fn validate_extern_name_string(
  name : String,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  if !cfg.wit_names {
    return
  }
  // Component type section names are decoded as UTF-8 strings by the parser.
  // For now we only validate ASCII-compatible names to match the wasm-tools
  // component-spec suite.
  let bytes : Array[Byte] = []
  for c in name {
    let cp = c.to_int()
    if cp < 0 || cp > 0x7f {
      raise InvalidKebabName(name)
    }
    bytes.push(cp.to_byte())
  }
  validate_name_bytes(Bytes::from_array(bytes))
}

///|
priv enum BracketResourceKind {
  Constructor
  Method
  Static
}

///|
priv struct BracketResourceName {
  kind : BracketResourceKind
  resource : String
}

///|
fn parse_bracket_resource_name(name : String) -> BracketResourceName? {
  let (kind, suffix) = lexmatch name {
    (re"^\[constructor\]", after=resource) =>
      return Some({ kind: Constructor, resource: resource.to_owned(), })
    (re"^\[method\]", after=suffix) => (Method, suffix)
    (re"^\[static\]", after=suffix) => (Static, suffix)
    _ => return None
  }
  let resource = match suffix.split_once(".") {
    Some((resource, _)) => resource
    None => suffix
  }
  Some({ kind, resource: resource.to_owned(), })
}

///|
fn own_target_of_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Int32? {
  match ty {
    TypeIdx(idx) =>
      if idx >= 0 && idx < type_table.length() {
        match type_table[idx] {
          Some(Own(t)) => Some(t)
          _ => None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
fn borrow_target_of_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Int32? {
  match ty {
    TypeIdx(idx) =>
      if idx >= 0 && idx < type_table.length() {
        match type_table[idx] {
          Some(Borrow(t)) => Some(t)
          _ => None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
fn ascii_bytes_to_string(bytes : Bytes) -> String? {
  for b in bytes {
    if b.to_int() >= 0x80 {
      return None
    }
  }
  Some(@utf8.decode(bytes, ignore_bom=false)) catch {
    _ => None
  }
}

///|
fn constructor_returns_expected_resource(
  result : @component.ValType,
  expected_tyidx : Int32,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
) -> Bool {
  let expected_sig = type_sig_of_typeidx(
    expected_tyidx, type_table, resource_ids,
  )
  if own_target_of_valtype(result, type_table) is Some(target) {
    return type_sig_of_typeidx(target, type_table, resource_ids) == expected_sig
  }
  guard result is TypeIdx(idx) &&
    type_table.get(idx) is Some(Some(Result(Some(ok_ty), _))) &&
    own_target_of_valtype(ok_ty, type_table) is Some(target) else {
    return false
  }
  type_sig_of_typeidx(target, type_table, resource_ids) == expected_sig
}

///|
fn validate_bracketed_func_name(
  section : Int32,
  name : String,
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  known_resources : Map[String, Int32],
) -> Unit raise ComponentValidationError {
  guard parse_bracket_resource_name(name) is Some(info) else { return }
  guard known_resources.get(info.resource) is Some(expected_tyidx) else {
    raise SectionParseError(
      section, "resource used in function does not have a name in this context",
    )
  }
  match info.kind {
    Constructor => {
      if ft.is_async {
        raise SectionParseError(section, "constructor function cannot be async")
      }
      guard ft.result is Some(r) else {
        raise SectionParseError(section, "constructor must return a value")
      }
      if !constructor_returns_expected_resource(
          r, expected_tyidx, type_table, resource_ids,
        ) {
        raise SectionParseError(section, "constructor does not match resource")
      }
    }
    Method => {
      if ft.params.is_empty() || ft.params[0].label != "self" {
        raise SectionParseError(section, "method must take `self`")
      }
      guard borrow_target_of_valtype(ft.params[0].ty, type_table)
        is Some(target) else {
        raise SectionParseError(section, "method must take `borrow`")
      }
      if type_sig_of_typeidx(target, type_table, resource_ids) !=
        type_sig_of_typeidx(expected_tyidx, type_table, resource_ids) {
        raise SectionParseError(section, "method does not match resource")
      }
    }
    Static => ()
  }
}

///|
fn validate_bracketed_func_sig(
  section : Int32,
  name : String,
  sig : FuncSigShape,
  scope : ComponentScope,
  known_resources : Map[String, Int32],
) -> Unit raise ComponentValidationError {
  guard parse_bracket_resource_name(name) is Some(info) else { return }
  guard known_resources.get(info.resource) is Some(expected_tyidx) else {
    raise SectionParseError(
      section, "resource used in function does not have a name in this context",
    )
  }
  let expected_sig = scope.type_sig(expected_tyidx, use_known=true)
  match info.kind {
    Constructor => {
      if sig.is_async {
        raise SectionParseError(section, "constructor function cannot be async")
      }
      guard sig.result is Some(r) else {
        raise SectionParseError(section, "constructor must return a value")
      }
      let ok = match r {
        Own(rid, def_id=_) => TypeSig::Resource(rid, def_id=0) == expected_sig
        Result(Some(Own(rid, def_id=_)), _) =>
          TypeSig::Resource(rid, def_id=0) == expected_sig
        _ => false
      }
      if !ok {
        raise SectionParseError(section, "constructor does not match resource")
      }
    }
    Method => {
      if sig.params.is_empty() || sig.params[0].name != "self" {
        raise SectionParseError(section, "method must take `self`")
      }
      guard sig.params[0].ty is Borrow(rid, def_id=_) else {
        raise SectionParseError(section, "method must take `borrow`")
      }
      if TypeSig::Resource(rid, def_id=0) != expected_sig {
        raise SectionParseError(section, "method does not match resource")
      }
    }
    Static => ()
  }
}
