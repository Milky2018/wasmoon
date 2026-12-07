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
pub fn has_env(entry : String) -> Bool {
  environment.contains(entry)
}

///|
pub fn upstream() -> Bool {
  has_env("P1_PROFILE=upstream")
}

///|
pub fn capabilities() -> Bool {
  has_env("P1_PROFILE=capabilities")
}

///|
pub fn windows() -> Bool {
  has_env("ERRNO_MODE_WINDOWS=1")
}

///|
pub fn scratch(path~ : String = args()[1]) -> Int32 {
  for fd = 3; ; fd = fd + 1 {
    let n = fd_prestat_get(fd).unwrap()
    let b = buffer(n)
    fd_prestat_dir_name(fd, b, n).unwrap()
    if @utf8.decode_lossy(Bytes::from_array(b)) == path {
      let st = fd_fdstat_get(fd).unwrap()
      let inh = if upstream() { 0L } else { st.fs_rights_inheriting }
      break path_open(
        fd,
        0,
        ".",
        OFLAGS_DIRECTORY,
        st.fs_rights_base & inh,
        inh,
        0,
      ).unwrap()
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
  check(read(fd, 100).unwrap() == b"read only test file\n")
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
