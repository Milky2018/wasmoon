///|
fn main {
  let dir_fd = @p1.scratch()

  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()
  @p1.check(file_fd > 2)

  let file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()
  @p1.check(file_stat.size == 0)

  @p1.path_symlink("file", dir_fd, "symlink").unwrap()

  let sym_stat = @p1.path_filestat_get(dir_fd, 0, "symlink").unwrap()

  let precision = @p1.fs_time_precision()
  let sym_new_mtim = sym_stat.mtim - precision * 2
  @p1.path_filestat_set_times(
    dir_fd,
    0,
    "symlink",
    0,
    sym_new_mtim,
    @p1.FSTFLAGS_MTIM,
  ).unwrap()

  let modified_sym_stat = @p1.path_filestat_get(dir_fd, 0, "symlink").unwrap()

  @p1.check((modified_sym_stat.mtim - sym_new_mtim).abs() < precision)

  let unmodified_file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()

  @p1.check(unmodified_file_stat.mtim == file_stat.mtim)

  let deref_sym_stat = @p1.path_filestat_get(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "symlink",
  ).unwrap()
  @p1.check(deref_sym_stat.mtim == file_stat.mtim)

  @p1.path_filestat_set_times(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "symlink",
    0,
    sym_stat.mtim,
    @p1.FSTFLAGS_MTIM,
  ).unwrap()

  let new_file_stat = @p1.path_filestat_get(dir_fd, 0, "file").unwrap()

  @p1.check((new_file_stat.mtim - sym_stat.mtim).abs() < precision)

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "symlink").unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
