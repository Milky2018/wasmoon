///|
extern "c" fn c_probe_host_symlink() -> Bytes = "wasmoon_test_probe_host_symlink"

///|
extern "c" fn c_host_symlinks_required() -> Bool = "wasmoon_test_host_symlinks_required"

///|
/// Report whether this process may create host symbolic links.
///
/// Windows permits symlink creation only with `SeCreateSymbolicLinkPrivilege`
/// or Developer Mode. Tests whose fixtures need host symlinks return early when
/// this is false. Any creation failure other than a missing privilege reports
/// `true`, so the test itself still surfaces the actual error. Cleanup failure
/// after creating the probe link always fails immediately with the link path
/// and Win32 error code.
///
/// Setting `WASMOON_TEST_REQUIRE_SYMLINKS` to a non-empty value other than `0`
/// turns an unavailable result into a failure, so CI cannot skip these tests.
pub fn host_symlinks_available() -> Bool raise {
  let status = c_probe_host_symlink()
  if status.is_empty() {
    return true
  }
  if status.length() == 1 && status[0] == b'\x00' {
    if c_host_symlinks_required() {
      fail(
        "host symbolic links are unavailable, but WASMOON_TEST_REQUIRE_SYMLINKS is set",
      )
    }
    return false
  }
  fail(@utf8.decode_lossy(status))
}
