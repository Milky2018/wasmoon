///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "source").unwrap()

  @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap()

  @p1.check(
    @p1.path_open(dir_fd, 0, "source", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_NOENT,
  )

  let mut fd = @p1.path_open(dir_fd, 0, "target", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap()
  @p1.check(fd > 2)

  @p1.fd_close(fd).unwrap()
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  @p1.path_create_directory(dir_fd, "source").unwrap()
  @p1.path_create_directory(dir_fd, "target").unwrap()
  @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap()

  @p1.check(
    @p1.path_open(dir_fd, 0, "source", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_NOENT,
  )

  fd = @p1.path_open(dir_fd, 0, "target", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap()
  @p1.check(fd > 2)

  @p1.fd_close(fd).unwrap()
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  @p1.path_create_directory(dir_fd, "source").unwrap()
  @p1.path_create_directory(dir_fd, "target").unwrap()
  @p1.create_file(dir_fd, "target/file")

  @p1.check(
    @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap_err() ==
    @p1.ERRNO_NOTEMPTY,
  )

  if @p1.has_env("RENAME_DIR_ONTO_FILE=1") {
    @p1.path_rename(dir_fd, "source", dir_fd, "target/file").unwrap()
    @p1.path_remove_directory(dir_fd, "target/file").unwrap()
  } else {
    @p1.check(
      @p1.path_rename(dir_fd, "source", dir_fd, "target/file").unwrap_err() ==
      @p1.ERRNO_NOTDIR,
    )
    @p1.path_unlink_file(dir_fd, "target/file").unwrap()
    @p1.path_remove_directory(dir_fd, "source").unwrap()
  }
  @p1.path_remove_directory(dir_fd, "target").unwrap()

  @p1.create_file(dir_fd, "source")
  @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap()

  @p1.check(
    @p1.path_open(dir_fd, 0, "source", 0, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_NOENT,
  )

  fd = @p1.path_open(dir_fd, 0, "target", 0, 0, 0, 0).unwrap()
  @p1.check(fd > 2)

  @p1.fd_close(fd).unwrap()
  @p1.path_unlink_file(dir_fd, "target").unwrap()

  @p1.create_file(dir_fd, "source")
  @p1.create_file(dir_fd, "target")

  @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap()

  @p1.check(
    @p1.path_open(dir_fd, 0, "source", 0, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_NOENT,
  )

  fd = @p1.path_open(dir_fd, 0, "target", 0, 0, 0, 0).unwrap()
  @p1.check(fd > 2)

  @p1.fd_close(fd).unwrap()
  @p1.path_unlink_file(dir_fd, "target").unwrap()

  @p1.create_file(dir_fd, "source")
  @p1.path_create_directory(dir_fd, "target").unwrap()

  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_ACCES] } else { [@p1.ERRNO_ISDIR] }).contains(
      @p1.path_rename(dir_fd, "source", dir_fd, "target").unwrap_err(),
    ),
  )

  @p1.path_remove_directory(dir_fd, "target").unwrap()
  @p1.path_unlink_file(dir_fd, "source").unwrap()
}
