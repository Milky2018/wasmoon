///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "dir").unwrap()

  let expected = if @p1.windows() {
    @p1.ERRNO_ACCES
  } else if @p1.has_env("ERRNO_MODE_MACOS=1") {
    @p1.ERRNO_PERM
  } else {
    @p1.ERRNO_ISDIR
  }
  for path in ["dir", "dir/"] {
    @p1.check(@p1.path_unlink_file(dir_fd, path) == Err(expected))
  }

  @p1.path_remove_directory(dir_fd, "dir").unwrap()

  @p1.create_file(dir_fd, "file")

  @p1.check(
    @p1.path_unlink_file(dir_fd, "file/").unwrap_err() == @p1.ERRNO_NOTDIR,
  )

  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
