///|
fn main {
  let dir_fd = @p1.scratch()

  let fdflags = @p1.FDFLAGS_APPEND

  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    fdflags,
  ).unwrap()
  @p1.check(file_fd > 2)

  let fdstat = @p1.fd_fdstat_get(file_fd).unwrap()
  @p1.check((fdstat.fs_flags & @p1.FDFLAGS_APPEND) == @p1.FDFLAGS_APPEND)
  let sync_open = @p1.path_open(
    dir_fd,
    0,
    "file",
    0,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    @p1.FDFLAGS_SYNC,
  )
  if @p1.capabilities() {
    let sync_fd = sync_open.unwrap()
    let sync_stat = @p1.fd_fdstat_get(sync_fd).unwrap()
    @p1.check((sync_stat.fs_flags & @p1.FDFLAGS_SYNC) == @p1.FDFLAGS_SYNC)
    @p1.fd_close(sync_fd).unwrap()
  } else {
    @p1.check(sync_open == Err(@p1.ERRNO_NOTSUP))
  }
  let file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()
  @p1.check(file_stat.size == 0)

  let precision = @p1.fs_time_precision()
  let new_mtim = file_stat.mtim - 2 * precision
  @p1.path_filestat_set_times(dir_fd, 0, "file", 0, new_mtim, @p1.FSTFLAGS_MTIM).unwrap()

  let modified_file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()

  @p1.check((modified_file_stat.mtim - new_mtim).abs() < precision)

  @p1.check(
    @p1.path_filestat_set_times(
      dir_fd,
      0,
      "file",
      0,
      new_mtim,
      @p1.FSTFLAGS_MTIM | @p1.FSTFLAGS_MTIM_NOW,
    ).unwrap_err() ==
    @p1.ERRNO_INVAL,
  )

  let unmodified_file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()

  @p1.check((unmodified_file_stat.mtim - new_mtim).abs() < precision)

  @p1.check(
    @p1.path_filestat_set_times(
      dir_fd,
      0,
      "file",
      0,
      0,
      @p1.FSTFLAGS_ATIM | @p1.FSTFLAGS_ATIM_NOW,
    ).unwrap_err() ==
    @p1.ERRNO_INVAL,
  )

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
