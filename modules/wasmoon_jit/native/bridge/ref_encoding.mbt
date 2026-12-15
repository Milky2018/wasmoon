///|
pub using @compiler {
  encode_exception_ref,
  is_exception_ref,
  is_null_ref,
  encode_null_ref,
  encode_funcref_idx,
  decode_funcref_idx,
  is_funcref_ptr,
  tag_funcref_ptr,
  untag_funcref_ptr,
  encode_externref,
  decode_externref,
  encode_gc_heap_ref,
  decode_gc_heap_ref,
  decode_heap_ref,
  encode_store_funcref,
  decode_store_funcref,
}

///|
pub const NULL_REF : Int64 = @compiler.NULL_REF

///|
pub const EXTERNREF_TAG : Int64 = @compiler.EXTERNREF_TAG

///|
pub const FUNCREF_TAG : Int64 = @compiler.FUNCREF_TAG

///|
pub const EXCEPTION_REF_TAG : Int64 = @compiler.EXCEPTION_REF_TAG
