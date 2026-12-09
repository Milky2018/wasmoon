///|
/// Structured Core WebAssembly type definitions and binary encoders for
/// Component Model Section 3 (`core:type`) and inline core type declarations.

///|
#derive(Debug, Eq)
pub(all) enum CoreHeapType {
  Concrete(Int32)
  Func
  Extern
  Any
  Eq
  I31
  Struct
  Array
  Exn
  None_
  NoExtern
  NoFunc
  NoExn
}

///|
#derive(Debug, Eq)
pub(all) enum CoreValType {
  I32
  I64
  F32
  F64
  V128
  FuncRef
  ExternRef
  Ref(Bool, CoreHeapType)
}

///|
#derive(Debug, Eq)
pub(all) struct CoreFuncType {
  params : Array[CoreValType]
  results : Array[CoreValType]
}

///|
#derive(Debug, Eq)
pub(all) struct CoreLimits {
  min : Int32
  max : Int32?
  is_shared : Bool
  is_64 : Bool
}

///|
#derive(Debug, Eq)
pub(all) enum CoreExternDesc {
  Func(Int32)
  Table(CoreValType, CoreLimits)
  Memory(CoreLimits)
  Global(CoreValType, Bool)
  Tag(Int32)
}

///|
#derive(Debug, Eq)
pub(all) enum CoreStorageType {
  Val(CoreValType)
  I8
  I16
}

///|
#derive(Debug, Eq)
pub(all) struct CoreFieldType {
  storage : CoreStorageType
  mutable : Bool
}

///|
#derive(Debug, Eq)
pub(all) enum CoreCompositeType {
  Func(CoreFuncType)
  Struct(Array[CoreFieldType])
  Array(CoreFieldType)
}

///|
#derive(Debug, Eq)
pub(all) struct CoreSubType {
  final_ : Bool
  supertypes : Array[Int32]
  composite : CoreCompositeType
}

///|
#derive(Debug, Eq)
pub(all) enum CoreModuleTypeDecl {
  Import(String, String, CoreExternDesc)
  Type(CoreFuncType)
  SubType(CoreSubType)
  Rec(Array[CoreSubType])
  OuterCoreTypeAlias(Int32, Int32)
  Export(String, CoreExternDesc)
}

///|
#derive(Debug, Eq)
pub(all) enum CoreTypeDef {
  Func(CoreFuncType)
  Sub(CoreSubType)
  Rec(Array[CoreSubType])
  Module(Array[CoreModuleTypeDecl])
}

///|
fn core_heap_type_sleb(ht : CoreHeapType) -> Int32 {
  match ht {
    Concrete(idx) => idx
    Func => -16
    Extern => -17
    Any => -18
    Eq => -19
    I31 => -20
    Struct => -21
    Array => -22
    Exn => -23
    None_ => -15
    NoExtern => -14
    NoFunc => -13
    NoExn => -12
  }
}

///|
fn write_core_valtype(out : @binary.Writer, vt : CoreValType) -> Unit {
  match vt {
    I32 => out.write_byte(@model.CORE_VALTYPE_I32)
    I64 => out.write_byte(@model.CORE_VALTYPE_I64)
    F32 => out.write_byte(@model.CORE_VALTYPE_F32)
    F64 => out.write_byte(@model.CORE_VALTYPE_F64)
    V128 => out.write_byte(@model.CORE_VALTYPE_V128)
    FuncRef => out.write_byte(@model.CORE_VALTYPE_FUNCREF)
    ExternRef => out.write_byte(@model.CORE_VALTYPE_EXTERNREF)
    Ref(nullable, ht) => {
      out.write_byte(
        if nullable {
          @model.CORE_TYPE_REF_NULL
        } else {
          @model.CORE_TYPE_REF
        },
      )
      match ht {
        Concrete(idx) =>
          out.write_s64(
            idx.reinterpret_as_uint().to_uint64().reinterpret_as_int64(),
          )
        _ => out.write_s32(core_heap_type_sleb(ht))
      }
    }
  }
}

///|
fn write_core_functype(out : @binary.Writer, ft : CoreFuncType) -> Unit {
  out.write_byte(@model.CORE_TYPE_FUNC)
  out.write_u32(ft.params.length())
  for p in ft.params {
    write_core_valtype(out, p)
  }
  out.write_u32(ft.results.length())
  for r in ft.results {
    write_core_valtype(out, r)
  }
}

///|
fn write_core_limits(out : @binary.Writer, limits : CoreLimits) -> Unit {
  let mut flags = 0
  if limits.max is Some(_) {
    flags = flags | 0x01
  }
  if limits.is_shared {
    flags = flags | 0x02
  }
  if limits.is_64 {
    flags = flags | 0x04
  }
  out.write_byte(flags)
  out.write_u32(limits.min)
  match limits.max {
    Some(max) => out.write_u32(max)
    None => ()
  }
}

///|
fn write_core_externdesc(out : @binary.Writer, desc : CoreExternDesc) -> Unit {
  match desc {
    Func(type_idx) => {
      out.write_byte(@model.CORE_SORT_FUNC)
      out.write_u32(type_idx)
    }
    Table(elem_ty, limits) => {
      out.write_byte(@model.CORE_SORT_TABLE)
      write_core_valtype(out, elem_ty)
      write_core_limits(out, limits)
    }
    Memory(limits) => {
      out.write_byte(@model.CORE_SORT_MEMORY)
      write_core_limits(out, limits)
    }
    Global(vt, mutable) => {
      out.write_byte(@model.CORE_SORT_GLOBAL)
      write_core_valtype(out, vt)
      out.write_byte(if mutable { 0x01 } else { 0x00 })
    }
    Tag(type_idx) => {
      out.write_byte(@model.CORE_SORT_TAG)
      // Tag attribute byte (always 0x00 for exception tags in WebAssembly).
      out.write_byte(0x00)
      out.write_u32(type_idx)
    }
  }
}

///|
fn write_core_fieldtype(out : @binary.Writer, field : CoreFieldType) -> Unit {
  match field.storage {
    Val(vt) => write_core_valtype(out, vt)
    I8 => out.write_byte(0x78)
    I16 => out.write_byte(0x77)
  }
  out.write_byte(if field.mutable { 0x01 } else { 0x00 })
}

///|
fn write_core_composite_type(
  out : @binary.Writer,
  composite : CoreCompositeType,
) -> Unit {
  match composite {
    Func(ft) => write_core_functype(out, ft)
    Struct(fields) => {
      out.write_byte(0x5f)
      out.write_u32(fields.length())
      for field in fields {
        write_core_fieldtype(out, field)
      }
    }
    Array(elem) => {
      out.write_byte(0x5e)
      write_core_fieldtype(out, elem)
    }
  }
}

///|
fn write_core_subtype(
  out : @binary.Writer,
  st : CoreSubType,
  component_top_level~ : Bool,
) -> Unit {
  if st.final_ && st.supertypes.is_empty() {
    write_core_composite_type(out, st.composite)
    return
  }
  if st.final_ {
    out.write_byte(0x4f)
  } else {
    if component_top_level {
      out.write_byte(0x00)
    }
    out.write_byte(0x50)
  }
  out.write_u32(st.supertypes.length())
  for sup in st.supertypes {
    out.write_u32(sup)
  }
  write_core_composite_type(out, st.composite)
}

///|
fn write_core_module_type_decl(
  out : @binary.Writer,
  decl : CoreModuleTypeDecl,
) -> Unit {
  match decl {
    Import(mod_name, item_name, desc) => {
      out.write_byte(@model.CORE_MODULE_DECL_IMPORT)
      out.write_name(mod_name)
      out.write_name(item_name)
      write_core_externdesc(out, desc)
    }
    Type(ft) => {
      out.write_byte(@model.CORE_MODULE_DECL_TYPE)
      write_core_functype(out, ft)
    }
    SubType(st) => {
      out.write_byte(@model.CORE_MODULE_DECL_TYPE)
      write_core_subtype(out, st, component_top_level=false)
    }
    Rec(subtypes) => {
      out.write_byte(@model.CORE_MODULE_DECL_TYPE)
      out.write_byte(0x4e)
      out.write_u32(subtypes.length())
      for st in subtypes {
        write_core_subtype(out, st, component_top_level=false)
      }
    }
    OuterCoreTypeAlias(count, idx) => {
      out.write_byte(@model.CORE_MODULE_DECL_ALIAS)
      out.write_byte(@model.CORE_SORT_TYPE)
      out.write_byte(@model.CORE_MODULE_ALIAS_OUTER)
      out.write_u32(count)
      out.write_u32(idx)
    }
    Export(name, desc) => {
      out.write_byte(@model.CORE_MODULE_DECL_EXPORT)
      out.write_name(name)
      write_core_externdesc(out, desc)
    }
  }
}

///|
fn write_core_typedef(out : @binary.Writer, td : CoreTypeDef) -> Unit {
  match td {
    Func(ft) => write_core_functype(out, ft)
    Sub(st) => write_core_subtype(out, st, component_top_level=true)
    Rec(subtypes) => {
      out.write_byte(0x4e)
      out.write_u32(subtypes.length())
      for st in subtypes {
        write_core_subtype(out, st, component_top_level=false)
      }
    }
    Module(decls) => {
      out.write_byte(@model.CORE_TYPE_MODULE)
      out.write_u32(decls.length())
      for d in decls {
        write_core_module_type_decl(out, d)
      }
    }
  }
}

///|
pub fn encode_core_typedef(td : CoreTypeDef) -> Bytes {
  let out = @binary.Writer()
  write_core_typedef(out, td)
  out.to_bytes()
}

///|
pub fn encode_core_type_section(decls : ArrayView[CoreTypeDef]) -> Bytes {
  let out = @binary.Writer()
  out.write_u32(decls.length())
  for d in decls {
    write_core_typedef(out, d)
  }
  out.to_bytes()
}
