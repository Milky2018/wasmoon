///|
fn main {
  let dir_fd = @p1.scratch()
  if !@p1.has_env("NO_DANGLING_FILESYSTEM=1") {
    @p1.check(
      @p1.path_symlink("source", dir_fd, "target/").unwrap_err() ==
      @p1.ERRNO_NOENT,
    )

    @p1.path_symlink("source", dir_fd, "target").unwrap()
    @p1.path_unlink_file(dir_fd, "target").unwrap()
  }

  @p1.path_create_directory(dir_fd, "target").unwrap()
  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_NOENT] } else { [@p1.ERRNO_EXIST] }).contains(
      @p1.path_symlink("source", dir_fd, "target/").unwrap_err(),
    ),
  )
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  @p1.path_create_directory(dir_fd, "target").unwrap()
  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_NOENT] } else { [@p1.ERRNO_EXIST] }).contains(
      @p1.path_symlink("source", dir_fd, "target").unwrap_err(),
    ),
  )
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  @p1.create_file(dir_fd, "target")

  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_NOENT] } else { [@p1.ERRNO_NOTDIR] }).contains(
      @p1.path_symlink("source", dir_fd, "target/").unwrap_err(),
    ),
  )
  @p1.path_unlink_file(dir_fd, "target").unwrap()

  @p1.create_file(dir_fd, "target")

  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_NOENT] } else { [@p1.ERRNO_EXIST] }).contains(
      @p1.path_symlink("source", dir_fd, "target").unwrap_err(),
    ),
  )
  @p1.path_unlink_file(dir_fd, "target").unwrap()
}
