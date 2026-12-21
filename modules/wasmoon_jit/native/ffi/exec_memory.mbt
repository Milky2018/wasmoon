/// Managed executable-memory allocation.

///|
type ExecCodeHandle

///|
/// Pinned, read-only source of a trusted precompiled image.
type CodeFile

///|
#borrow(path)
extern "c" fn open_code_file(path : Bytes, limit : Int32) -> CodeFile = "wasmoon_code_file_open"

///|
pub fn CodeFile::open(path : String, limit : Int32) -> CodeFile {
  let terminated = path + "\u0000"
  if @platform.is_windows() {
    open_code_file(
      @utf16.encode(terminated, bom=false, endianness=Little),
      limit,
    )
  } else {
    open_code_file(@utf8.encode(terminated), limit)
  }
}

///|
#borrow(self)
pub extern "c" fn CodeFile::available(self : CodeFile) -> Bool = "wasmoon_code_file_available"

///|
#borrow(self)
pub extern "c" fn CodeFile::size(self : CodeFile) -> Int64 = "wasmoon_code_file_size"

///|
#borrow(self)
pub extern "c" fn CodeFile::read(
  self : CodeFile,
  offset : Int32,
  size : Int32,
) -> Bytes = "wasmoon_code_file_read"

///|
#borrow(self)
pub extern "c" fn CodeFile::read_code(
  self : CodeFile,
  offset : Int32,
  size : Int32,
) -> FixedArray[Byte] = "wasmoon_code_file_read"

///|
#borrow(self)
pub extern "c" fn CodeFile::stage(
  self : CodeFile,
  offset : Int32,
  size : Int32,
  code_bytes : Int32,
) -> ExecCodeHandle = "wasmoon_stage_code_file"

///|
#borrow(self)
pub extern "c" fn CodeFile::word(self : CodeFile, offset : Int32) -> UInt32 = "wasmoon_code_file_word"

///|
#borrow(self)
pub extern "c" fn ExecCodeHandle::patch_mapped(
  self : ExecCodeHandle,
  offset : Int32,
  value : Int64,
  size : Int32,
) -> Bool = "wasmoon_patch_code_file"

///|
#borrow(self)
pub extern "c" fn ExecCodeHandle::seal_mapped(self : ExecCodeHandle) -> Bool = "wasmoon_seal_code_file"

///|
#borrow(code)
pub extern "c" fn alloc_exec_managed(
  code : FixedArray[Byte],
  size : Int32,
) -> ExecCodeHandle = "wasmoon_jit_alloc_exec_managed"

///|
pub extern "c" fn stage_exec_managed(
  size : Int32,
  code_bytes~ : Int32 = -1,
) -> ExecCodeHandle = "wasmoon_jit_stage_exec_managed"

///|
#borrow(exec_code, code)
pub extern "c" fn finalize_exec_managed(
  exec_code : ExecCodeHandle,
  code : FixedArray[Byte],
  size : Int32,
) -> Int32 = "wasmoon_jit_finalize_exec_managed"

///|
#borrow(self, offsets)
pub extern "c" fn ExecCodeHandle::retarget_nova_calls(
  self : ExecCodeHandle,
  offsets : FixedArray[Int32],
  stub : Int64,
  body : Int64,
) -> Unit = "wasmoon_retarget_nova_calls"

///|
#borrow(exec_code)
pub extern "c" fn release_exec_managed(exec_code : ExecCodeHandle) -> Int32 = "wasmoon_jit_release_exec_managed"

///|
#borrow(exec_code)
pub extern "c" fn exec_code_pointer(exec_code : ExecCodeHandle) -> Int64 = "wasmoon_jit_exec_code_ptr"

///|
#borrow(self, reservation)
pub extern "c" fn ExecCodeHandle::bind_reservation(
  self : ExecCodeHandle,
  reservation : Reservation,
) -> Bool = "wasmoon_exec_bind_reservation"
