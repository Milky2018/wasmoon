///|
fn main {
  let dir_fd = @p1.scratch()
  @p1.create_file(dir_fd, "file")
  @p1.check(
    @p1.path_open(
      dir_fd,
      0,
      "file",
      @p1.OFLAGS_CREAT | @p1.OFLAGS_EXCL,
      0,
      0,
      0,
    ).unwrap_err() ==
    @p1.ERRNO_EXIST,
  )
  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
