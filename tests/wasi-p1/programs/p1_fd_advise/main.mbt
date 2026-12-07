///|
fn main {
  let dir_fd = @p1.scratch()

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
      @p1.RIGHTS_FD_ADVISE,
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

  @p1.fd_advise(file_fd, 10, 50, @p1.ADVICE_NORMAL).unwrap()

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 100)

  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
