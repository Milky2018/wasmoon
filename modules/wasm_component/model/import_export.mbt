///|
/// Parsing for component import/export sections (sections 10 and 11).
///
/// This is still a subset: we primarily parse the framing and enough structure
/// to keep index spaces and types wired up for later validation/linking.

///|
#derive(Debug, Eq)
pub(all) enum Sort {
  Core(Int32) // core:sort opcode (0x00..)
  Func
  Value
  Type
  Component
  Instance
}

///|
#derive(Debug, Eq)
pub(all) struct SortIdx {
  sort : Sort
  idx : Int32
}

///|
pub impl Show for SortIdx with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
#derive(Debug, Eq)
pub(all) enum TypeBound {
  Eq(Int32)
  SubResource
}

///|
#derive(Debug, Eq)
pub(all) enum ValueBound {
  Eq(Int32)
  Type(ValType)
}

///|
#derive(Debug, Eq)
pub(all) enum ExternDesc {
  CoreModuleType(Int32) // core:typeidx (u32)
  FuncType(Int32) // typeidx
  Value(ValueBound)
  Type(TypeBound)
  ComponentType(Int32) // typeidx
  InstanceType(Int32) // typeidx
}

///|
pub impl Show for ExternDesc with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
#derive(Debug, Eq)
pub(all) enum ImportName {
  Plain(Bytes)
  WithVersion(Bytes, Bytes)
}

///|
#derive(Debug, Eq)
pub(all) enum ExportName {
  Plain(Bytes)
  WithVersion(Bytes, Bytes)
}

///|
#derive(Debug, Eq)
pub(all) enum NameAttribute {
  Implements(Bytes)
  VersionSuffix(Bytes)
  ExternalId(Bytes)
}

///|
#derive(Debug, Eq)
pub(all) struct Import {
  name : ImportName
  attributes : Array[NameAttribute]
  desc : ExternDesc
}

///|
#derive(Debug, Eq)
pub(all) struct Export {
  name : ExportName
  attributes : Array[NameAttribute]
  sortidx : SortIdx
  desc : ExternDesc?
}

///|
fn parse_attribute(reader : Reader) -> NameAttribute raise ComponentParseError {
  match reader.read_u8() {
    NAME_ATTR_IMPLEMENTS => Implements(reader.read_name_bytes())
    NAME_ATTR_VERSION_SUFFIX => VersionSuffix(reader.read_name_bytes())
    NAME_ATTR_EXTERNAL_ID => ExternalId(reader.read_name_bytes())
    _ => raise InvalidTypeSection
  }
}

///|
fn[A] parse_annotated_name(
  reader : Reader,
  read_name : (Reader) -> A raise ComponentParseError,
  invalid : ComponentParseError,
) -> (A, Array[NameAttribute]) raise ComponentParseError {
  let tag = reader.read_u8()
  if tag > EXTERN_NAME_ATTRIBUTED {
    raise invalid
  }
  let name = read_name(reader)
  let attributes = if tag == EXTERN_NAME_ATTRIBUTED {
    reader.read_vector(parse_attribute)
  } else {
    []
  }
  (name, attributes)
}

///|
fn parse_sort(reader : Reader) -> Sort raise ComponentParseError {
  match reader.read_u8() {
    SORT_CORE => Core(reader.read_u8())
    SORT_FUNC => Func
    SORT_VALUE => Value
    SORT_TYPE => Type
    SORT_COMPONENT => Component
    SORT_INSTANCE => Instance
    _ => raise InvalidTypeSection
  }
}

///|
fn parse_sortidx(reader : Reader) -> SortIdx raise ComponentParseError {
  let sort = parse_sort(reader)
  let idx = reader.read_leb_u32()
  { sort, idx, }
}

///|
fn parse_typebound(reader : Reader) -> TypeBound raise ComponentParseError {
  match reader.read_u8() {
    TYPE_BOUND_EQ => Eq(reader.read_typeidx())
    TYPE_BOUND_SUB_RESOURCE => SubResource
    _ => raise InvalidTypeSection
  }
}

///|
fn parse_valuebound(reader : Reader) -> ValueBound raise ComponentParseError {
  match reader.read_u8() {
    VALUE_BOUND_EQ => Eq(reader.read_leb_u32())
    VALUE_BOUND_TYPE => Type(parse_valtype(reader))
    _ => raise InvalidTypeSection
  }
}

///|
fn parse_externdesc(reader : Reader) -> ExternDesc raise ComponentParseError {
  match reader.read_u8() {
    SORT_CORE => {
      if reader.read_u8() != CORE_SORT_MODULE {
        raise InvalidTypeSection
      }
      CoreModuleType(reader.read_leb_u32())
    }
    SORT_FUNC => FuncType(reader.read_typeidx())
    SORT_VALUE => Value(parse_valuebound(reader))
    SORT_TYPE => Type(parse_typebound(reader))
    SORT_COMPONENT => ComponentType(reader.read_typeidx())
    SORT_INSTANCE => InstanceType(reader.read_typeidx())
    _ => raise InvalidTypeSection
  }
}

///|
pub fn parse_import_section(
  payload : Bytes,
) -> Array[Import] raise ComponentParseError {
  parse_vector_section(
    payload,
    reader => {
      let (name, attributes) = parse_annotated_name(
        reader,
        Reader::read_name_bytes,
        InvalidTypeSection,
      )
      { name: Plain(name), attributes, desc: parse_externdesc(reader), }
    },
    InvalidTypeSection,
  )
}

///|
pub fn parse_export_section(
  payload : Bytes,
) -> Array[Export] raise ComponentParseError {
  parse_vector_section(
    payload,
    reader => {
      let (name, attributes) = parse_annotated_name(
        reader,
        Reader::read_name_bytes,
        InvalidTypeSection,
      )
      let sortidx = parse_sortidx(reader)
      let desc = reader.read_optional(parse_externdesc)
      { name: Plain(name), attributes, sortidx, desc, }
    },
    InvalidTypeSection,
  )
}
