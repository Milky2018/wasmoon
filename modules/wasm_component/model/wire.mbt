///|
/// Binary format constants and wire helpers for the WebAssembly Component Model.

///|
pub const COMPONENT_VERSION : Int32 = 0x0d

///|
pub const COMPONENT_LAYER : Int32 = 0x01

///|
pub const CORE_MODULE_VERSION : Int32 = 0x01

///|
pub const CORE_MODULE_LAYER : Int32 = 0x00

///|
pub const SECTION_CUSTOM : Int32 = 0

///|
pub const SECTION_CORE_MODULE : Int32 = 1

///|
pub const SECTION_CORE_INSTANCE : Int32 = 2

///|
pub const SECTION_CORE_TYPE : Int32 = 3

///|
pub const SECTION_COMPONENT : Int32 = 4

///|
pub const SECTION_INSTANCE : Int32 = 5

///|
pub const SECTION_ALIAS : Int32 = 6

///|
pub const SECTION_TYPE : Int32 = 7

///|
pub const SECTION_CANON : Int32 = 8

///|
pub const SECTION_START : Int32 = 9

///|
pub const SECTION_IMPORT : Int32 = 10

///|
pub const SECTION_EXPORT : Int32 = 11

///|
pub const SECTION_VALUE : Int32 = 12

///|
pub const SORT_CORE : Int32 = 0x00

///|
pub const SORT_FUNC : Int32 = 0x01

///|
pub const SORT_VALUE : Int32 = 0x02

///|
pub const SORT_TYPE : Int32 = 0x03

///|
pub const SORT_COMPONENT : Int32 = 0x04

///|
pub const SORT_INSTANCE : Int32 = 0x05

///|
pub const CORE_SORT_FUNC : Int32 = 0x00

///|
pub const CORE_SORT_TABLE : Int32 = 0x01

///|
pub const CORE_SORT_MEMORY : Int32 = 0x02

///|
pub const CORE_SORT_GLOBAL : Int32 = 0x03

///|
pub const CORE_SORT_TAG : Int32 = 0x04

///|
/// Legacy non-standard core sort tag accepted for inline core type export/alias compatibility.
pub const CORE_SORT_TYPE_LEGACY : Int32 = 0x05

///|
pub const CORE_SORT_TYPE : Int32 = 0x10

///|
pub const CORE_SORT_MODULE : Int32 = 0x11

///|
pub const CORE_SORT_INSTANCE : Int32 = 0x12

///|
/// Synthetic offset used by `ComponentDecl`/`InstanceDecl` alias `kind` fields
/// to distinguish core sorts (`0x100 + core_sort`) from component sorts (`0x01..0x05`).
pub const DECL_ALIAS_CORE_OFFSET : Int32 = 0x100

///|
pub const TYPE_RESOURCE : Int32 = 0x3f

///|
pub const TYPE_FUNC : Int32 = 0x40

///|
pub const TYPE_COMPONENT : Int32 = 0x41

///|
pub const TYPE_INSTANCE : Int32 = 0x42

///|
pub const TYPE_ASYNC_FUNC : Int32 = 0x43

///|
pub const TYPE_MAP : Int32 = 0x63

///|
pub const TYPE_ERROR_CONTEXT : Int32 = 0x64

///|
pub const TYPE_FUTURE : Int32 = 0x65

///|
pub const TYPE_STREAM : Int32 = 0x66

///|
pub const TYPE_FIXED_LIST : Int32 = 0x67

///|
pub const TYPE_BORROW : Int32 = 0x68

///|
pub const TYPE_OWN : Int32 = 0x69

///|
pub const TYPE_RESULT : Int32 = 0x6a

///|
pub const TYPE_OPTION : Int32 = 0x6b

///|
pub const TYPE_ENUM : Int32 = 0x6d

///|
pub const TYPE_FLAGS : Int32 = 0x6e

///|
pub const TYPE_TUPLE : Int32 = 0x6f

///|
pub const TYPE_LIST : Int32 = 0x70

///|
pub const TYPE_VARIANT : Int32 = 0x71

///|
pub const TYPE_RECORD : Int32 = 0x72

///|
pub const PRIM_BOOL : Int32 = 0x7f

///|
pub const PRIM_S8 : Int32 = 0x7e

///|
pub const PRIM_U8 : Int32 = 0x7d

///|
pub const PRIM_S16 : Int32 = 0x7c

///|
pub const PRIM_U16 : Int32 = 0x7b

///|
pub const PRIM_S32 : Int32 = 0x7a

///|
pub const PRIM_U32 : Int32 = 0x79

///|
pub const PRIM_S64 : Int32 = 0x78

///|
pub const PRIM_U64 : Int32 = 0x77

///|
pub const PRIM_F32 : Int32 = 0x76

///|
pub const PRIM_F64 : Int32 = 0x75

///|
pub const PRIM_CHAR : Int32 = 0x74

///|
pub const PRIM_STRING : Int32 = 0x73

///|
pub const RESULTLIST_SINGLE : Int32 = 0x00

///|
pub const RESULTLIST_EMPTY : Int32 = 0x01

///|
pub const DECL_CORE_TYPE : Int32 = 0x00

///|
pub const DECL_TYPE : Int32 = 0x01

///|
pub const DECL_ALIAS : Int32 = 0x02

///|
pub const DECL_IMPORT : Int32 = 0x03

///|
pub const DECL_EXPORT : Int32 = 0x04

///|
pub const ALIAS_TARGET_EXPORT : Int32 = 0x00

///|
pub const ALIAS_TARGET_CORE_EXPORT : Int32 = 0x01

///|
pub const ALIAS_TARGET_OUTER : Int32 = 0x02

///|
pub const INSTANCE_EXPR_INSTANTIATE : Int32 = 0x00

///|
pub const INSTANCE_EXPR_INLINE_EXPORTS : Int32 = 0x01

///|
pub const EXTERN_NAME_PLAIN : Int32 = 0x00

///|
pub const EXTERN_NAME_INTERFACE_LEGACY : Int32 = 0x01

///|
pub const EXTERN_NAME_ATTRIBUTED : Int32 = 0x02

///|
pub const NAME_ATTR_IMPLEMENTS : Int32 = 0x00

///|
pub const NAME_ATTR_VERSION_SUFFIX : Int32 = 0x01

///|
pub const NAME_ATTR_EXTERNAL_ID : Int32 = 0x02

///|
pub const TYPE_BOUND_EQ : Int32 = 0x00

///|
pub const TYPE_BOUND_SUB_RESOURCE : Int32 = 0x01

///|
pub const VALUE_BOUND_EQ : Int32 = 0x00

///|
pub const VALUE_BOUND_TYPE : Int32 = 0x01

///|
pub const CANON_OPT_UTF8 : Int32 = 0x00

///|
pub const CANON_OPT_UTF16 : Int32 = 0x01

///|
pub const CANON_OPT_LATIN1_UTF16 : Int32 = 0x02

///|
pub const CANON_OPT_MEMORY : Int32 = 0x03

///|
pub const CANON_OPT_REALLOC : Int32 = 0x04

///|
pub const CANON_OPT_POST_RETURN : Int32 = 0x05

///|
pub const CANON_OPT_ASYNC : Int32 = 0x06

///|
pub const CANON_OPT_CALLBACK : Int32 = 0x07

///|
pub const CANON_OPT_CORE_TYPE : Int32 = 0x08

///|
pub const CANON_OPT_GC : Int32 = 0x09

///|
pub const CANON_LIFT : Int32 = 0x00

///|
pub const CANON_LOWER : Int32 = 0x01

///|
pub const CANON_RESOURCE_NEW : Int32 = 0x02

///|
pub const CANON_RESOURCE_DROP : Int32 = 0x03

///|
pub const CANON_RESOURCE_REP : Int32 = 0x04

///|
pub const CANON_TASK_CANCEL : Int32 = 0x05

///|
pub const CANON_SUBTASK_CANCEL : Int32 = 0x06

///|
pub const CANON_TASK_RETURN : Int32 = 0x09

///|
pub const CANON_CONTEXT_GET : Int32 = 0x0a

///|
pub const CANON_CONTEXT_SET : Int32 = 0x0b

///|
pub const CANON_THREAD_YIELD : Int32 = 0x0c

///|
pub const CANON_SUBTASK_DROP : Int32 = 0x0d

///|
pub const CANON_STREAM_NEW : Int32 = 0x0e

///|
pub const CANON_STREAM_READ : Int32 = 0x0f

///|
pub const CANON_STREAM_WRITE : Int32 = 0x10

///|
pub const CANON_STREAM_CANCEL_READ : Int32 = 0x11

///|
pub const CANON_STREAM_CANCEL_WRITE : Int32 = 0x12

///|
pub const CANON_STREAM_DROP_READABLE : Int32 = 0x13

///|
pub const CANON_STREAM_DROP_WRITABLE : Int32 = 0x14

///|
pub const CANON_FUTURE_NEW : Int32 = 0x15

///|
pub const CANON_FUTURE_READ : Int32 = 0x16

///|
pub const CANON_FUTURE_WRITE : Int32 = 0x17

///|
pub const CANON_FUTURE_CANCEL_READ : Int32 = 0x18

///|
pub const CANON_FUTURE_CANCEL_WRITE : Int32 = 0x19

///|
pub const CANON_FUTURE_DROP_READABLE : Int32 = 0x1a

///|
pub const CANON_FUTURE_DROP_WRITABLE : Int32 = 0x1b

///|
pub const CANON_ERROR_CONTEXT_NEW : Int32 = 0x1c

///|
pub const CANON_ERROR_CONTEXT_DEBUG_MESSAGE : Int32 = 0x1d

///|
pub const CANON_ERROR_CONTEXT_DROP : Int32 = 0x1e

///|
pub const CANON_WAITABLE_SET_NEW : Int32 = 0x1f

///|
pub const CANON_WAITABLE_SET_WAIT : Int32 = 0x20

///|
pub const CANON_WAITABLE_SET_POLL : Int32 = 0x21

///|
pub const CANON_WAITABLE_SET_DROP : Int32 = 0x22

///|
pub const CANON_WAITABLE_JOIN : Int32 = 0x23

///|
pub const CANON_BACKPRESSURE_INC : Int32 = 0x24

///|
pub const CANON_BACKPRESSURE_DEC : Int32 = 0x25

///|
pub const CANON_THREAD_INDEX : Int32 = 0x26

///|
pub const CANON_THREAD_NEW_INDIRECT : Int32 = 0x27

///|
pub const CANON_THREAD_RESUME_LATER : Int32 = 0x28

///|
pub const CANON_THREAD_SUSPEND : Int32 = 0x29

///|
pub const CANON_THREAD_SUSPEND_THEN_RESUME : Int32 = 0x2a

///|
pub const CANON_THREAD_YIELD_THEN_RESUME : Int32 = 0x2b

///|
pub const CANON_THREAD_SUSPEND_THEN_PROMOTE : Int32 = 0x2c

///|
pub const CANON_THREAD_YIELD_THEN_PROMOTE : Int32 = 0x2d

///|
pub const CORE_TYPE_SUB_OPEN : Int32 = 0x00

///|
pub const CORE_TYPE_MODULE : Int32 = 0x50

///|
pub const CORE_TYPE_FUNC : Int32 = 0x60

///|
pub const CORE_TYPE_REF_NULL : Int32 = 0x63

///|
pub const CORE_TYPE_REF : Int32 = 0x64

///|
pub const CORE_VALTYPE_EXTERNREF : Int32 = 0x6f

///|
pub const CORE_VALTYPE_FUNCREF : Int32 = 0x70

///|
pub const CORE_VALTYPE_V128 : Int32 = 0x7b

///|
pub const CORE_VALTYPE_F64 : Int32 = 0x7c

///|
pub const CORE_VALTYPE_F32 : Int32 = 0x7d

///|
pub const CORE_VALTYPE_I64 : Int32 = 0x7e

///|
pub const CORE_VALTYPE_I32 : Int32 = 0x7f

///|
pub const CORE_MODULE_DECL_IMPORT : Int32 = 0x00

///|
pub const CORE_MODULE_DECL_TYPE : Int32 = 0x01

///|
pub const CORE_MODULE_DECL_ALIAS : Int32 = 0x02

///|
pub const CORE_MODULE_DECL_EXPORT : Int32 = 0x03

///|
pub const CORE_MODULE_ALIAS_OUTER : Int32 = 0x01

///|
pub fn PrimValType::opcode(self : PrimValType) -> Int32 {
  match self {
    Bool => PRIM_BOOL
    S8 => PRIM_S8
    U8 => PRIM_U8
    S16 => PRIM_S16
    U16 => PRIM_U16
    S32 => PRIM_S32
    U32 => PRIM_U32
    S64 => PRIM_S64
    U64 => PRIM_U64
    F32 => PRIM_F32
    F64 => PRIM_F64
    Char => PRIM_CHAR
    String => PRIM_STRING
    ErrorContext => TYPE_ERROR_CONTEXT
  }
}

///|
pub fn PrimValType::from_opcode(op : Int32) -> PrimValType? {
  if op == PRIM_BOOL {
    Some(Bool)
  } else if op == PRIM_S8 {
    Some(S8)
  } else if op == PRIM_U8 {
    Some(U8)
  } else if op == PRIM_S16 {
    Some(S16)
  } else if op == PRIM_U16 {
    Some(U16)
  } else if op == PRIM_S32 {
    Some(S32)
  } else if op == PRIM_U32 {
    Some(U32)
  } else if op == PRIM_S64 {
    Some(S64)
  } else if op == PRIM_U64 {
    Some(U64)
  } else if op == PRIM_F32 {
    Some(F32)
  } else if op == PRIM_F64 {
    Some(F64)
  } else if op == PRIM_CHAR {
    Some(Char)
  } else if op == PRIM_STRING {
    Some(String)
  } else if op == TYPE_ERROR_CONTEXT {
    Some(ErrorContext)
  } else {
    None
  }
}

///|
pub fn PrimValType::name(self : PrimValType) -> String {
  match self {
    Bool => "bool"
    S8 => "s8"
    U8 => "u8"
    S16 => "s16"
    U16 => "u16"
    S32 => "s32"
    U32 => "u32"
    S64 => "s64"
    U64 => "u64"
    F32 => "f32"
    F64 => "f64"
    Char => "char"
    String => "string"
    ErrorContext => "error-context"
  }
}

///|
pub fn PrimValType::from_name(name : String) -> PrimValType? {
  match name {
    "bool" => Some(Bool)
    "s8" => Some(S8)
    "u8" => Some(U8)
    "s16" => Some(S16)
    "u16" => Some(U16)
    "s32" => Some(S32)
    "u32" => Some(U32)
    "s64" => Some(S64)
    "u64" => Some(U64)
    "f32" => Some(F32)
    "f64" => Some(F64)
    "char" => Some(Char)
    "string" => Some(String)
    "error-context" => Some(ErrorContext)
    _ => None
  }
}

///|
pub fn Sort::to_decl_alias_kind(self : Sort) -> Int32 {
  match self {
    Core(core_sort) => DECL_ALIAS_CORE_OFFSET + core_sort
    Func => SORT_FUNC
    Value => SORT_VALUE
    Type => SORT_TYPE
    Component => SORT_COMPONENT
    Instance => SORT_INSTANCE
  }
}

///|
pub fn Sort::from_decl_alias_kind(kind : Int32) -> Sort? {
  if kind >= DECL_ALIAS_CORE_OFFSET {
    Some(Core(kind - DECL_ALIAS_CORE_OFFSET))
  } else if kind == SORT_FUNC {
    Some(Func)
  } else if kind == SORT_VALUE {
    Some(Value)
  } else if kind == SORT_TYPE {
    Some(Type)
  } else if kind == SORT_COMPONENT {
    Some(Component)
  } else if kind == SORT_INSTANCE {
    Some(Instance)
  } else {
    None
  }
}
