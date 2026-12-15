///|
/// Allocate guarded memory into a standalone descriptor.
/// Returns: `wasmoon_memory_t*` on success, 0 on failure.
extern "c" fn c_jit_alloc_guarded_memory_desc(
  initial_pages : Int64,
  max_pages : Int64,
  is_shared : Int32,
) -> MemoryDescriptor = "wasmoon_jit_alloc_guarded_memory_desc"

///|
/// Allocate linear memory for generic buffers (globals, etc.)
extern "c" fn c_jit_alloc_memory(size : Int64) -> Int64 = "wasmoon_jit_alloc_memory"

///|
/// Allocate a `wasmoon_memory_t` descriptor with an owned backing allocation.
/// max_pages is interpreted by the runtime; -1 means "unknown/unlimited".
extern "c" fn c_jit_alloc_memory_desc(
  size_bytes : Int64,
  max_pages : Int64,
  is_memory64 : Int32,
  page_size_log2 : Int32,
  is_shared : Int32,
) -> MemoryDescriptor = "wasmoon_jit_alloc_memory_desc"

///|
/// Allocate a shared indirect table that can be used by multiple JIT modules
extern "c" fn c_jit_alloc_shared_indirect_table(
  count : Int32,
) -> NativeTableHandle = "wasmoon_jit_alloc_shared_indirect_table"

///|
/// Free linear memory
extern "c" fn c_jit_free_memory(mem_ptr : Int64) -> Unit = "wasmoon_jit_free_memory"

///|
/// Set an entry in a shared indirect table
#borrow(table_ptr)
extern "c" fn c_jit_shared_table_set(
  table_ptr : NativeTableHandle,
  table_idx : Int32,
  func_ptr : Int64,
  type_hash : Int32,
) -> Unit = "wasmoon_jit_shared_table_set"

///|
/// Get current length in bytes from a `wasmoon_memory_t` descriptor.
#borrow(mem_desc_ptr)
extern "c" fn c_mem_desc_get_len(mem_desc_ptr : MemoryDescriptor) -> Int64 = "wasmoon_mem_desc_get_len"

///|
/// Grow a `wasmoon_memory_t` descriptor by `delta_pages`.
/// Returns old size in pages on success, or -1 on failure.
#borrow(mem_desc_ptr)
extern "c" fn c_mem_desc_grow(
  mem_desc_ptr : MemoryDescriptor,
  delta_pages : Int64,
  max_pages : Int32,
) -> Int64 = "wasmoon_mem_desc_grow"

///|
/// memmove within the same memory descriptor.
#borrow(mem_desc_ptr)
extern "c" fn c_mem_desc_memmove(
  mem_desc_ptr : MemoryDescriptor,
  dst : Int64,
  src : Int64,
  size : Int32,
) -> Int32 = "wasmoon_mem_desc_memmove"

///|
/// memset within the same memory descriptor.
#borrow(mem_desc_ptr)
extern "c" fn c_mem_desc_memset(
  mem_desc_ptr : MemoryDescriptor,
  dst : Int64,
  val : Int32,
  size : Int32,
) -> Int32 = "wasmoon_mem_desc_memset"

///|
/// Return a zero-extended little-endian word or -1 on an invalid access.
#borrow(mem)
pub extern "c" fn memory_descriptor_load_u32(
  mem : MemoryDescriptor,
  offset : Int64,
) -> Int64 = "wasmoon_mem_desc_load_u32"

///|
#borrow(mem)
pub extern "c" fn memory_descriptor_store_u32(
  mem : MemoryDescriptor,
  offset : Int64,
  value : UInt32,
) -> Int32 = "wasmoon_mem_desc_store_u32"

///|
/// Copy bytes from memory descriptor at offset into `out`.
#borrow(out, mem_desc_ptr)
extern "c" fn c_mem_desc_read(
  mem_desc_ptr : MemoryDescriptor,
  offset : Int64,
  out : FixedArray[Byte],
  size : Int32,
) -> Int32 = "wasmoon_mem_desc_read"

///|
/// Copy bytes from `data` into memory descriptor at offset.
#borrow(data, mem_desc_ptr)
extern "c" fn c_mem_desc_write(
  mem_desc_ptr : MemoryDescriptor,
  offset : Int64,
  data : FixedArray[Byte],
  size : Int32,
) -> Int32 = "wasmoon_mem_desc_write"

///|
/// Copy bytes from `data` into memory descriptor at offset (Bytes fast path).
#borrow(data, mem_desc_ptr)
extern "c" fn c_mem_desc_write_bytes(
  mem_desc_ptr : MemoryDescriptor,
  offset : Int64,
  data : Bytes,
  size : Int32,
) -> Int32 = "wasmoon_mem_desc_write"
