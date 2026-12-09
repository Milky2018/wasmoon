///|
/// Section-level and whole-component binary encoders.

///|
pub fn write_preamble(out : @binary.Writer) -> Unit {
  out.write_bytes(b"\x00asm")
  out.write_byte(@model.COMPONENT_VERSION)
  out.write_byte(@model.COMPONENT_VERSION >> 8)
  out.write_byte(@model.COMPONENT_LAYER)
  out.write_byte(@model.COMPONENT_LAYER >> 8)
}

///|
pub fn append_raw_section(
  out : @binary.Writer,
  section_id : Int32,
  payload : BytesView,
) -> Unit {
  out.write_byte(section_id)
  out.write_u32(payload.length())
  out.write_bytes(payload)
}

///|
fn write_core_sortidx_bare(
  out : @binary.Writer,
  sortidx : @model.SortIdx,
) -> Unit {
  let kind = match sortidx.sort {
    Core(k) => k
    Func => @model.CORE_SORT_FUNC
    Value => @model.CORE_SORT_GLOBAL
    Type => @model.CORE_SORT_TYPE
    Component => @model.CORE_SORT_MODULE
    Instance => @model.CORE_SORT_INSTANCE
  }
  out.write_byte(kind)
  out.write_u32(sortidx.idx)
}

///|
fn write_core_instance_decl(
  out : @binary.Writer,
  decl : @model.CoreInstanceDecl,
) -> Unit {
  match decl.expr {
    Instantiate(module_idx, args) => {
      out.write_byte(@model.INSTANCE_EXPR_INSTANTIATE)
      out.write_u32(module_idx)
      out.write_u32(args.length())
      for arg in args {
        out.write_name(arg.name)
        write_core_sortidx_bare(out, arg.sortidx)
      }
    }
    InlineExports(exports) => {
      out.write_byte(@model.INSTANCE_EXPR_INLINE_EXPORTS)
      out.write_u32(exports.length())
      for ex in exports {
        out.write_name(ex.name)
        write_core_sortidx_bare(out, ex.sortidx)
      }
    }
  }
}

///|
fn encode_core_instance_section(
  decls : ArrayView[@model.CoreInstanceDecl],
) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_core_instance_decl(out, d)
  }
  out.to_bytes()
}

///|
fn write_instance_decl_entry(
  out : @binary.Writer,
  inst : @model.Instance,
) -> Unit {
  match inst.expr {
    Instantiate(component_idx, args) => {
      out.write_byte(@model.INSTANCE_EXPR_INSTANTIATE)
      out.write_u32(component_idx)
      out.write_u32(args.length())
      for arg in args {
        out.write_name(arg.name)
        write_sortidx(out, arg.sortidx)
      }
    }
    InlineExports(exports) => {
      out.write_byte(@model.INSTANCE_EXPR_INLINE_EXPORTS)
      out.write_u32(exports.length())
      for ex in exports {
        write_annotated_str_name(out, ex.name, ex.attributes)
        write_sortidx(out, ex.sortidx)
      }
    }
  }
}

///|
fn encode_instance_section(decls : ArrayView[@model.Instance]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_instance_decl_entry(out, d)
  }
  out.to_bytes()
}

///|
fn write_alias_decl(out : @binary.Writer, alias_ : @model.Alias) -> Unit {
  write_sort(out, alias_.sort)
  match alias_.target {
    Export(instance_idx, name) => {
      out.write_byte(@model.ALIAS_TARGET_EXPORT)
      out.write_u32(instance_idx)
      out.write_name(name)
    }
    CoreExport(core_instance_idx, name) => {
      out.write_byte(@model.ALIAS_TARGET_CORE_EXPORT)
      out.write_u32(core_instance_idx)
      out.write_name(name)
    }
    Outer(count, idx) => {
      out.write_byte(@model.ALIAS_TARGET_OUTER)
      out.write_u32(count)
      out.write_u32(idx)
    }
  }
}

///|
fn encode_alias_section(decls : ArrayView[@model.Alias]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_alias_decl(out, d)
  }
  out.to_bytes()
}

///|
fn encode_type_section(decls : ArrayView[@model.TypeDef]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_typedef(out, d)
  }
  out.to_bytes()
}

///|
fn encode_canon_section(decls : ArrayView[@model.Canon]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_canon(out, d)
  }
  out.to_bytes()
}

///|
fn encode_start_section(start : @model.Start) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(start.func_idx)
  out.write_u32(start.args.length())
  for arg in start.args {
    out.write_u32(arg)
  }
  out.write_u32(start.results)
  out.to_bytes()
}

///|
fn encode_versioned_name_bytes(name : Bytes, ver : Bytes) -> Bytes {
  if ver.is_empty() {
    name
  } else {
    name + b"@" + ver
  }
}

///|
fn import_name_bytes(name : @model.ImportName) -> Bytes {
  match name {
    Plain(b) => b
    WithVersion(b, ver) => encode_versioned_name_bytes(b, ver)
  }
}

///|
fn export_name_bytes(name : @model.ExportName) -> Bytes {
  match name {
    Plain(b) => b
    WithVersion(b, ver) => encode_versioned_name_bytes(b, ver)
  }
}

///|
fn write_import_decl(out : @binary.Writer, imp : @model.Import) -> Unit {
  write_annotated_blob_name(out, import_name_bytes(imp.name), imp.attributes)
  write_externdesc(out, imp.desc)
}

///|
fn encode_import_section(decls : ArrayView[@model.Import]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_import_decl(out, d)
  }
  out.to_bytes()
}

///|
fn write_export_decl(out : @binary.Writer, ex : @model.Export) -> Unit {
  write_annotated_blob_name(out, export_name_bytes(ex.name), ex.attributes)
  write_sortidx(out, ex.sortidx)
  match ex.desc {
    None => out.write_byte(0x00)
    Some(desc) => {
      out.write_byte(0x01)
      write_externdesc(out, desc)
    }
  }
}

///|
fn encode_export_section(decls : ArrayView[@model.Export]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_export_decl(out, d)
  }
  out.to_bytes()
}

///|
pub fn append_component_section(
  out : @binary.Writer,
  section : @model.ComponentSection,
) -> Unit {
  match section {
    Custom(payload) => append_raw_section(out, @model.SECTION_CUSTOM, payload)
    CoreModule(payload) =>
      append_raw_section(out, @model.SECTION_CORE_MODULE, payload)
    CoreInstance(decls) =>
      append_raw_section(
        out,
        @model.SECTION_CORE_INSTANCE,
        encode_core_instance_section(decls),
      )
    CoreType(payload) =>
      append_raw_section(out, @model.SECTION_CORE_TYPE, payload)
    Component(nested) =>
      append_raw_section(
        out,
        @model.SECTION_COMPONENT,
        encode_component(nested),
      )
    Instance(decls) =>
      append_raw_section(
        out,
        @model.SECTION_INSTANCE,
        encode_instance_section(decls),
      )
    Alias(decls) =>
      append_raw_section(out, @model.SECTION_ALIAS, encode_alias_section(decls))
    Type(decls) =>
      append_raw_section(out, @model.SECTION_TYPE, encode_type_section(decls))
    Canon(decls) =>
      append_raw_section(out, @model.SECTION_CANON, encode_canon_section(decls))
    Start(start) =>
      append_raw_section(out, @model.SECTION_START, encode_start_section(start))
    Import(decls) =>
      append_raw_section(
        out,
        @model.SECTION_IMPORT,
        encode_import_section(decls),
      )
    Export(decls) =>
      append_raw_section(
        out,
        @model.SECTION_EXPORT,
        encode_export_section(decls),
      )
    Value(payload) => append_raw_section(out, @model.SECTION_VALUE, payload)
    Unknown(id, payload) => append_raw_section(out, id, payload)
  }
}

///|
pub fn encode_component_sections(
  sections : ArrayView[@model.ComponentSection],
) -> Bytes {
  let out = @binary.Writer()
  write_preamble(out)
  for section in sections {
    append_component_section(out, section)
  }
  out.to_bytes()
}

///|
pub fn encode_component(component : @model.Component) -> Bytes {
  encode_component_sections(component.sections)
}
