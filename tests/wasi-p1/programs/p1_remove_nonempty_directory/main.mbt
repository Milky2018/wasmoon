///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "dir").unwrap()

  @p1.path_create_directory(dir_fd, "dir/nested").unwrap()

  @p1.check(
    @p1.path_remove_directory(dir_fd, "dir").unwrap_err() == @p1.ERRNO_NOTEMPTY,
  )

  @p1.path_remove_directory(dir_fd, "dir/nested").unwrap()
  @p1.path_remove_directory(dir_fd, "dir").unwrap()
}
