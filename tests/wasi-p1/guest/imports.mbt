///|
pub fn raw_fd_close(fd : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_close"

///|
fn raw_fd_renumber(fd : Int32, to : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_renumber"

///|
#unsafe_skip_stub_check
#borrow(name)
fn raw_fd_prestat_dir_name(
  fd : Int32,
  name : FixedArray[Byte],
  len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "fd_prestat_dir_name"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_fd_prestat_get(fd : Int32, result : FixedArray[Byte]) -> Int32 = "wasi_snapshot_preview1" "fd_prestat_get"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_fd_fdstat_get(fd : Int32, result : FixedArray[Byte]) -> Int32 = "wasi_snapshot_preview1" "fd_fdstat_get"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_fd_filestat_get(fd : Int32, result : FixedArray[Byte]) -> Int32 = "wasi_snapshot_preview1" "fd_filestat_get"

///|
fn raw_fd_fdstat_set_flags(fd : Int32, flags : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_fdstat_set_flags"

///|
fn raw_fd_filestat_set_size(fd : Int32, size : Int64) -> Int32 = "wasi_snapshot_preview1" "fd_filestat_set_size"

///|
fn raw_fd_filestat_set_times(
  fd : Int32,
  atim : Int64,
  mtim : Int64,
  flags : Int32,
) -> Int32 = "wasi_snapshot_preview1" "fd_filestat_set_times"

///|
fn raw_fd_allocate(fd : Int32, offset : Int64, len : Int64) -> Int32 = "wasi_snapshot_preview1" "fd_allocate"

///|
fn raw_fd_advise(
  fd : Int32,
  offset : Int64,
  len : Int64,
  advice : Int32,
) -> Int32 = "wasi_snapshot_preview1" "fd_advise"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_fd_seek(
  fd : Int32,
  offset : Int64,
  whence : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_seek"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_fd_tell(fd : Int32, result : FixedArray[Byte]) -> Int32 = "wasi_snapshot_preview1" "fd_tell"

///|
fn raw_fd_sync(fd : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_sync"

///|
fn raw_fd_datasync(fd : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_datasync"

///|
#unsafe_skip_stub_check
#borrow(path, result)
pub fn raw_path_open(
  fd : Int32,
  lookup : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
  flags : Int32,
  rights : Int64,
  inheriting : Int64,
  fdflags : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "path_open"

///|
#unsafe_skip_stub_check
#borrow(path)
fn raw_path_create_directory(
  fd : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_create_directory"

///|
#unsafe_skip_stub_check
#borrow(path)
fn raw_path_remove_directory(
  fd : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_remove_directory"

///|
#unsafe_skip_stub_check
#borrow(path)
fn raw_path_unlink_file(
  fd : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_unlink_file"

///|
#unsafe_skip_stub_check
#borrow(src, dst)
fn raw_path_rename(
  fd : Int32,
  src : FixedArray[Byte],
  src_len : Int32,
  to_fd : Int32,
  dst : FixedArray[Byte],
  dst_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_rename"

///|
#unsafe_skip_stub_check
#borrow(src, dst)
fn raw_path_link(
  fd : Int32,
  lookup : Int32,
  src : FixedArray[Byte],
  src_len : Int32,
  to_fd : Int32,
  dst : FixedArray[Byte],
  dst_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_link"

///|
#unsafe_skip_stub_check
#borrow(src, dst)
fn raw_path_symlink(
  src : FixedArray[Byte],
  src_len : Int32,
  fd : Int32,
  dst : FixedArray[Byte],
  dst_len : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_symlink"

///|
#unsafe_skip_stub_check
#borrow(path, buf, result)
fn raw_path_readlink(
  fd : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
  buf : FixedArray[Byte],
  len : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "path_readlink"

///|
#unsafe_skip_stub_check
#borrow(path, result)
fn raw_path_filestat_get(
  fd : Int32,
  lookup : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "path_filestat_get"

///|
#unsafe_skip_stub_check
#borrow(path)
fn raw_path_filestat_set_times(
  fd : Int32,
  lookup : Int32,
  path : FixedArray[Byte],
  path_len : Int32,
  atim : Int64,
  mtim : Int64,
  flags : Int32,
) -> Int32 = "wasi_snapshot_preview1" "path_filestat_set_times"

///|
#unsafe_skip_stub_check
#borrow(buf, result)
fn raw_fd_readdir(
  fd : Int32,
  buf : FixedArray[Byte],
  len : Int32,
  cookie : Int64,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_readdir"

///|
fn raw_sched_yield() -> Int32 = "wasi_snapshot_preview1" "sched_yield"

///|
#unsafe_skip_stub_check
#borrow(buf)
fn raw_random_get(buf : FixedArray[Byte], len : Int32) -> Int32 = "wasi_snapshot_preview1" "random_get"

///|
#unsafe_skip_stub_check
#borrow(result)
fn raw_clock_time_get(
  id : Int32,
  precision : Int64,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "clock_time_get"

///|
#unsafe_skip_stub_check
#borrow(subscriptions, events, result)
fn raw_poll_oneoff(
  subscriptions : FixedArray[Byte],
  events : FixedArray[Byte],
  count : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "poll_oneoff"

///|
#unsafe_skip_stub_check
#borrow(count, size)
fn raw_environ_sizes_get(
  count : FixedArray[Byte],
  size : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "environ_sizes_get"

///|
#unsafe_skip_stub_check
#borrow(pointers, data)
fn raw_environ_get(
  pointers : FixedArray[Byte],
  data : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "environ_get"

///|
#unsafe_skip_stub_check
#borrow(count, size)
fn raw_args_sizes_get(
  count : FixedArray[Byte],
  size : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "args_sizes_get"

///|
#unsafe_skip_stub_check
#borrow(pointers, data)
fn raw_args_get(pointers : FixedArray[Byte], data : FixedArray[Byte]) -> Int32 = "wasi_snapshot_preview1" "args_get"

///|
#unsafe_skip_stub_check
#borrow(iovs, result)
fn raw_fd_write(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_write"

///|
#unsafe_skip_stub_check
#borrow(iovs, result)
fn raw_fd_read(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_read"

///|
#unsafe_skip_stub_check
#borrow(iovs, result)
fn raw_fd_pwrite(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  offset : Int64,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_pwrite"

///|
#unsafe_skip_stub_check
#borrow(iovs, result)
fn raw_fd_pread(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  offset : Int64,
  result : FixedArray[Byte],
) -> Int32 = "wasi_snapshot_preview1" "fd_pread"
