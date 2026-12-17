///|
/// VMContext field offsets accessed by generated JIT code.
///
/// Legacy offsets are verified against the native runtime. Module-shaped
/// layouts come from the shared MoonBit layout builder.
/// Embedders and frontends should query this value instead of copying raw
/// offsets into lowering code.
pub(all) struct VMContextLayout {
  memory0_offset : Int32
  memory0_base_offset : Int32
  memory0_size_offset : Int32
  func_table_offset : Int32
  table0_base_offset : Int32
  table0_elements_offset : Int32
  globals_offset : Int32
  tables_offset : Int32
  table_count_offset : Int32
  func_count_offset : Int32
  table_sizes_offset : Int32
  table_max_sizes_offset : Int32
  memories_offset : Int32
  memory_count_offset : Int32
  debug_current_func_idx_offset : Int32
  gc_heap_ptr_offset : Int32
  gc_heap_limit_offset : Int32
  gc_heap_offset : Int32
  pointer_stride : Int32
  global_value_stride : Int32
  table_entry_value_offset : Int32
  table_entry_stride : Int32
  func_table_entry_stride : Int32
  inline_globals_offset : Int32
}

///|
pub using @context_layout {type PollLayoutField}

///|
fn native_layout_field(field : @context_layout.NativeLayoutField) -> Int32 {
  field.offset()
}

///|
let native_vmcontext_layout : VMContextLayout = {
  memory0_offset: native_layout_field(Memory0),
  memory0_base_offset: native_layout_field(Memory0Base),
  memory0_size_offset: native_layout_field(Memory0Size),
  func_table_offset: native_layout_field(FunctionTable),
  table0_base_offset: native_layout_field(Table0Base),
  table0_elements_offset: native_layout_field(Table0Elements),
  globals_offset: native_layout_field(Globals),
  tables_offset: native_layout_field(Tables),
  table_count_offset: native_layout_field(TableCount),
  func_count_offset: native_layout_field(FunctionCount),
  table_sizes_offset: native_layout_field(TableSizes),
  table_max_sizes_offset: native_layout_field(TableMaxSizes),
  memories_offset: native_layout_field(Memories),
  memory_count_offset: native_layout_field(MemoryCount),
  debug_current_func_idx_offset: native_layout_field(DebugCurrentFunctionIndex),
  gc_heap_ptr_offset: native_layout_field(GcHeapPointer),
  gc_heap_limit_offset: native_layout_field(GcHeapLimit),
  gc_heap_offset: native_layout_field(GcHeap),
  pointer_stride: native_layout_field(PointerStride),
  global_value_stride: native_layout_field(GlobalValueStride),
  table_entry_value_offset: native_layout_field(TableEntryValueOffset),
  table_entry_stride: native_layout_field(TableEntryStride),
  func_table_entry_stride: native_layout_field(FunctionTableEntryStride),
  inline_globals_offset: -1,
}

///|
pub fn vmcontext_layout() -> VMContextLayout {
  native_vmcontext_layout
}

///|
/// Fixed prefix layout of `wasmoon_memory_t` accessed by generated JIT code.
///
/// Offsets are checked against the runtime in native tests.
pub(all) struct MemoryDescriptorLayout {
  base_offset : Int32
  current_length_offset : Int32
}

///|
let native_memory_layout : MemoryDescriptorLayout = {
  base_offset: native_layout_field(MemoryBase),
  current_length_offset: native_layout_field(MemoryCurrentLength),
}

///|
pub fn memory_descriptor_layout() -> MemoryDescriptorLayout {
  native_memory_layout
}

///|
pub using @context_layout {type ContextShape}

///|
pub fn context_shape(module_ : @types.Module) -> ContextShape {
  @context_layout.ContextShape::from_module(module_)
}

///|
pub fn shaped_vmcontext_layout(shape : ContextShape) -> VMContextLayout {
  guard shape.descriptor() is Some(offsets) else { return vmcontext_layout() }
  {
    memory0_offset: offsets[0],
    memory0_base_offset: offsets[1],
    memory0_size_offset: offsets[2],
    func_table_offset: offsets[3],
    table0_base_offset: offsets[4],
    table0_elements_offset: offsets[5],
    globals_offset: offsets[6],
    tables_offset: offsets[7],
    table_count_offset: offsets[8],
    func_count_offset: offsets[9],
    table_sizes_offset: offsets[10],
    table_max_sizes_offset: offsets[11],
    memories_offset: offsets[12],
    memory_count_offset: offsets[13],
    debug_current_func_idx_offset: offsets[14],
    gc_heap_ptr_offset: offsets[15],
    gc_heap_limit_offset: offsets[16],
    gc_heap_offset: offsets[17],
    pointer_stride: offsets[18],
    global_value_stride: offsets[19],
    table_entry_value_offset: offsets[20],
    table_entry_stride: offsets[21],
    func_table_entry_stride: offsets[22],
    inline_globals_offset: if offsets[@context_layout.CONTEXT_INLINE_GLOBALS_COUNT_FIELD] >
      0 {
      offsets[@context_layout.CONTEXT_INLINE_GLOBALS_OFFSET_FIELD]
    } else {
      -1
    },
  }
}
