///|
fn strings(env : Bool) -> Array[String] {
  let count = buffer(4)
  let size = buffer(4)
  (if env {
    environ_sizes_get(count, size)
  } else {
    args_sizes_get(count, size)
  }).unwrap()
  let pointers = buffer(4 * i32(count, 0))
  let data = buffer(i32(size, 0))
  (if env { environ_get(pointers, data) } else { args_get(pointers, data) }).unwrap()
  let bytes = Bytes::from_array(data)
  Array::makei(i32(count, 0), i => {
    let start = i32(pointers, 4 * i) - address(data)
    let mut end = start
    while bytes[end] != 0 {
      end += 1
    }
    @utf8.decode_lossy(bytes[start:end])
  })
}

///|
pub fn args() -> Array[String] {
  strings(false)
}

///|
let environment : Array[String] = strings(true)

///|
fn env_value(key : String) -> StringView? {
  for entry in environment {
    if entry.split_once("=") is Some((k, v)) && k == key[:] {
      return Some(v)
    }
  }
  None
}

///|
pub fn has_env(key : String) -> Bool {
  env_value(key) is Some(_)
}

///|
pub fn fs_time_precision() -> Int64 {
  match env_value("FS_TIME_PRECISION") {
    None => 100L
    Some(value) =>
      (@string.parse_uint64(value) catch {
        _ => abort("invalid FS_TIME_PRECISION")
      }).reinterpret_as_int64()
  }
}

///|
pub fn upstream() -> Bool {
  env_value("P1_PROFILE") == Some("upstream")
}

///|
pub fn capabilities() -> Bool {
  env_value("P1_PROFILE") == Some("capabilities")
}

///|
pub fn windows() -> Bool {
  !has_env("ERRNO_MODE_UNIX") &&
  !has_env("ERRNO_MODE_MACOS") &&
  has_env("ERRNO_MODE_WINDOWS")
}

///|
pub fn platform_errnos(
  unix~ : Int32,
  windows~ : Int32,
  macos~ : Int32 = unix,
) -> Array[Int32] {
  if has_env("ERRNO_MODE_UNIX") {
    [unix]
  } else if has_env("ERRNO_MODE_MACOS") {
    [macos]
  } else if has_env("ERRNO_MODE_WINDOWS") {
    [windows]
  } else {
    [unix, macos, windows]
  }
}

///|
pub fn scratch(path~ : String = args()[1]) -> Int32 {
  for fd = 3; ; fd = fd + 1 {
    guard fd_prestat_get(fd).unwrap() is Some(n) else { continue }
    let b = buffer(n)
    if fd_prestat_dir_name(fd, b, n) is Ok(_) &&
      Bytes::from_array(b) == utf8(path) {
      let (base, inh) = if upstream() {
        (0L, 0L)
      } else {
        let st = fd_fdstat_get(fd).unwrap()
        (st.fs_rights_base & st.fs_rights_inheriting, st.fs_rights_inheriting)
      }
      break path_open(fd, 0, ".", OFLAGS_DIRECTORY, base, inh, 0).unwrap()
    }
  }
}

///|
pub fn create_file(dir : Int32, name : String) -> Unit {
  let fd = path_open(dir, 0, name, OFLAGS_CREAT, 0, 0, 0).unwrap()
  check(fd > 2)
  fd_close(fd).unwrap()
}

///|
#callsite(autofill(loc))
pub fn check(ok : Bool, loc~ : SourceLoc) -> Unit {
  if !ok {
    abort("WASI assertion failed at " + loc.to_string())
  }
}

///|
pub fn open_file(
  d : Int32,
  name : String,
  rights : Int64,
  create~ : Bool = false,
  flags~ : Int32 = 0,
) -> Int32 {
  let fd = path_open(
    d,
    0,
    name,
    if create {
      OFLAGS_CREAT
    } else {
      0
    },
    rights,
    0,
    flags,
  ).unwrap()
  check(fd > 2)
  fd
}

///|
pub fn remove_file(d : Int32, name : String, fd : Int32) -> Unit {
  fd_close(fd).unwrap()
  path_unlink_file(d, name).unwrap()
}

///|
pub fn isatty(fd : Int32) -> Bool {
  let st = fd_fdstat_get(fd).unwrap()
  st.fs_filetype == FILETYPE_CHARACTER_DEVICE &&
  (st.fs_rights_base & (RIGHTS_FD_SEEK | RIGHTS_FD_TELL)) == 0
}

///|
pub fn readonly_contents(dir : Int32, flags : Int32) -> Unit {
  let fd = open_file(dir, "test.txt", RIGHTS_FD_READ, flags~)
  check(read(fd, 100, flags~).unwrap() == b"read only test file\n")
  fd_close(fd).unwrap()
}

///|
pub fn denied_readonly() -> Int32 {
  if upstream() {
    ERRNO_PERM
  } else {
    ERRNO_NOTCAPABLE
  }
}

///|
pub fn utf8(text : String) -> Bytes {
  @utf8.encode(text)
}

///|
/// Rights added by the explicit-rights and capabilities fixtures.
pub fn additional_rights(rights : Int64) -> Int64 {
  if upstream() {
    0L
  } else {
    rights
  }
}

///|
pub fn io_denied(errno : Int32) -> Bool {
  if upstream() {
    [ERRNO_PERM, ERRNO_BADF, ERRNO_ACCES].contains(errno)
  } else {
    errno == ERRNO_NOTCAPABLE
  }
}
