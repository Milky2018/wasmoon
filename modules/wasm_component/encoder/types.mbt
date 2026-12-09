///|
/// Binary encoders for Component Model types, sorts, names, and declarations.

///|
fn write_sort(out : @binary.Writer, sort : @model.Sort) -> Unit {
  match sort {
    Core(core_sort) => {
      out.write_byte(@model.SORT_CORE)
      out.write_byte(core_sort)
    }
    Func => out.write_byte(@model.SORT_FUNC)
    Value => out.write_byte(@model.SORT_VALUE)
    Type => out.write_byte(@model.SORT_TYPE)
    Component => out.write_byte(@model.SORT_COMPONENT)
    Instance => out.write_byte(@model.SORT_INSTANCE)
  }
}

///|
fn write_sortidx(out : @binary.Writer, sortidx : @model.SortIdx) -> Unit {
  write_sort(out, sortidx.sort)
  out.write_u32(sortidx.idx)
}

///|
fn write_decl_alias_kind(out : @binary.Writer, kind : Int32) -> Unit {
  if kind >= @model.DECL_ALIAS_CORE_OFFSET {
    out.write_byte(@model.SORT_CORE)
    out.write_byte(kind - @model.DECL_ALIAS_CORE_OFFSET)
  } else {
    out.write_byte(kind)
  }
}

///|
fn write_name_attribute(
  out : @binary.Writer,
  attr : @model.NameAttribute,
) -> Unit {
  match attr {
    Implements(blob) => {
      out.write_byte(@model.NAME_ATTR_IMPLEMENTS)
      out.write_u32(blob.length())
      out.write_bytes(blob)
    }
    VersionSuffix(blob) => {
      out.write_byte(@model.NAME_ATTR_VERSION_SUFFIX)
      out.write_u32(blob.length())
      out.write_bytes(blob)
    }
    ExternalId(blob) => {
      out.write_byte(@model.NAME_ATTR_EXTERNAL_ID)
      out.write_u32(blob.length())
      out.write_bytes(blob)
    }
  }
}

///|
fn write_annotated_str_name(
  out : @binary.Writer,
  name : String,
  attributes : ArrayView[@model.NameAttribute],
) -> Unit {
  if attributes.is_empty() {
    out.write_byte(@model.EXTERN_NAME_PLAIN)
    out.write_name(name)
  } else {
    out.write_byte(@model.EXTERN_NAME_ATTRIBUTED)
    out.write_name(name)
    out.write_u32(attributes.length())
    for attr in attributes {
      write_name_attribute(out, attr)
    }
  }
}

///|
fn write_annotated_blob_name(
  out : @binary.Writer,
  name : BytesView,
  attributes : ArrayView[@model.NameAttribute],
) -> Unit {
  if attributes.is_empty() {
    out.write_byte(@model.EXTERN_NAME_PLAIN)
    out.write_u32(name.length())
    out.write_bytes(name)
  } else {
    out.write_byte(@model.EXTERN_NAME_ATTRIBUTED)
    out.write_u32(name.length())
    out.write_bytes(name)
    out.write_u32(attributes.length())
    for attr in attributes {
      write_name_attribute(out, attr)
    }
  }
}

///|
fn write_valtype(out : @binary.Writer, vt : @model.ValType) -> Unit {
  match vt {
    Prim(p) => out.write_byte(p.opcode())
    TypeIdx(idx) =>
      out.write_s64(
        idx.reinterpret_as_uint().to_uint64().reinterpret_as_int64(),
      )
  }
}

///|
fn write_optional_valtype(out : @binary.Writer, vt : @model.ValType?) -> Unit {
  match vt {
    None => out.write_byte(0x00)
    Some(v) => {
      out.write_byte(0x01)
      write_valtype(out, v)
    }
  }
}

///|
fn write_resultlist(out : @binary.Writer, result : @model.ValType?) -> Unit {
  match result {
    Some(v) => {
      out.write_byte(@model.RESULTLIST_SINGLE)
      write_valtype(out, v)
    }
    None => {
      out.write_byte(@model.RESULTLIST_EMPTY)
      out.write_byte(0x00)
    }
  }
}

///|
fn write_functype(out : @binary.Writer, ft : @model.FuncType) -> Unit {
  out.write_byte(
    if ft.is_async {
      @model.TYPE_ASYNC_FUNC
    } else {
      @model.TYPE_FUNC
    },
  )
  out.write_u32(ft.params.length())
  for p in ft.params {
    out.write_name(p.label)
    write_valtype(out, p.ty)
  }
  write_resultlist(out, ft.result)
}

///|
fn write_typebound(out : @binary.Writer, bound : @model.TypeBound) -> Unit {
  match bound {
    Eq(idx) => {
      out.write_byte(@model.TYPE_BOUND_EQ)
      out.write_u32(idx)
    }
    SubResource => out.write_byte(@model.TYPE_BOUND_SUB_RESOURCE)
  }
}

///|
fn write_valuebound(out : @binary.Writer, bound : @model.ValueBound) -> Unit {
  match bound {
    Eq(idx) => {
      out.write_byte(@model.VALUE_BOUND_EQ)
      out.write_u32(idx)
    }
    Type(vt) => {
      out.write_byte(@model.VALUE_BOUND_TYPE)
      write_valtype(out, vt)
    }
  }
}

///|
fn write_externdesc(out : @binary.Writer, desc : @model.ExternDesc) -> Unit {
  match desc {
    CoreModuleType(idx) => {
      out.write_byte(@model.SORT_CORE)
      out.write_byte(@model.CORE_SORT_MODULE)
      out.write_u32(idx)
    }
    FuncType(idx) => {
      out.write_byte(@model.SORT_FUNC)
      out.write_u32(idx)
    }
    Value(bound) => {
      out.write_byte(@model.SORT_VALUE)
      write_valuebound(out, bound)
    }
    Type(bound) => {
      out.write_byte(@model.SORT_TYPE)
      write_typebound(out, bound)
    }
    ComponentType(idx) => {
      out.write_byte(@model.SORT_COMPONENT)
      out.write_u32(idx)
    }
    InstanceType(idx) => {
      out.write_byte(@model.SORT_INSTANCE)
      out.write_u32(idx)
    }
  }
}

///|
fn write_component_decl(
  out : @binary.Writer,
  decl : @model.ComponentDecl,
) -> Unit {
  match decl {
    CoreType(bytes) => {
      out.write_byte(@model.DECL_CORE_TYPE)
      out.write_bytes(bytes)
    }
    Type(td) => {
      out.write_byte(@model.DECL_TYPE)
      write_typedef(out, td)
    }
    AliasInstanceExport(kind, inst_idx, name) => {
      out.write_byte(@model.DECL_ALIAS)
      write_decl_alias_kind(out, kind)
      out.write_byte(@model.ALIAS_TARGET_EXPORT)
      out.write_u32(inst_idx)
      out.write_name(name)
    }
    AliasOuter(kind, count, idx) => {
      out.write_byte(@model.DECL_ALIAS)
      write_decl_alias_kind(out, kind)
      out.write_byte(@model.ALIAS_TARGET_OUTER)
      out.write_u32(count)
      out.write_u32(idx)
    }
    Import(name, attrs, desc) => {
      out.write_byte(@model.DECL_IMPORT)
      write_annotated_str_name(out, name, attrs)
      write_externdesc(out, desc)
    }
    Export(name, attrs, desc) => {
      out.write_byte(@model.DECL_EXPORT)
      write_annotated_str_name(out, name, attrs)
      write_externdesc(out, desc)
    }
  }
}

///|
fn write_instance_decl(
  out : @binary.Writer,
  decl : @model.InstanceDecl,
) -> Unit {
  match decl {
    CoreType(bytes) => {
      out.write_byte(@model.DECL_CORE_TYPE)
      out.write_bytes(bytes)
    }
    Type(td) => {
      out.write_byte(@model.DECL_TYPE)
      write_typedef(out, td)
    }
    AliasInstanceExport(kind, inst_idx, name) => {
      out.write_byte(@model.DECL_ALIAS)
      write_decl_alias_kind(out, kind)
      out.write_byte(@model.ALIAS_TARGET_EXPORT)
      out.write_u32(inst_idx)
      out.write_name(name)
    }
    AliasOuter(kind, count, idx) => {
      out.write_byte(@model.DECL_ALIAS)
      write_decl_alias_kind(out, kind)
      out.write_byte(@model.ALIAS_TARGET_OUTER)
      out.write_u32(count)
      out.write_u32(idx)
    }
    Export(name, attrs, desc) => {
      out.write_byte(@model.DECL_EXPORT)
      write_annotated_str_name(out, name, attrs)
      write_externdesc(out, desc)
    }
  }
}

///|
fn write_typedef(out : @binary.Writer, td : @model.TypeDef) -> Unit {
  match td {
    DefValType(p) => out.write_byte(p.opcode())
    FuncType(ft) => write_functype(out, ft)
    List(t) => {
      out.write_byte(@model.TYPE_LIST)
      write_valtype(out, t)
    }
    FixedList(t, len) => {
      out.write_byte(@model.TYPE_FIXED_LIST)
      write_valtype(out, t)
      out.write_u32(len)
    }
    MapType(k, v) => {
      out.write_byte(@model.TYPE_MAP)
      write_valtype(out, k)
      write_valtype(out, v)
    }
    Record(fields) => {
      out.write_byte(@model.TYPE_RECORD)
      out.write_u32(fields.length())
      for f in fields {
        out.write_name(f.label)
        write_valtype(out, f.ty)
      }
    }
    Variant(cases) => {
      out.write_byte(@model.TYPE_VARIANT)
      out.write_u32(cases.length())
      for c in cases {
        out.write_name(c.label)
        write_optional_valtype(out, c.ty)
        match c.refines {
          None => out.write_byte(0x00)
          Some(r) => {
            out.write_byte(0x01)
            out.write_u32(r)
          }
        }
      }
    }
    Tuple(items) => {
      out.write_byte(@model.TYPE_TUPLE)
      out.write_u32(items.length())
      for t in items {
        write_valtype(out, t)
      }
    }
    Flags(names) => {
      out.write_byte(@model.TYPE_FLAGS)
      out.write_u32(names.length())
      for n in names {
        out.write_name(n)
      }
    }
    Enum(names) => {
      out.write_byte(@model.TYPE_ENUM)
      out.write_u32(names.length())
      for n in names {
        out.write_name(n)
      }
    }
    Option(t) => {
      out.write_byte(@model.TYPE_OPTION)
      write_valtype(out, t)
    }
    Result(ok, err) => {
      out.write_byte(@model.TYPE_RESULT)
      write_optional_valtype(out, ok)
      write_optional_valtype(out, err)
    }
    Own(idx) => {
      out.write_byte(@model.TYPE_OWN)
      out.write_u32(idx)
    }
    Borrow(idx) => {
      out.write_byte(@model.TYPE_BORROW)
      out.write_u32(idx)
    }
    Stream(t) => {
      out.write_byte(@model.TYPE_STREAM)
      write_optional_valtype(out, t)
    }
    Future(t) => {
      out.write_byte(@model.TYPE_FUTURE)
      write_optional_valtype(out, t)
    }
    ResourceType(_id, rep, dtor, _kind) => {
      out.write_byte(@model.TYPE_RESOURCE)
      out.write_byte(rep)
      match dtor {
        None => out.write_byte(0x00)
        Some(d) => {
          out.write_byte(0x01)
          out.write_u32(d)
        }
      }
    }
    ComponentType(decls) => {
      out.write_byte(@model.TYPE_COMPONENT)
      out.write_u32(decls.length())
      for d in decls {
        write_component_decl(out, d)
      }
    }
    InstanceTypeEmpty => {
      out.write_byte(@model.TYPE_INSTANCE)
      out.write_u32(0)
    }
    InstanceType(decls) => {
      out.write_byte(@model.TYPE_INSTANCE)
      out.write_u32(decls.length())
      for d in decls {
        write_instance_decl(out, d)
      }
    }
  }
}

///|
pub fn encode_typedef(td : @model.TypeDef) -> Bytes {
  let out = @binary.Writer()
  write_typedef(out, td)
  out.to_bytes()
}
