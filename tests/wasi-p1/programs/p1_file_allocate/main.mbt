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
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET | @p1.RIGHTS_FD_ALLOCATE),
    0,
    0,
  ).unwrap()
  @p1.check(file_fd > 2)

  let stat = @p1.fd_filestat_get(file_fd).unwrap()
  @p1.check(stat.size == 0)

  let result = @p1.fd_allocate(file_fd, 0, 100)
  if @p1.capabilities() {
    result.unwrap()
    @p1.check(@p1.fd_filestat_get(file_fd).unwrap().size == 100)
  } else {
    @p1.check(result == Err(@p1.ERRNO_NOTSUP))
    @p1.check(@p1.fd_filestat_get(file_fd).unwrap().size == 0)
  }
  @p1.fd_close(file_fd).unwrap()
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
