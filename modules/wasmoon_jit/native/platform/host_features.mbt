///|
#cfg(platform="windows")
pub fn is_windows() -> Bool {
  true
}

///|
#cfg(not(platform="windows"))
pub fn is_windows() -> Bool {
  false
}

///|
/// Host architecture tag used by native JIT artifacts.
pub extern "c" fn target_arch() -> Int32 = "wasmoon_jit_host_target_arch"

///|
pub extern "c" fn operating_system_abi_tag() -> Int32 = "wasmoon_jit_host_operating_system_abi"

///|
pub extern "c" fn has_aarch64_lse() -> Bool = "wasmoon_jit_host_has_aarch64_lse"

///|
#borrow(from_utf8, to_utf8)
extern "c" fn raw_atomic_replace_file(
  from_utf8 : Bytes,
  from_len : Int32,
  to_utf8 : Bytes,
  to_len : Int32,
) -> Int32 = "wasmoon_jit_atomic_replace_file"

///|
pub fn atomic_replace_file(from_path : String, to_path : String) -> Bool {
  let from_utf8 = @utf8.encode(from_path)
  let to_utf8 = @utf8.encode(to_path)
  raw_atomic_replace_file(
    from_utf8,
    from_utf8.length(),
    to_utf8,
    to_utf8.length(),
  ) !=
  0
}
