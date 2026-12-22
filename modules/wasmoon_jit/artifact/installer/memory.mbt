///|
using @jit_ffi {
  type ExecCodeHandle,
  alloc_exec_managed,
  stage_exec_managed,
  finalize_exec_managed,
  release_exec_managed,
  exec_code_pointer,
}

///|
/// GC-managed executable code block wrapper.
priv struct ExecCode(ExecCodeHandle)

///|
/// Allocate and copy code to executable memory (GC-managed).
fn ExecCode::try_alloc(
  code : Array[Byte],
  reservation~ : @jit_ffi.Reservation? = None,
) -> ExecCode? {
  let size = code.length()
  if size == 0 {
    return None
  }
  let bytes = FixedArray::makei(size, i => code[i])
  let ec = alloc_exec_managed(bytes, size)
  if exec_code_pointer(ec) != 0L {
    if reservation is Some(reservation) && !ec.bind_reservation(reservation) {
      return None
    }
    Some(ExecCode(ec))
  } else {
    None
  }
}

///|
fn ExecCode::try_stage(
  size : Int32,
  file~ : @exec_memory.CodeFile? = None,
  code_bytes~ : Int32 = size,
  offset_hint~ : UInt32 = 0U,
  reservation~ : @jit_ffi.Reservation? = None,
) -> ExecCode? {
  if size <= 0 {
    return None
  }
  let code = match file {
    Some(file) => file.stage(file.size().to_int() - size, size, code_bytes)
    None => stage_exec_managed(size, code_bytes~, offset_hint~)
  }
  if exec_code_pointer(code) == 0L {
    None
  } else {
    if reservation is Some(reservation) && !code.bind_reservation(reservation) {
      return None
    }
    Some(ExecCode(code))
  }
}

///|
fn ExecCode::finalize(self : ExecCode, image : FixedArray[Byte]?) -> Bool {
  match image {
    Some(bytes) => finalize_exec_managed(self.0, bytes, bytes.length()) == 0
    None => self.0.seal_mapped()
  }
}

///|
fn ExecCode::release(self : ExecCode) -> Bool {
  release_exec_managed(self.0) == 0
}

///|
/// Get the function pointer from this executable code.
fn ExecCode::ptr(self : ExecCode) -> Int64 {
  exec_code_pointer(self.0)
}
