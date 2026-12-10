///|
/// Decode a complete, self-contained WIT package or raise `DecodeError`.
///
/// Accepts one or more (component type, plain type export) section pairs.
/// Each export names its immediately preceding wrapper at successive even indices.
/// Wrappers must identify interfaces or worlds in the same package and version.
/// Their declarations, including local resource and interface references, must
/// be reproducible by the WIT encoder from the recovered package alone.
/// Custom sections, external dependencies and other encodings are unsupported.
pub fn decode_wit_package_from_component_strict(
  bytes : Bytes,
) -> Package raise WitError {
  let c = @component.parse_component(bytes) catch {
    e => raise DecodeError("parsing component: " + e.to_string())
  }
  guard !c.sections.is_empty() else {
    raise DecodeError("expected at least one WIT package wrapper")
  }
  let mut identity : (String, String?)? = None
  let wrappers : Map[String, @component.TypeDef] = Map([])
  for i = 0; i < c.sections.length(); i = i + 2 {
    guard c.sections[i] is Type([ComponentType(decls) as wrapper]) else {
      raise DecodeError("expected a single WIT package wrapper in section \{i}")
    }
    guard c.sections.get(i + 1) is Some(Export([exp])) &&
      exp.sortidx.sort is Type &&
      exp.attributes.is_empty() &&
      exp.desc is None else {
      raise DecodeError(
        "expected one plain type export after wrapper in section \{i}",
      )
    }
    let short = export_name_to_string(exp.name)
    guard exp.sortidx.idx == i else {
      raise DecodeError(
        "export `\{short}` references type \{exp.sortidx.idx}, expected wrapper type \{i}",
      )
    }
    guard !wrappers.contains(short) else {
      raise DecodeError("duplicate WIT package declaration `\{short}`")
    }
    wrappers.set(short, wrapper)
    let full = match decls.last() {
      Some(Export(n, [], InstanceType(_) | ComponentType(_))) => n
      _ =>
        raise DecodeError(
          "wrapper `\{short}` must export a named instance or component type",
        )
    }
    let (pkg, name, ver) = decode_full_name(full)
    guard !pkg.is_empty() && name == short else {
      raise DecodeError(
        "wrapper `\{short}` has inconsistent qualified name `\{full}`",
      )
    }
    if ver is Some(version) && !is_wit_package_version(version) {
      raise DecodeError("expected a full SemVer package version in `\{full}`")
    }
    if identity is Some(previous) && previous != (pkg, ver) {
      raise DecodeError("inconsistent package name or version in `\{full}`")
    }
    identity = Some((pkg, ver))
  }
  @validator.validate_component(c) catch {
    e => raise DecodeError("validating WIT package component: " + e.to_string())
  }
  let pkg = decode_wit_package(c, strict=true)
  // Parsing the WIT spelling also rules out component-only names, such as
  // [static] resource functions, that the display decoder keeps verbatim.
  let resolved = try {
    // The package version was checked above. Keep its original spelling,
    // including numeric build identifiers with leading zeros.
    let parsed = parse_package(format_package({ ..pkg, version: None, }))
    resolve_package({ ..parsed, version: pkg.version, }, [])
  } catch {
    e =>
      raise DecodeError("resolving the recovered WIT package: " + e.to_string())
  }
  let rebuilt = build_wit_package_wrappers(resolved) catch {
    e => raise DecodeError("rebuilding WIT package wrappers: " + e.to_string())
  }
  for (name, wrapper) in rebuilt {
    guard wrappers.get(name) == Some(wrapper) else {
      raise DecodeError(
        "wrapper `\{name}` contains declarations or type references that the WIT encoder cannot reproduce",
      )
    }
  }
  guard rebuilt.length() == wrappers.length() else {
    raise DecodeError("recovered WIT package is missing wrapper declarations")
  }
  pkg
}

///|
fn is_wit_package_version(version : String) -> Bool {
  let (base, build) = match version.split_once("+") {
    Some((base, build)) => (base, Some(build))
    None => (version[:], None)
  }
  if build is Some(ids) && !(ids =~ re"^[0-9A-Za-z\-]+(\.[0-9A-Za-z\-]+)*$") {
    return false
  }
  let core = match base.split_once("-") {
    Some((core, prerelease)) => {
      for id in prerelease.split(".") {
        if !(id =~ re"^(0|[1-9][0-9]*|[0-9]*[A-Za-z\-][0-9A-Za-z\-]*)$") {
          return false
        }
      }
      core
    }
    None => base
  }
  core =~ re"^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}$"
}
