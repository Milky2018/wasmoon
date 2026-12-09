///|
/// High-level parsed representation of a WebAssembly Component Model binary.

///|
#derive(Debug, Eq)
pub(all) enum ComponentSection {
  Custom(Bytes)
  CoreModule(Bytes)
  CoreInstance(Array[CoreInstanceDecl])
  CoreType(Bytes)
  Component(Component)
  Instance(Array[Instance])
  Alias(Array[Alias])
  Type(Array[TypeDef])
  Canon(Array[Canon])
  Start(Start)
  Import(Array[Import])
  Export(Array[Export])
  Value(Bytes)
  Unknown(Int32, Bytes)
}

///|
pub impl Show for ComponentSection with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
pub(all) struct Component {
  binary : ComponentBinary
  sections : Array[ComponentSection]
  core_modules : Array[Bytes]
  core_instances : Array[Bytes]
  core_types : Array[Bytes]
  types : Array[TypeDef]
  imports : Array[Import]
  exports : Array[Export]
  instances : Array[Instance]
  aliases : Array[Alias]
  canons : Array[Canon]
  start : Start?
  components : Array[Component]
}

///|
fn component_children_match_sections(comp : Component) -> Bool {
  let mut idx = 0
  for section in comp.sections {
    if section is Component(nested) {
      if idx >= comp.components.length() ||
        !physical_equal(nested, comp.components[idx]) {
        return false
      }
      idx += 1
    }
  }
  idx == comp.components.length()
}

///|
/// Compare nested components once through `sections` whenever `components`
/// holds the same child references, avoiding exponential re-traversal on deep
/// component chains while preserving exact field equality on manual mutations.
pub impl Eq for Component with fn equal(self, other) {
  if physical_equal(self, other) {
    return true
  }
  self.binary == other.binary &&
  self.sections == other.sections &&
  self.core_modules == other.core_modules &&
  self.core_instances == other.core_instances &&
  self.core_types == other.core_types &&
  self.types == other.types &&
  self.imports == other.imports &&
  self.exports == other.exports &&
  self.instances == other.instances &&
  self.aliases == other.aliases &&
  self.canons == other.canons &&
  self.start == other.start &&
  (
    (
      component_children_match_sections(self) &&
      component_children_match_sections(other)
    ) ||
    self.components == other.components
  )
}

///|
/// Render nested components once through `sections` and summarize duplicate
/// projections (`binary` and `components`) so debug output stays linear in
/// component nesting depth.
pub impl Debug for Component with fn to_repr(self) {
  Repr::record({
    "version": Repr(self.binary.version),
    "layer": Repr(self.binary.layer),
    "sections": Repr(self.sections),
    "nested_components": Repr(self.components.length()),
  })
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for Component with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
pub fn parse_component(bytes : Bytes) -> Component raise ComponentParseError {
  component_from_binary(parse_component_binary(bytes))
}

///|
/// Encode the component's raw binary section snapshot (`self.binary`).
pub fn Component::snapshot_bytes(self : Component) -> Bytes {
  let output = @binary.Writer()
  output.write_bytes(b"\x00asm")
  output.write_byte(self.binary.version)
  output.write_byte(self.binary.version >> 8)
  output.write_byte(self.binary.layer)
  output.write_byte(self.binary.layer >> 8)
  for section in self.binary.sections {
    output.write_byte(section.id)
    output.write_u32(section.payload.length())
    output.write_bytes(section.payload)
  }
  output.to_bytes()
}

///|
/// Rebuild a component from its raw binary snapshot without shared mutable state.
pub fn Component::isolated_copy(
  self : Component,
) -> Component raise ComponentParseError {
  parse_component(self.snapshot_bytes())
}

///|
fn component_from_binary(
  binary : ComponentBinary,
) -> Component raise ComponentParseError {
  let sections : Array[ComponentSection] = []
  let core_modules : Array[Bytes] = []
  let core_instances : Array[Bytes] = []
  let core_types : Array[Bytes] = []
  let types : Array[TypeDef] = []
  let imports : Array[Import] = []
  let exports : Array[Export] = []
  let instances : Array[Instance] = []
  let aliases : Array[Alias] = []
  let canons : Array[Canon] = []
  let mut start : Start? = None
  let components : Array[Component] = []
  for s in binary.sections {
    match s.id {
      SECTION_CUSTOM => sections.push(Custom(s.payload))
      SECTION_CORE_MODULE => {
        core_modules.push(s.payload)
        sections.push(CoreModule(s.payload))
      }
      SECTION_CORE_INSTANCE => {
        core_instances.push(s.payload)
        sections.push(CoreInstance(parse_core_instance_section(s.payload)))
      }
      SECTION_CORE_TYPE => {
        core_types.push(s.payload)
        sections.push(CoreType(s.payload))
      }
      SECTION_COMPONENT => {
        let nested = parse_component(s.payload)
        components.push(nested)
        sections.push(Component(nested))
      }
      SECTION_INSTANCE => {
        let decls = parse_instance_section(s.payload)
        instances.append(decls)
        sections.push(Instance(decls))
      }
      SECTION_ALIAS => {
        let decls = parse_alias_section(s.payload)
        aliases.append(decls)
        sections.push(Alias(decls))
      }
      SECTION_TYPE => {
        let decls = parse_type_section(s.payload)
        types.append(decls)
        sections.push(Type(decls))
      }
      SECTION_CANON => {
        let decls = parse_canon_section(s.payload)
        canons.append(decls)
        sections.push(Canon(decls))
      }
      SECTION_START => {
        let st = parse_start_section(s.payload)
        start = Some(st)
        sections.push(Start(st))
      }
      SECTION_IMPORT => {
        let decls = parse_import_section(s.payload)
        imports.append(decls)
        sections.push(Import(decls))
      }
      SECTION_EXPORT => {
        let decls = parse_export_section(s.payload)
        exports.append(decls)
        sections.push(Export(decls))
      }
      SECTION_VALUE => sections.push(Value(s.payload))
      _ => sections.push(Unknown(s.id, s.payload))
    }
  }
  {
    binary,
    sections,
    core_modules,
    core_instances,
    core_types,
    types,
    imports,
    exports,
    instances,
    aliases,
    canons,
    start,
    components,
  }
}
