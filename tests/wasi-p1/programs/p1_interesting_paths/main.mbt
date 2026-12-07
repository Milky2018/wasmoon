///|
fn test_interesting_paths(dir_fd : Int32, arg : String) -> Unit {
  @p1.path_create_directory(dir_fd, "dir").unwrap()

  @p1.path_create_directory(dir_fd, "dir/nested").unwrap()

  @p1.create_file(dir_fd, "dir/nested/file")

  @p1.check(
    @p1.path_open(dir_fd, 0, "/dir/nested/file", 0, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_PERM,
  )

  let mut file_fd = @p1.path_open(
    dir_fd, 0, "dir/.//nested/../../dir/nested/../nested///./file", 0, 0, 0, 0,
  ).unwrap()
  @p1.check(file_fd > 2)
  @p1.fd_close(file_fd).unwrap()

  @p1.check(
    (if @p1.windows() { [@p1.ERRNO_NOENT] } else { [@p1.ERRNO_INVAL] }).contains(
      @p1.path_open(dir_fd, 0, "dir/nested/file\u0000", 0, 0, 0, 0).unwrap_err(),
    ),
  )

  @p1.check(
    [@p1.ERRNO_NOTDIR, @p1.ERRNO_NOENT].contains(
      @p1.path_open(dir_fd, 0, "dir/nested/file/", 0, 0, 0, 0).unwrap_err(),
    ),
  )

  @p1.check(
    [@p1.ERRNO_NOTDIR, @p1.ERRNO_NOENT].contains(
      @p1.path_open(dir_fd, 0, "dir/nested/file///", 0, 0, 0, 0).unwrap_err(),
    ),
  )

  file_fd = @p1.path_open(dir_fd, 0, "dir/nested/", 0, 0, 0, 0).unwrap()
  @p1.check(file_fd > 2)
  @p1.fd_close(file_fd).unwrap()

  file_fd = @p1.path_open(dir_fd, 0, "dir/nested///", 0, 0, 0, 0).unwrap()
  @p1.check(file_fd > 2)
  @p1.fd_close(file_fd).unwrap()

  let bad_path = "dir/nested/../../../\{arg}/dir/nested/file"
  @p1.check(
    @p1.path_open(dir_fd, 0, bad_path, 0, 0, 0, 0).unwrap_err() ==
    @p1.ERRNO_PERM,
  )
  @p1.path_unlink_file(dir_fd, "dir/nested/file").unwrap()
  @p1.path_remove_directory(dir_fd, "dir/nested").unwrap()
  @p1.path_remove_directory(dir_fd, "dir").unwrap()
}

///|
fn main {
  test_interesting_paths(@p1.scratch(), @p1.args()[1])
}
