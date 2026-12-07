///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "target").unwrap()

  @p1.path_symlink("target", dir_fd, "symlink").unwrap()

  @p1.check(
    [@p1.ERRNO_LOOP, @p1.ERRNO_NOTDIR].contains(
      @p1.path_open(dir_fd, 0, "symlink", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap_err(),
    ),
  )

  @p1.check(
    [@p1.ERRNO_LOOP, @p1.ERRNO_ACCES].contains(
      @p1.path_open(dir_fd, 0, "symlink", 0, 0, 0, 0).unwrap_err(),
    ),
  )

  let file_fd = @p1.path_open(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "symlink",
    @p1.OFLAGS_DIRECTORY,
    0,
    0,
    0,
  ).unwrap()
  @p1.check(file_fd > 2)
  @p1.fd_close(file_fd).unwrap()

  @p1.path_unlink_file(dir_fd, "symlink").unwrap()
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  let file_fd = @p1.path_open(dir_fd, 0, "target", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap()
  @p1.fd_close(file_fd).unwrap()
  @p1.path_symlink("target", dir_fd, "symlink").unwrap()

  @p1.check(
    [@p1.ERRNO_LOOP, @p1.ERRNO_NOTDIR].contains(
      @p1.path_open(dir_fd, 0, "symlink", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap_err(),
    ),
  )

  @p1.check(
    @p1.path_open(dir_fd, 0, "symlink", 0, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_LOOP,
  )

  @p1.check(
    @p1.path_open(
      dir_fd,
      @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
      "symlink",
      @p1.OFLAGS_DIRECTORY,
      0,
      0,
      0,
    ).unwrap_err() ==
    @p1.ERRNO_NOTDIR,
  )

  @p1.path_unlink_file(dir_fd, "target").unwrap()
  @p1.path_unlink_file(dir_fd, "symlink").unwrap()
}
