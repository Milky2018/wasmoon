///|
fn test_fd_filestat_set_size_rw(dir_fd : Int32) -> Unit {
  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ |
    @p1.RIGHTS_FD_WRITE |
    @p1.additional_rights(
      @p1.RIGHTS_FD_FILESTAT_GET |
      @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
      @p1.RIGHTS_FD_FILESTAT_SET_TIMES,
    ),
    0,
    0,
  ).unwrap()
  @p1.check(file_fd > 2)

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 0)

  @p1.fd_filestat_set_size(file_fd, 100).unwrap()

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 100)

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}

///|
fn test_fd_filestat_set_size_ro(dir_fd : Int32) -> Unit {
  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.additional_rights(
      @p1.RIGHTS_FD_FILESTAT_GET |
      @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
      @p1.RIGHTS_FD_FILESTAT_SET_TIMES,
    ),
    0,
    0,
  ).unwrap()
  @p1.fd_close(file_fd).unwrap()

  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    0,
    @p1.RIGHTS_FD_READ |
    @p1.additional_rights(
      @p1.RIGHTS_FD_FILESTAT_GET |
      @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
      @p1.RIGHTS_FD_FILESTAT_SET_TIMES,
    ),
    0,
    0,
  ).unwrap()

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 0)

  @p1.check(
    (if @p1.windows() {
      [@p1.ERRNO_ACCES]
    } else {
      [@p1.ERRNO_INVAL, @p1.ERRNO_ACCES]
    }).contains(@p1.fd_filestat_set_size(file_fd, 100).unwrap_err()),
  )

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 0)

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}

///|
fn test_fd_filestat_set_times(dir_fd : Int32, rights : Int64) -> Unit {
  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.additional_rights(
      @p1.RIGHTS_FD_FILESTAT_GET |
      @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
      @p1.RIGHTS_FD_FILESTAT_SET_TIMES,
    ),
    0,
    0,
  ).unwrap()
  @p1.fd_close(file_fd).unwrap()

  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    0,
    rights |
    @p1.additional_rights(
      @p1.RIGHTS_FD_FILESTAT_GET |
      @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
      @p1.RIGHTS_FD_FILESTAT_SET_TIMES,
    ),
    0,
    0,
  ).unwrap()

  let stat = @p1.fd_filestat_get(file_fd).unwrap()

  let old_atim = stat.atim
  let precision = @p1.fs_time_precision()
  let new_mtim = stat.mtim - precision * 2
  @p1.fd_filestat_set_times(file_fd, new_mtim, new_mtim, @p1.FSTFLAGS_MTIM).unwrap()

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 0)

  @p1.check((stat.mtim - new_mtim).abs() < precision)
  @p1.check((stat.atim - old_atim).abs() < precision)

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}

///|
fn main {
  let d = @p1.scratch()
  test_fd_filestat_set_size_rw(d)
  test_fd_filestat_set_size_ro(d)
  if !@p1.has_env("NO_DANGLING_FILESYSTEM") {
    test_fd_filestat_set_times(d, @p1.RIGHTS_FD_READ)
  }
  test_fd_filestat_set_times(d, @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE)
}
