///|
fn main {
  let dir_fd = @p1.scratch()
  if !@p1.has_env("NO_DANGLING_FILESYSTEM=1") {
    @p1.path_symlink("target", dir_fd, "symlink").unwrap()

    @p1.check(
      [@p1.ERRNO_NOTDIR, @p1.ERRNO_LOOP, @p1.ERRNO_NOENT].contains(
        @p1.path_open(dir_fd, 0, "symlink", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap_err(),
      ),
    )

    @p1.check(
      [@p1.ERRNO_LOOP, @p1.ERRNO_NOENT].contains(
        @p1.path_open(dir_fd, 0, "symlink", 0, 0, 0, 0).unwrap_err(),
      ),
    )

    @p1.path_unlink_file(dir_fd, "symlink").unwrap()
  }
}
