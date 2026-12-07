///|
fn main {
  let dir_fd = @p1.scratch()

  let file_fd = @p1.path_open(dir_fd, 0, "file", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap()

  @p1.check(
    @p1.path_open(file_fd, 0, "foo", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_NOTDIR,
  )
  @p1.fd_close(file_fd).unwrap()
}
