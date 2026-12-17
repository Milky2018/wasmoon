///|
/// Field IDs match the native runtime's layout queries for ABI verification.
pub(all) enum NativeLayoutField {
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
  HeapIdentityPageCapacity = 34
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
  NovaCells = 81
  NovaTargets = 82
}

///|
pub fn NativeLayoutField::offset(self : NativeLayoutField) -> Int32 {
  match self {
    Memory0 => 0
    Memory0Base => 8
    Memory0Size => 16
    FunctionTable => 24
    Table0Base => 32
    Table0Elements => 40
    Globals => 48
    Tables => 56
    TableCount => 64
    FunctionCount => 68
    TableSizes => 72
    TableMaxSizes => 80
    Memories => 88
    MemoryCount => 96
    DebugCurrentFunctionIndex => 100
    GcHeapPointer => 104
    GcHeapLimit => 112
    GcHeap => 120
    PointerStride => 8
    GlobalValueStride => 8
    TableEntryValueOffset => 0
    TableEntryStride => 16
    FunctionTableEntryStride => 8
    MemoryBase => 0
    MemoryCurrentLength => 8
    CallableLocalTypes => -96
    CallableLocalTypeCount => -16
    HeapData => 0
    HeapSize => 8
    HeapCapacity => 16
    HeapCollectionLimit => 24
    HeapLayouts => 32
    HeapLayoutCapacity => 40
    HeapIdentityPages => 48
    HeapIdentityPageCapacity => 56
    HeapObjectCount => 60
    HeapLiveObjects => 64
    HeapLiveCount => 72
    HeapLiveCapacity => 76
    HeapTotalAllocations => 96
    HeapQuotaDenied => 168
    HeapByteReservation => 152
    HeapObjectReservation => 160
    HeapAllocationControl => 176
    AllocationControlEnabled => 0
    AllocationControlAttempts => 4
    IdentityPageOffsets => 0
    IdentityPageTypes => 4096
    IdentityPageLiveCount => 8192
    TypeLayoutKind => 0
    TypeLayoutCount => 4
    TypeLayoutSize => 8
    TypeLayoutPrefixShape => 16
    IdentityPageBits => 10
    HeapIdentityWindowLimit => 712
    HeapIdentityWindowPage => 720
    HeapStructViews => 200
    StructViewReference => 0
    StructViewIdentity => 8
    StructViewFields => 12
    StructViewShape => 16
    StructViewPayload => 24
    StructViewBits => 4
    HeapArrayViews => 816
    ArrayViewReference => 0
    ArrayViewPayload => 8
    ArrayViewBits => 4
    ArrayViewStride => 24
    CallableRegistry => -80
    RegistryParents => 0
    RegistryTypeCount => 24
    HeapOffsetIds => 1240
    HeaderFlags => 1
    HeaderReserved => 8
    HeaderSize => 16
    HeapOffsetViewIds => 1248
    OffsetStructBindings => -256
    RegistryFunctionOrigin => 88
    RegistryDirectSpan => 104
    RegistryFunctionPositions => 96
    RegistryFunctionPointers => 40
    NovaCells => -272
    NovaTargets => -264
  }
}

///|
/// Field IDs match the native runtime's layout queries for ABI verification.
pub(all) enum PollLayoutField {
  Execution = 0
  Controls = 1
  Callback = 2
  Budget = 3
  FrameHead = 4
  PollBudget = 5
}

///|
pub fn PollLayoutField::offset(self : PollLayoutField) -> Int32 {
  match self {
    Execution => -232
    Controls => 64
    Callback => 0
    Budget => 16
    FrameHead => 104
    PollBudget => -248
  }
}

///|
/// Serialize the 64-bit ABI in the order used by wasmoon_codegen_layout.
/// The native runtime checks its own C layout when loading a cached image.
pub fn codegen_layout() -> Bytes {
  let fields : Array[NativeLayoutField] = [
    Memory0,
    Memory0Base,
    Memory0Size,
    FunctionTable,
    Table0Base,
    Table0Elements,
    Globals,
    Tables,
    TableCount,
    FunctionCount,
    TableSizes,
    TableMaxSizes,
    Memories,
    MemoryCount,
    DebugCurrentFunctionIndex,
    GcHeapPointer,
    GcHeapLimit,
    GcHeap,
    PointerStride,
    GlobalValueStride,
    TableEntryValueOffset,
    TableEntryStride,
    FunctionTableEntryStride,
    MemoryBase,
    MemoryCurrentLength,
    CallableLocalTypes,
    CallableLocalTypeCount,
    HeapData,
    HeapSize,
    HeapCapacity,
    HeapCollectionLimit,
    HeapLayouts,
    HeapLayoutCapacity,
    HeapIdentityPages,
    HeapIdentityPageCapacity,
    HeapObjectCount,
    HeapLiveObjects,
    HeapLiveCount,
    HeapLiveCapacity,
    HeapTotalAllocations,
    HeapQuotaDenied,
    HeapByteReservation,
    HeapObjectReservation,
    HeapAllocationControl,
    AllocationControlEnabled,
    AllocationControlAttempts,
    IdentityPageOffsets,
    IdentityPageTypes,
    IdentityPageLiveCount,
    TypeLayoutKind,
    TypeLayoutCount,
    TypeLayoutSize,
    TypeLayoutPrefixShape,
    IdentityPageBits,
    HeapIdentityWindowLimit,
    HeapIdentityWindowPage,
    HeapStructViews,
    StructViewReference,
    StructViewIdentity,
    StructViewFields,
    StructViewShape,
    StructViewPayload,
    StructViewBits,
    HeapArrayViews,
    ArrayViewReference,
    ArrayViewPayload,
    ArrayViewBits,
    ArrayViewStride,
    CallableRegistry,
    RegistryParents,
    RegistryTypeCount,
    HeapOffsetIds,
    HeaderFlags,
    HeaderReserved,
    HeaderSize,
    HeapOffsetViewIds,
    OffsetStructBindings,
    RegistryFunctionOrigin,
    RegistryDirectSpan,
    RegistryFunctionPositions,
    RegistryFunctionPointers,
    NovaCells,
    NovaTargets,
  ]
  let polls : Array[PollLayoutField] = [
    Execution,
    Controls,
    Callback,
    Budget,
    FrameHead,
    PollBudget,
  ]
  let bytes : Array[Byte] = []
  fn word(n : Int32) -> Unit {
    for i in 0..<4 {
      bytes.push((n >> (8 * i)).to_byte())
    }
  }
  for field in fields {
    word(field.offset())
  }
  for field in polls {
    word(field.offset())
  }
  // GC binding size and fields, struct view stride, frame size and fields.
  for value in [16, 0, 8, 32, 32, 0, 8, 16, 24, 28] {
    word(value)
  }
  word(NativeLayoutField::OffsetStructBindings.offset())
  Bytes::from_array(bytes)
}
