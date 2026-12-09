///|
/// Parsing for component type section (section 7 in the component binary format).
///
/// For now, this only supports a small subset (primvaltype + basic functype)
/// to unblock end-to-end parsing and testing.

///|
#derive(Debug, Eq)
pub(all) enum PrimValType {
  Bool
  S8
  U8
  S16
  U16
  S32
  U32
  S64
  U64
  F32
  F64
  Char
  String
  ErrorContext
}

///|
#derive(Debug, Eq)
pub(all) enum ValType {
  TypeIdx(Int32)
  Prim(PrimValType)
}

///|
#derive(Debug, Eq)
pub(all) enum ResourceKind {
  /// Resources defined within a component.
  GuestDefined
  /// Resources imported from the host environment.
  HostDefined
}

///|
#derive(Debug, Eq)
pub(all) struct Param {
  label : String
  ty : ValType
}

///|
#derive(Debug, Eq)
pub(all) struct FuncType {
  is_async : Bool
  params : Array[Param]
  result : ValType?
}

///|
/// A subset of instance type declarations (enough for wasmtime/component-spec).
#derive(Debug, Eq)
pub(all) enum InstanceDecl {
  // Embedded core typedef (module type / func type / etc).
  CoreType(Bytes)
  Type(TypeDef)
  // (alias outer ...) inside an instance type declaration.
  // `kind` is the component model external kind discriminator (e.g. Type=0x03).
  AliasOuter(Int32, Int32, Int32)
  // (alias export ...) inside an instance type declaration.
  // `kind` is the component model external kind discriminator.
  AliasInstanceExport(Int32, Int32, String)
  Export(String, Array[NameAttribute], ExternDesc)
}

///|
/// A subset of component type declarations (enough for WIT-encoded components).
#derive(Debug, Eq)
pub(all) enum ComponentDecl {
  // Embedded core typedef (module type / func type / etc).
  CoreType(Bytes)
  Type(TypeDef)
  // (alias outer ...) inside a component type declaration.
  AliasOuter(Int32, Int32, Int32)
  // (alias export ...) inside a component type declaration.
  AliasInstanceExport(Int32, Int32, String)
  Import(String, Array[NameAttribute], ExternDesc)
  Export(String, Array[NameAttribute], ExternDesc)
}

///|
#derive(Debug, Eq)
pub(all) enum TypeDef {
  DefValType(PrimValType)
  FuncType(FuncType)
  List(ValType)
  FixedList(ValType, Int32)
  MapType(ValType, ValType)
  Record(Array[RecordField])
  Variant(Array[VariantCase])
  Tuple(Array[ValType])
  Flags(Array[String])
  Enum(Array[String])
  Option(ValType)
  Result(ValType?, ValType?)
  Own(Int32)
  Borrow(Int32)
  Stream(ValType?)
  Future(ValType?)
  // Nominal resource type. `id` is filled at instantiation time.
  // `rep` is the core wasm value type (e.g. i32=0x7f).
  // `dtor` is an optional destructor core func index.
  // `kind` tracks whether the resource originates from the component or host.
  ResourceType(Int32, Int32, Int32?, ResourceKind)
  ComponentType(Array[ComponentDecl])
  InstanceTypeEmpty
  InstanceType(Array[InstanceDecl])
}

///|
pub impl Show for TypeDef with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
#derive(Debug, Eq)
pub(all) struct RecordField {
  label : String
  ty : ValType
}

///|
#derive(Debug, Eq)
pub(all) struct VariantCase {
  label : String
  ty : ValType?
  // `refines` points at a previously defined case index.
  refines : Int32?
}

///|

///|
fn parse_valtype(
  reader : Reader,
  invalid~ : ComponentParseError = InvalidTypeSection,
) -> ValType raise ComponentParseError {
  let value = reader.read_s33()
  if 0L <= value && value <= 0xFFFF_FFFFL {
    return TypeIdx(value.reinterpret_as_uint64().to_uint().reinterpret_as_int())
  }
  if -64L <= value &&
    value < 0L &&
    PrimValType::from_opcode(value.to_int() & 0x7F) is Some(primitive) {
    return Prim(primitive)
  }
  raise invalid
}

///|
fn parse_resultlist(reader : Reader) -> ValType? raise ComponentParseError {
  match reader.read_u8() {
    RESULTLIST_SINGLE => Some(parse_valtype(reader))
    RESULTLIST_EMPTY => {
      if reader.read_u8() != 0x00 {
        raise InvalidTypeSection
      }
      None
    }
    _ => raise InvalidTypeSection
  }
}

///|
fn parse_functype(
  reader : Reader,
  op : Int32,
) -> FuncType raise ComponentParseError {
  let is_async = op == TYPE_ASYNC_FUNC
  let params : Array[Param] = reader.read_vector(r => {
    label: r.read_name(),
    ty: parse_valtype(r),
  })
  let result = parse_resultlist(reader)
  { is_async, params, result, }
}

///|
fn parse_alias_kind(reader : Reader) -> Int32 raise ComponentParseError {
  // Alias kinds use the same encoding as Sort in the import/export sections:
  // 0x00 <core_sort> for core items, or a single-byte tag for component items.
  let tag = reader.read_u8()
  if tag == SORT_CORE {
    let core_sort = reader.read_u8()
    DECL_ALIAS_CORE_OFFSET + core_sort
  } else {
    tag
  }
}

///|
fn skip_limits(reader : Reader) -> Unit raise ComponentParseError {
  let flags = reader.read_u8()
  if (flags & 0x04) != 0 {
    reader.read_leb_u64() |> ignore
    if (flags & 0x01) != 0 {
      reader.read_leb_u64() |> ignore
    }
  } else {
    reader.read_leb_u32() |> ignore
    if (flags & 0x01) != 0 {
      reader.read_leb_u32() |> ignore
    }
  }
  if (flags & 0x08) != 0 {
    reader.read_leb_u32() |> ignore
  }
}

///|
fn skip_core_functype_body(reader : Reader) -> Unit raise ComponentParseError {
  let nparams = reader.read_count()
  for _i in 0..<nparams {
    skip_core_valtype(reader)
  }
  let nresults = reader.read_count()
  for _i in 0..<nresults {
    skip_core_valtype(reader)
  }
}

///|
fn skip_core_valtype(reader : Reader) -> Unit raise ComponentParseError {
  let opcode = reader.read_u8()
  if opcode == 0x63 || opcode == 0x64 {
    reader.read_s33() |> ignore
  }
}

///|
fn skip_core_fieldtype(reader : Reader) -> Unit raise ComponentParseError {
  let opcode = reader.read_u8()
  if opcode == 0x63 || opcode == 0x64 {
    reader.read_s33() |> ignore
  }
  let mutable = reader.read_u8()
  if mutable != 0x00 && mutable != 0x01 {
    raise InvalidTypeSection
  }
}

///|
fn skip_core_composite_type(
  reader : Reader,
  op : Int32,
) -> Unit raise ComponentParseError {
  match op {
    0x60 => skip_core_functype_body(reader)
    0x5f => {
      let nfields = reader.read_count()
      for _ in 0..<nfields {
        skip_core_fieldtype(reader)
      }
    }
    0x5e => skip_core_fieldtype(reader)
    0x5d => reader.read_s33() |> ignore
    _ => raise InvalidTypeSection
  }
}

///|
fn skip_core_subtype_after_op(
  reader : Reader,
  op : Int32,
) -> Unit raise ComponentParseError {
  match op {
    0x50 | 0x4f => {
      let supertype_count = reader.read_count()
      for _ in 0..<supertype_count {
        reader.read_leb_u32() |> ignore
      }
      skip_core_composite_type(reader, reader.read_u8())
    }
    _ => skip_core_composite_type(reader, op)
  }
}

///|
fn skip_core_rec_or_subtype(reader : Reader) -> Unit raise ComponentParseError {
  let op = reader.read_u8()
  if op == 0x4e {
    let count = reader.read_count()
    for _ in 0..<count {
      skip_core_subtype_after_op(reader, reader.read_u8())
    }
  } else {
    skip_core_subtype_after_op(reader, op)
  }
}

///|
fn skip_core_extern_type(
  reader : Reader,
  kind : Int32,
) -> Unit raise ComponentParseError {
  match kind {
    0x00 => reader.read_leb_u32() |> ignore // func type index
    0x01 => {
      skip_core_valtype(reader)
      skip_limits(reader)
    }
    0x02 => skip_limits(reader)
    0x03 => {
      skip_core_valtype(reader)
      reader.read_u8() |> ignore // mut
    }
    0x04 => {
      if reader.read_u8() != 0x00 {
        raise InvalidTypeSection
      }
      reader.read_leb_u32() |> ignore // tag type index
    }
    _ => raise InvalidTypeSection
  }
}

///|
fn skip_core_moduletype(reader : Reader) -> Unit raise ComponentParseError {
  let ndecls = reader.read_count()
  for _i in 0..<ndecls {
    let tag = reader.read_u8()
    match tag {
      0x00 => {
        reader.read_name() |> ignore // module
        reader.read_name() |> ignore // name
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      0x01 => skip_core_rec_or_subtype(reader)
      0x02 => {
        // alias decl: sort + target + indices
        reader.read_u8() |> ignore
        let target = reader.read_u8()
        if target == 0x01 {
          reader.read_leb_u32() |> ignore
          reader.read_leb_u32() |> ignore
        } else {
          raise InvalidTypeSection
        }
      }
      0x03 => {
        reader.read_name() |> ignore // name
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      _ => raise InvalidTypeSection
    }
  }
}

///|
fn skip_core_typedef(reader : Reader) -> Unit raise ComponentParseError {
  let op = reader.read_u8()
  match op {
    0x50 => skip_core_moduletype(reader)
    0x00 => {
      let sub_op = reader.read_u8()
      if sub_op != 0x50 && sub_op != 0x4f {
        raise InvalidTypeSection
      }
      skip_core_subtype_after_op(reader, sub_op)
    }
    0x4e => {
      let count = reader.read_count()
      for _ in 0..<count {
        skip_core_subtype_after_op(reader, reader.read_u8())
      }
    }
    _ => skip_core_subtype_after_op(reader, op)
  }
}

///|
fn parse_type_declaration(
  reader : Reader,
  allow_import : Bool,
) -> ComponentDecl raise ComponentParseError {
  match reader.read_u8() {
    0 => {
      let start = reader.pos
      skip_core_typedef(reader)
      CoreType(reader.data[start:reader.pos].to_owned())
    }
    1 => Type(parse_typedef(reader))
    2 => {
      let kind = parse_alias_kind(reader)
      match reader.read_u8() {
        0 =>
          AliasInstanceExport(kind, reader.read_leb_u32(), reader.read_name())
        2 => AliasOuter(kind, reader.read_leb_u32(), reader.read_leb_u32())
        _ => raise InvalidTypeSection
      }
    }
    3 if allow_import => {
      let (name, attrs) = parse_annotated_name(
        reader,
        Reader::read_name,
        InvalidTypeSection,
      )
      Import(name, attrs, parse_externdesc(reader))
    }
    4 => {
      let (name, attrs) = parse_annotated_name(
        reader,
        Reader::read_name,
        InvalidTypeSection,
      )
      Export(name, attrs, parse_externdesc(reader))
    }
    tag => raise UnsupportedTypeOpcode(tag)
  }
}

///|
fn parse_instancedecl(
  reader : Reader,
) -> InstanceDecl raise ComponentParseError {
  match parse_type_declaration(reader, false) {
    CoreType(bytes) => CoreType(bytes)
    Type(ty) => Type(ty)
    AliasOuter(kind, count, idx) => AliasOuter(kind, count, idx)
    AliasInstanceExport(kind, idx, name) => AliasInstanceExport(kind, idx, name)
    Export(name, attrs, desc) => Export(name, attrs, desc)
    Import(_, _, _) => raise UnsupportedTypeOpcode(3)
  }
}

///|
fn parse_typedef(reader : Reader) -> TypeDef raise ComponentParseError {
  let op = reader.read_u8()
  if op == TYPE_FUNC || op == TYPE_ASYNC_FUNC {
    FuncType(parse_functype(reader, op))
  } else if op == TYPE_FUTURE {
    Future(reader.read_optional(r => parse_valtype(r)))
  } else if op == TYPE_STREAM {
    Stream(reader.read_optional(r => parse_valtype(r)))
  } else if op == TYPE_BORROW {
    Borrow(reader.read_typeidx())
  } else if op == TYPE_OWN {
    Own(reader.read_typeidx())
  } else if op == TYPE_RESULT {
    Result(
      reader.read_optional(r => parse_valtype(r)),
      reader.read_optional(r => parse_valtype(r)),
    )
  } else if op == TYPE_OPTION {
    Option(parse_valtype(reader))
  } else if op == TYPE_ENUM {
    Enum(reader.read_vector(Reader::read_name))
  } else if op == TYPE_FLAGS {
    Flags(reader.read_vector(Reader::read_name))
  } else if op == TYPE_TUPLE {
    Tuple(reader.read_vector(r => parse_valtype(r)))
  } else if op == TYPE_LIST {
    List(parse_valtype(reader))
  } else if op == TYPE_FIXED_LIST {
    let ty = parse_valtype(reader)
    let len = reader.read_leb_u32()
    FixedList(ty, len)
  } else if op == TYPE_MAP {
    MapType(parse_valtype(reader), parse_valtype(reader))
  } else if op == TYPE_VARIANT {
    Variant(
      reader.read_vector(r => {
        let label = r.read_name()
        let ty = r.read_optional(item => parse_valtype(item))
        let refines = r.read_optional(Reader::read_leb_u32)
        { label, ty, refines, }
      }),
    )
  } else if op == TYPE_RECORD {
    Record(
      reader.read_vector(r => { label: r.read_name(), ty: parse_valtype(r), }),
    )
  } else if op == TYPE_RESOURCE {
    let rep = reader.read_u8()
    let dtor = reader.read_optional(Reader::read_leb_u32)
    ResourceType(-1, rep, dtor, GuestDefined)
  } else if op == TYPE_COMPONENT {
    ComponentType(reader.read_vector(r => parse_type_declaration(r, true)))
  } else if op == TYPE_INSTANCE {
    let decls = reader.read_vector(parse_instancedecl)
    if decls.is_empty() {
      InstanceTypeEmpty
    } else {
      InstanceType(decls)
    }
  } else {
    match PrimValType::from_opcode(op) {
      Some(p) => DefValType(p)
      None => raise UnsupportedTypeOpcode(op)
    }
  }
}

///|
pub fn parse_type_section(
  payload : Bytes,
) -> Array[TypeDef] raise ComponentParseError {
  parse_vector_section(payload, parse_typedef, InvalidTypeSection)
}
