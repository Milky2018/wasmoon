///|
/// GC Runtime Helpers for JIT
///
/// This module provides runtime helper functions for GC operations in JIT code.
/// All GC operations (allocation, access, type checking) are implemented as
/// libcalls that access VMContext-local state set up before JIT execution.
///
/// Value representation in JIT (Int64):
/// - i31ref: (value << 1) | 1 (lowest bit = 1 for tagging)
/// - StructRef/ArrayRef: heap index (positive integer, lowest bit = 0)
/// - null: 0
///
/// Before calling JIT code with GC operations, the runtime must:
/// 1. Call gc_setup() to prepare the C-side heap snapshot
/// 2. After JIT returns, call gc_teardown() to sync changes back

// ============ Value Encoding/Decoding ============

///|
/// Encode an i31 value for JIT (tagged pointer with lowest bit = 1)
pub fn encode_i31(value : Int32) -> Int64 {
  // i31 stores 31 bits, mask and tag
  let masked = value & @types.I32_MAX
  (masked.to_int64() << 1) | 1L
}

///|
/// Check if a JIT value is null
pub fn is_null(value : Int64) -> Bool {
  value == @wasm_milkir.NULL_REF
}

///|
pub fn value_type_may_hold_gc_ref(ty : @types.ValueType) -> Bool {
  match ty {
    AnyRef
    | ExternRef
    | RefExtern
    | NullExternRef
    | ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont
    | ExnRef
    | StructRef
    | ArrayRef
    | RefStruct(_)
    | RefNullStruct(_)
    | RefArray(_)
    | RefNullArray(_)
    | RefAny
    | RefEq
    | RefNullEq
    | RefI31
    | RefNullI31
    | RefStructAbs
    | RefArrayAbs
    | NullRef => true
    _ => false
  }
}

///|
pub fn collect_gc_root_args(
  args : Array[Int64],
  param_types : ArrayView[@types.ValueType],
) -> Array[Int64] {
  let roots : Array[Int64] = []
  let upto = if args.length() < param_types.length() {
    args.length()
  } else {
    param_types.length()
  }
  for i in 0..<upto {
    let ty = param_types[i]
    if !value_type_may_hold_gc_ref(ty) {
      continue
    }
    let value = args[i]
    if decode_gc_heap_ref(value) is Some(_) ||
      is_exception_ref(value) ||
      value < 0L {
      roots.push(value)
    }
  }
  roots
}

///|
/// Encode a heap reference (struct or array) for JIT
/// heap_idx is 0-based (from MoonBit Store/CHeap)
/// JIT uses 1-based gc_ref internally to avoid collision with null (0)
pub fn encode_heap_ref(heap_idx : Int32) -> Int64 {
  // Convert 0-based to 1-based, then shift left by 1
  // This ensures encoded value is never 0 (which is null)
  (heap_idx + 1).to_int64() << 1
}

///|
/// Encode module types for native subtype and allocation helpers.
fn gc_type_data(types : ArrayView[@types.SubType]) -> FixedArray[Int32] {
  let num_types = types.length()
  // Extended format (stride = 6, keep in sync with `native/ffi/gc/gc_types.h`):
  //   [super_idx, kind, struct_num_fields, array_elem_tag, array_elem_bytes, array_elem_flags]
  let type_stride = 6
  let types_data = FixedArray::make(num_types * type_stride, 0)
  for i in 0..<num_types {
    let subtype = types[i]
    // Store supertype index (-1 if none)
    let super_idx = if subtype.supertypes.is_empty() {
      -1
    } else {
      subtype.supertypes[0]
    }
    let base = i * type_stride
    types_data[base + 0] = super_idx

    // kind: 0=func, 1=struct, 2=array, 3=continuation
    // array_elem_tag: 0=none/unknown, 1=i8, 2=i16, 3=i32, 4=i64, 5=f32, 6=f64, 7=ref/other, 8=v128
    // array_elem_bytes: byte width of element data in segments (0 for ref/unknown)
    // array_elem_flags: reserved for future (0 for now)
    match subtype.composite {
      Func(_) => {
        types_data[base + 1] = 0
        types_data[base + 2] = 0
        types_data[base + 3] = 0
        types_data[base + 4] = 0
        types_data[base + 5] = 0
      }
      Cont(_) => {
        types_data[base + 1] = 3
        types_data[base + 2] = 0
        types_data[base + 3] = 0
        types_data[base + 4] = 0
        types_data[base + 5] = 0
      }
      Struct(st) => {
        types_data[base + 1] = 1
        types_data[base + 2] = st.fields.length()
        types_data[base + 3] = 0
        types_data[base + 4] = 0
        types_data[base + 5] = 0
      }
      Array(at) => {
        types_data[base + 1] = 2
        types_data[base + 2] = 0
        let (tag, bytes) = match at.element.storage_type {
          Packed(I8) => (1, 1)
          Packed(I16) => (2, 2)
          Val(I32) => (3, 4)
          Val(I64) => (4, 8)
          Val(F32) => (5, 4)
          Val(F64) => (6, 8)
          Val(V128) => (8, 16)
          _ => (7, 0)
        }
        types_data[base + 3] = tag
        types_data[base + 4] = bytes
        types_data[base + 5] = 0
      }
    }
  }
  types_data
}

///|
/// Clean up GC context after JIT execution
fn gc_teardown(context : JITContext) -> Unit {
  if context_has_callable_metadata(context) {
    return
  }
  // Clear the type cache
  c_jit_gc_clear_cache_managed(context)
  // Clear the heap pointer
  c_jit_gc_clear_heap_managed(context)
}

///|
/// Set up the GC heap for JIT execution
/// heap: The CHeap pointer from Store
fn gc_set_heap(context : JITContext, heap : CHeap) -> Unit {
  c_jit_gc_set_heap_managed(context, heap.get_ptr())
}

///|
/// Begin a GC frame scope for current JIT context.
fn gc_begin_frame(
  context : JITContext,
  frame_id : Int64,
) -> Unit raise NativeSetupError {
  guard c_jit_gc_begin_frame_managed(context, frame_id) else {
    raise RootFrameAllocationFailed
  }
}

///|
/// End a GC frame scope for current JIT context.
fn gc_end_frame(context : JITContext) -> Unit {
  c_jit_gc_end_frame_managed(context)
}

///|
fn gc_function_frame_enter_symbol() -> String {
  "wasmoon.runtime.gc.function_frame_enter"
}

///|
fn gc_function_frame_leave_symbol() -> String {
  "wasmoon.runtime.gc.function_frame_leave"
}

///|
/// Merge roots into context-local scratch storage for allocation retries.
fn gc_set_root_scratch(context : JITContext, roots : Array[Int64]) -> Bool {
  let raw_roots = FixedArray::makei(roots.length(), fn(i) { roots[i] })
  c_jit_gc_set_root_scratch_managed(context, raw_roots, roots.length()) == 1
}

///|
/// Trigger a GC cycle for allocation retry.
fn gc_collect_for_alloc(context : JITContext, roots : Array[Int64]) -> Int32 {
  let raw_roots = FixedArray::makei(roots.length(), fn(i) { roots[i] })
  c_jit_gc_collect_for_alloc_managed(context, raw_roots, roots.length())
}

///|
/// Set safepoint metadata table pointer for current context.
fn gc_set_safepoint_table(context : JITContext, table_ptr : Int64) -> Unit {
  c_jit_gc_set_safepoint_table_managed(context, table_ptr)
}

///|
/// Install verified code-object safepoints into context-owned GC metadata.
fn gc_set_code_object_safepoints(
  context : JITContext,
  func_idx : Int32,
  safepoints : Array[@code_object.SafepointSite],
) -> Bool {
  let (blob, offsets) = prepare_code_object_safepoints(safepoints)
  context.bind_gc_safepoints(func_idx, blob, offsets)
}

///|
fn append_stackmap_u32_le(bytes : Array[Byte], value : Int32) -> Unit {
  bytes.push((value & 0xFF).to_byte())
  bytes.push(((value >> 8) & 0xFF).to_byte())
  bytes.push(((value >> 16) & 0xFF).to_byte())
  bytes.push(((value >> 24) & 0xFF).to_byte())
}

///|
fn prepare_code_object_safepoints(
  safepoints : Array[@code_object.SafepointSite],
) -> (Bytes, FixedArray[Int32]) {
  if safepoints.is_empty() {
    return (b"", [])
  }
  let bytes : Array[Byte] = []
  append_stackmap_u32_le(bytes, 2)
  append_stackmap_u32_le(bytes, safepoints.length())
  for site in safepoints {
    // Argument roots occupy dense indices in the caller-owned scratch area.
    let count = match site.stack_map {
      Some(stack_map) => Int32::max(0, stack_map.argument_root_count)
      None => 0
    }
    append_stackmap_u32_le(bytes, count)
    append_stackmap_u32_le(bytes, count)
    for index in 0..<count {
      append_stackmap_u32_le(bytes, index)
    }
  }
  let offsets = FixedArray::makei(safepoints.length(), i => safepoints[i].offset)
  (Bytes::from_array(bytes), offsets)
}

///|
fn gc_use_func_safepoints(context : JITContext, func_idx : Int32) -> Unit {
  c_jit_gc_use_func_safepoints_managed(context, func_idx)
}

///|
/// Error for invalid JIT GC setup context
#derive(Debug)
pub(all) suberror GCSetupError {
  MissingJITContext
  InvalidMetadata
  InvalidFuncCount(num_funcs~ : Int32)
  FuncTypeIndicesLengthMismatch(
    func_type_indices_len~ : Int32,
    num_funcs~ : Int32,
  )
  MissingFunctionTableContext(num_funcs~ : Int32)
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for GCSetupError with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
/// Full GC setup for JIT: set heap and type cache
/// `func_type_indices`, `func_table_ptr`, and `num_funcs` are required to keep
/// typed funcref/ref.func operations safe and deterministic.
fn gc_setup(
  heap : CHeap?,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  context~ : JITContext,
  func_type_indices~ : Array[Int32],
  func_table_ptr~ : Int64,
  num_funcs~ : Int32,
) -> Unit raise GCSetupError {
  validate_gc_setup(
    context,
    func_type_indices.length(),
    func_table_ptr,
    num_funcs,
  )
  if heap is Some(h) {
    gc_set_heap(context, h)
  }
  context.bind_gc_metadata(
    gc_type_data(types[:]),
    FixedArray::from_array(canonical_indices),
    FixedArray::from_array(func_type_indices),
  ) catch {
    _ => raise InvalidMetadata
  }

  // Set function table pointer for tagged pointer funcref lookups.
  context.snapshot_gc_function_addresses(func_table_ptr, num_funcs)
}

///|
/// Bind type and callable metadata without attaching a managed object heap.
pub fn NativeJITContext::setup_reference_metadata(
  self : NativeJITContext,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
) -> Unit raise GCSetupError {
  gc_setup(
    None,
    types,
    canonical_indices,
    context=self.handle,
    func_type_indices~,
    func_table_ptr=context_func_table_ptr(self.handle),
    num_funcs=context_func_count(self.handle),
  )
}

///|
pub fn NativeJITContext::setup_gc(
  self : NativeJITContext,
  heap : CHeap,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
) -> Unit raise GCSetupError {
  let num_funcs = context_func_count(self.handle)
  gc_setup(
    Some(heap),
    types,
    canonical_indices,
    context=self.handle,
    func_type_indices~,
    func_table_ptr=context_func_table_ptr(self.handle),
    num_funcs~,
  )
}

///|
pub fn NativeJITContext::setup_gc_with_func_table(
  self : NativeJITContext,
  heap : CHeap,
  types : Array[@types.SubType],
  canonical_indices : Array[Int32],
  func_type_indices : Array[Int32],
  func_table_ptr : Int64,
  num_funcs : Int32,
) -> Unit raise GCSetupError {
  gc_setup(
    Some(heap),
    types,
    canonical_indices,
    context=self.handle,
    func_type_indices~,
    func_table_ptr~,
    num_funcs~,
  )
}

///|
pub fn NativeJITContext::teardown_gc(self : NativeJITContext) -> Unit {
  gc_teardown(self.handle)
}

///|
pub fn NativeJITContext::set_gc_heap_ptr(
  self : NativeJITContext,
  heap_ptr : GCHeapHandle,
) -> Unit {
  c_jit_gc_set_heap_managed(self.handle, heap_ptr)
}

///|
pub fn NativeJITContext::set_gc_heap(
  self : NativeJITContext,
  heap : CHeap,
) -> Unit {
  gc_set_heap(self.handle, heap)
}

///|
pub fn NativeJITContext::gc_begin_frame(
  self : NativeJITContext,
  frame_id : Int64,
) -> Unit raise NativeSetupError {
  gc_begin_frame(self.handle, frame_id)
}

///|
pub fn NativeJITContext::gc_end_frame(self : NativeJITContext) -> Unit {
  gc_end_frame(self.handle)
}

///|
pub fn NativeJITContext::gc_set_root_scratch(
  self : NativeJITContext,
  roots : Array[Int64],
) -> Bool {
  gc_set_root_scratch(self.handle, roots)
}

///|
pub fn NativeJITContext::gc_collect_for_alloc(
  self : NativeJITContext,
  roots : Array[Int64],
) -> Int32 {
  gc_collect_for_alloc(self.handle, roots)
}

///|
pub fn NativeJITContext::gc_set_safepoint_table(
  self : NativeJITContext,
  table_ptr : Int64,
) -> Unit {
  gc_set_safepoint_table(self.handle, table_ptr)
}

///|
pub fn NativeJITContext::register_safepoints(
  self : NativeJITContext,
  func_idx : Int32,
  safepoints : Array[@code_object.SafepointSite],
) -> Bool {
  gc_set_code_object_safepoints(self.handle, func_idx, safepoints)
}

///|
pub fn NativeJITContext::gc_use_func_safepoints(
  self : NativeJITContext,
  func_idx : Int32,
) -> Unit {
  gc_use_func_safepoints(self.handle, func_idx)
}

///|
pub fn NativeJITContext::gc_environment_is_clear(
  self : NativeJITContext,
) -> Bool {
  c_jit_gc_environment_is_clear_managed(self.handle) == 1
}

///|
#borrow(context)
extern "c" fn context_has_callable_metadata(context : JITContext) -> Bool = "wasmoon_jit_has_callable_metadata"

///|
pub fn NativeJITContext::has_callable_metadata(self : NativeJITContext) -> Bool {
  context_has_callable_metadata(self.handle)
}

///|
pub using @runtime_bridge {decode_heap_ref}
