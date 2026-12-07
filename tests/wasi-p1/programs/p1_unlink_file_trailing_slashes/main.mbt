///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "dir").unwrap()

  let expected = @p1.platform_errnos(
    unix=@p1.ERRNO_ISDIR,
    macos=@p1.ERRNO_PERM,
    windows=@p1.ERRNO_ACCES,
  )
  for path in ["dir", "dir/"] {
    @p1.check(
      expected.contains(@p1.path_unlink_file(dir_fd, path).unwrap_err()),
    )
  }

  @p1.path_remove_directory(dir_fd, "dir").unwrap()

  @p1.create_file(dir_fd, "file")

  @p1.check(
    @p1.path_unlink_file(dir_fd, "file/").unwrap_err() == @p1.ERRNO_NOTDIR,
  )

  @p1.path_unlink_file(dir_fd, "file").unwrap()
}
