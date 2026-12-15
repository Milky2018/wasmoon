/// Reference encoding helpers for JIT/runtime interop.
///
/// There are multiple representations used for references:
/// - Raw lowered values: null = 0
/// - Funcref (index form): raw = -(func_idx + 1)  (so -1 is func_idx 0, not null)
/// - Funcref (pointer form): raw = func_ptr | FUNCREF_TAG
/// - Externref: raw = EXTERNREF_TAG | (host_idx << 1)
/// - GC refs: raw = (heap_idx0 + 1) << 1
/// - i31: raw = (value << 1) | 1

///|
/// Null reference value in the lowered reference representation.
pub const NULL_REF : Int64 = 0L

///|
/// Tag for externref values: bit 62 set.
pub const EXTERNREF_TAG : Int64 = 0x4000000000000000L

///|
/// Tag for funcref pointer values: bit 61 set.
pub const FUNCREF_TAG : Int64 = 0x2000000000000000L

///|
/// Native exception handles have their own tag, distinct from odd i31 words.
pub const EXCEPTION_REF_TAG : Int64 = 0x1000000000000000L

///|
pub fn encode_exception_ref(index : Int32) -> Int64 {
  EXCEPTION_REF_TAG | (index.to_int64() << 1) | 1L
}

///|
pub fn is_exception_ref(raw : Int64) -> Bool {
  raw > 0L && (raw & 0x7000000000000000L) == EXCEPTION_REF_TAG
}

///|
pub fn is_null_ref(raw : Int64) -> Bool {
  raw == NULL_REF
}

///|
pub fn encode_null_ref() -> Int64 {
  NULL_REF
}

///|
pub fn encode_funcref_idx(func_idx : Int32) -> Int64 {
  -(func_idx.to_int64() + 1L)
}

///|
pub fn decode_funcref_idx(raw : Int64) -> Int32? {
  if raw < 0L {
    Some((-(raw + 1L)).to_int())
  } else {
    None
  }
}

///|
pub fn is_funcref_ptr(raw : Int64) -> Bool {
  (raw & FUNCREF_TAG) != 0L
}

///|
pub fn tag_funcref_ptr(func_ptr : Int64) -> Int64 {
  func_ptr | FUNCREF_TAG
}

///|
pub fn untag_funcref_ptr(tagged_ptr : Int64) -> Int64 {
  // Clear bit 61
  tagged_ptr & 0xDFFFFFFFFFFFFFFFL
}

///|
pub fn encode_externref(host_idx : Int32) -> Int64 {
  EXTERNREF_TAG | (host_idx.to_int64() << 1)
}

///|
pub fn decode_externref(raw : Int64) -> Int32? {
  if (raw & EXTERNREF_TAG) != 0L {
    // Clear the tag bit and shift back.
    Some(((raw ^ EXTERNREF_TAG) >> 1).to_int())
  } else {
    None
  }
}

///|
pub fn encode_gc_heap_ref(heap_idx0 : Int32) -> Int64 {
  (heap_idx0 + 1).to_int64() << 1
}

///|
pub fn decode_gc_heap_ref(raw : Int64) -> Int32? {
  if raw == NULL_REF {
    None
  } else if (raw & (FUNCREF_TAG | EXTERNREF_TAG | EXCEPTION_REF_TAG)) != 0L {
    None
  } else if (raw & 1L) == 1L {
    None
  } else {
    Some(decode_heap_ref(raw))
  }
}

///|
/// Decode a heap reference from JIT representation
/// Returns 0-based heap_idx for MoonBit Store/CHeap
pub fn decode_heap_ref(encoded : Int64) -> Int32 {
  // Shift right to get 1-based gc_ref, then convert to 0-based
  ((encoded & 0xFFFFFFFFL) >> 1).to_int() - 1
}

// ============ GC Libcall Function Pointers ============
// These return function pointers to C helper functions

///|
/// Stable Store function identity; executable registration is independent.
pub fn encode_store_funcref(address : Int32) -> Int64 {
  0x3000000000000000L | (address.to_int64() + 1L)
}

///|
pub fn decode_store_funcref(raw : Int64) -> Int32? {
  if raw <= 0L || (raw & 0x7000000000000000L) != 0x3000000000000000L {
    return None
  }
  let address = raw & 0x0FFFFFFFFFFFFFFFL
  if address == 0L || address > 0x80000000L {
    None
  } else {
    Some((address - 1L).to_int())
  }
}

///|
#cfg(target="native")
let offset_refs : Bool = match
  @env.get_env_var("WASMOON_EXPERIMENT_OFFSET_REFS") {
  Some("1" | "true" | "TRUE" | "yes" | "YES" | "on" | "ON") => true
  _ => false
}

///|
#cfg(not(target="native"))
let offset_refs : Bool = false

///|
/// Code generation, artifact keys and heap allocation must agree for the
/// process lifetime, even if the environment changes after startup.
pub fn offset_references_enabled() -> Bool {
  offset_refs
}
