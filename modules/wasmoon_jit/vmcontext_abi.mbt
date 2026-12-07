///|
/// VMContext field offsets accessed by generated JIT code.
///
/// The standalone legacy layout comes from native C declarations; module-shaped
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
}

///|
/// Field IDs consumed by wasmoon_jit_layout_field. Keep their explicit values
/// stable when adding or regrouping fields.
priv enum NativeLayoutField {
  Memory0 = 0
  Memory0Base = 1
  Memory0Size = 2
  FunctionTable = 3
  Table0Base = 4
  Table0Elements = 5
  Globals = 6
  Tables = 7
  TableCount = 8
  FunctionCount = 9
  TableSizes = 10
  TableMaxSizes = 11
  Memories = 12
  MemoryCount = 13
  DebugCurrentFunctionIndex = 14
  GcHeapPointer = 15
  GcHeapLimit = 16
  GcHeap = 17
  PointerStride = 18
  GlobalValueStride = 19
  TableEntryValueOffset = 20
  TableEntryStride = 21
  FunctionTableEntryStride = 22
  MemoryBase = 23
  MemoryCurrentLength = 24
  CallableLocalTypes = 25
  CallableLocalTypeCount = 26
  HeapData = 27
  HeapSize = 28
  HeapCapacity = 29
  HeapCollectionLimit = 30
  HeapLayouts = 31
  HeapLayoutCapacity = 32
  HeapIdentityPages = 33
  HeapObjectCount = 35
  HeapLiveObjects = 36
  HeapLiveCount = 37
  HeapLiveCapacity = 38
  HeapTotalAllocations = 39
  HeapQuotaDenied = 40
  HeapByteReservation = 41
  HeapObjectReservation = 42
  HeapAllocationControl = 43
  AllocationControlEnabled = 44
  AllocationControlAttempts = 45
  IdentityPageOffsets = 46
  IdentityPageTypes = 47
  IdentityPageLiveCount = 48
  TypeLayoutKind = 49
  TypeLayoutCount = 50
  TypeLayoutSize = 51
  TypeLayoutPrefixShape = 52
  IdentityPageBits = 53
  HeapIdentityWindowLimit = 54
  HeapIdentityWindowPage = 55
  HeapStructViews = 56
  StructViewReference = 57
  StructViewIdentity = 58
  StructViewFields = 59
  StructViewShape = 60
  StructViewPayload = 61
  StructViewBits = 62
  HeapArrayViews = 63
  ArrayViewReference = 64
  ArrayViewPayload = 65
  ArrayViewBits = 66
  ArrayViewStride = 67
  CallableRegistry = 68
  RegistryParents = 69
  RegistryTypeCount = 70
  HeapOffsetIds = 71
  HeaderFlags = 72
  HeaderReserved = 73
  HeaderSize = 74
  HeapOffsetViewIds = 75
  OffsetStructBindings = 76
  RegistryFunctionOrigin = 77
  RegistryDirectSpan = 78
  RegistryFunctionPositions = 79
  RegistryFunctionPointers = 80
}

///|
extern "C" fn native_layout_field(field : NativeLayoutField) -> Int32 = "wasmoon_jit_layout_field"

///|
/// Field IDs for the native activation and its polling controls.
pub(all) enum PollLayoutField {
  Execution = 0
  Controls = 1
  Callback = 2
  Budget = 3
  FrameHead = 4
  PollBudget = 5
}

///|
pub extern "C" fn PollLayoutField::offset(self : PollLayoutField) -> Int32 = "wasmoon_jit_poll_layout_field"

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
}

///|
pub fn vmcontext_layout() -> VMContextLayout {
  native_vmcontext_layout
}

///|
/// Fixed prefix layout of `wasmoon_memory_t` accessed by generated JIT code.
///
/// Offsets are derived from the native C declarations at initialization.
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
  }
}
