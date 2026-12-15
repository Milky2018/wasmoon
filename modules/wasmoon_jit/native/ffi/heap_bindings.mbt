///|
/// Allocate a new array from existing values
/// Returns gc_ref (1-based index), or 0 on failure
///
/// `values` is a flat run of [lo, hi] word pairs, two entries per element.
#borrow(values, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_alloc_array_from_slots(
  heap : GCHeapHandle,
  type_idx : Int32,
  values : FixedArray[Int64],
  len : Int32,
) -> Int32 = "wasmoon_gc_heap_alloc_array_from_slots"

///|
/// Allocate a new array
/// Returns gc_ref (1-based index), or 0 on failure
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_alloc_array_wide(
  heap : GCHeapHandle,
  type_idx : Int32,
  len : Int32,
  lo : Int64,
  hi : Int64,
) -> Int32 = "wasmoon_gc_heap_alloc_array_wide"

///|
/// Allocate a new struct
/// Returns gc_ref (1-based index), or 0 on failure
///
/// `fields` is a flat run of [lo, hi] word pairs, two entries per field. The
/// narrow `wasmoon_gc_heap_alloc_struct` next to it in C is for JIT-emitted
/// code, which only ever produces runtime words; MoonBit always goes wide so
/// that a v128 field never has to be squeezed into one word.
#borrow(fields, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_alloc_struct_wide(
  heap : GCHeapHandle,
  type_idx : Int32,
  fields : FixedArray[Int64],
  num_fields : Int32,
) -> Int32 = "wasmoon_gc_heap_alloc_struct_wide"

///|
/// Copy array elements
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_array_copy(
  heap : GCHeapHandle,
  dst_ref : Int32,
  dst_offset : Int32,
  src_ref : Int32,
  src_offset : Int32,
  count : Int32,
) -> Unit = "wasmoon_gc_heap_array_copy"

// ============ Type Information ============

///|
/// Fill array elements with a value
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_array_fill_wide(
  heap : GCHeapHandle,
  gc_ref : Int32,
  offset : Int32,
  lo : Int64,
  hi : Int64,
  count : Int32,
) -> Unit = "wasmoon_gc_heap_array_fill_wide"

///|
/// Read an array element into `out` as [lo, hi]
#borrow(out, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_array_get_wide(
  heap : GCHeapHandle,
  gc_ref : Int32,
  idx : Int32,
  out : FixedArray[Int64],
) -> Unit = "wasmoon_gc_heap_array_get_wide"

///|
/// Get array length
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_array_len(
  heap : GCHeapHandle,
  gc_ref : Int32,
) -> Int32 = "wasmoon_gc_heap_array_len"

///|
/// Set an array element
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_array_set_wide(
  heap : GCHeapHandle,
  gc_ref : Int32,
  idx : Int32,
  lo : Int64,
  hi : Int64,
) -> Unit = "wasmoon_gc_heap_array_set_wide"

///|
/// Perform a full GC cycle (mark + sweep)
/// Returns number of objects collected
#borrow(roots, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_collect(
  heap : GCHeapHandle,
  roots : FixedArray[Int64],
  num_roots : Int32,
) -> Int32 = "wasmoon_jit_collect_heap"

///|
/// Configure allocation fault injection:
/// - fail_at > 0: fail exactly on Nth allocation attempt
/// - fail_every > 0: fail on every Kth allocation attempt
#internal(internal)
pub extern "c" fn c_gc_heap_debug_set_fail_alloc(
  fail_at : Int32,
  fail_every : Int32,
) -> Unit = "wasmoon_gc_heap_debug_set_fail_alloc"

// ============ JIT Utilities ============

///|
/// Get total number of write-barrier calls recorded
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_barrier_writes(heap : GCHeapHandle) -> Int32 = "wasmoon_gc_heap_get_barrier_writes"

///|
/// Get heap capacity (total allocated bytes)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_capacity(heap : GCHeapHandle) -> Int64 = "wasmoon_gc_heap_get_capacity"

///|
/// Get the kind of an object (1=struct, 2=array)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_kind(
  heap : GCHeapHandle,
  gc_ref : Int32,
) -> Int32 = "wasmoon_gc_heap_get_kind"

///|
/// Get number of objects in heap
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_object_count(heap : GCHeapHandle) -> Int32 = "wasmoon_gc_heap_get_object_count"

///|
/// Get heap base pointer (for JIT inline access)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_base(heap : GCHeapHandle) -> Int64 = "wasmoon_gc_heap_get_base"

///|
/// Get object offset in heap (for JIT inline access)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_offset(
  heap : GCHeapHandle,
  gc_ref : Int32,
) -> Int32 = "wasmoon_gc_heap_get_offset"

///|
/// Get current heap size (bytes used)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_size(heap : GCHeapHandle) -> Int64 = "wasmoon_gc_heap_get_size"

///|
/// Get total number of allocations since heap creation
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_total_allocations(heap : GCHeapHandle) -> Int32 = "wasmoon_gc_heap_get_total_allocations"

///|
/// Get total number of GC cycles performed
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_total_collections(heap : GCHeapHandle) -> Int32 = "wasmoon_gc_heap_get_total_collections"

// ============ Exception Handling ============

///|
/// Get the type index of an object
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_get_type_idx(
  heap : GCHeapHandle,
  gc_ref : Int32,
) -> Int32 = "wasmoon_gc_heap_get_type_idx"

///|
/// Check if a gc_ref is valid (non-null and within bounds)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_is_valid(
  heap : GCHeapHandle,
  gc_ref : Int32,
) -> Int32 = "wasmoon_gc_heap_is_valid"

// ============ GC Operations ============

///|
/// Discard unreachable objects allocated after the supplied object-table boundary.
#borrow(roots, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_rollback_allocations(
  heap : GCHeapHandle,
  object_count : Int32,
  roots : FixedArray[Int64],
  num_roots : Int32,
) -> Int32 = "wasmoon_gc_heap_rollback_allocations"

///|
/// Read a struct field into `out` as [lo, hi]
#borrow(out, heap)
#internal(internal)
pub extern "c" fn c_gc_heap_struct_get_wide(
  heap : GCHeapHandle,
  gc_ref : Int32,
  field_idx : Int32,
  out : FixedArray[Int64],
) -> Unit = "wasmoon_gc_heap_struct_get_wide"

///|
/// Set a struct field value
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_struct_set_wide(
  heap : GCHeapHandle,
  gc_ref : Int32,
  field_idx : Int32,
  lo : Int64,
  hi : Int64,
) -> Unit = "wasmoon_gc_heap_struct_set_wide"

// ============ Array Operations ============

///|
/// Verify C heap invariants (returns 1 when valid, 0 on failure)
#borrow(heap)
#internal(internal)
pub extern "c" fn c_gc_heap_verify(
  heap : GCHeapHandle,
  verbose : Int32,
) -> Int32 = "wasmoon_gc_heap_verify"

///|
#borrow(heap)
#internal(internal)
pub extern "c" fn c_heap_ref_word(
  heap : GCHeapHandle,
  reference : Int32,
) -> Int64 = "wasmoon_gc_heap_ref_word"

///|
#borrow(pointer)
#internal(internal)
pub extern "c" fn get_runtime_type(
  pointer : GCHeapHandle,
  reference : Int32,
) -> Int32 = "wasmoon_gc_heap_get_runtime_type"

///|
#borrow(pointer)
#internal(internal)
pub extern "c" fn set_runtime_type(
  pointer : GCHeapHandle,
  reference : Int32,
  identity : Int32,
) -> Unit = "wasmoon_gc_heap_set_runtime_type"
