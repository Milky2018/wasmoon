///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "dir").unwrap()

  let fd = @p1.path_open(dir_fd, 0, "dir", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap()
  @p1.check(fd > 2)

  @p1.check(@p1.fd_seek(fd, 0, @p1.WHENCE_CUR).unwrap_err() == @p1.ERRNO_BADF)

  @p1.fd_close(fd).unwrap()
  @p1.path_remove_directory(dir_fd, "dir").unwrap()
}
