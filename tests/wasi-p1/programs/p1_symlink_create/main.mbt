///|
fn create_symlink_to_file(dir_fd : Int32) -> Unit {
  let target_fd = @p1.path_open(dir_fd, 0, "target", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap()
  @p1.fd_close(target_fd).unwrap()

  @p1.path_symlink("target", dir_fd, "symlink").unwrap()

  let target_file_via_symlink = @p1.path_open(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "symlink",
    0,
    0,
    0,
    0,
  ).unwrap()
  @p1.check(target_file_via_symlink > 2)
  @p1.fd_close(target_file_via_symlink).unwrap()

  @p1.path_unlink_file(dir_fd, "symlink").unwrap()
  @p1.path_unlink_file(dir_fd, "target").unwrap()
}

///|
fn create_symlink_to_directory(dir_fd : Int32) -> Unit {
  @p1.path_create_directory(dir_fd, "target").unwrap()

  @p1.path_symlink("target", dir_fd, "symlink").unwrap()

  let target_dir_via_symlink = @p1.path_open(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "symlink",
    @p1.OFLAGS_DIRECTORY,
    0,
    0,
    0,
  ).unwrap()
  @p1.check(target_dir_via_symlink > 2)
  @p1.fd_close(target_dir_via_symlink).unwrap()

  @p1.path_unlink_file(dir_fd, "symlink").unwrap()
  @p1.path_remove_directory(dir_fd, "target").unwrap()
}

///|
fn create_symlink_to_root(dir_fd : Int32) -> Unit {
  ignore(@p1.path_symlink("/", dir_fd, "symlink").unwrap_err())
}

///|
fn main {
  let dir_fd = @p1.scratch()
  create_symlink_to_file(dir_fd)
  create_symlink_to_directory(dir_fd)
  create_symlink_to_root(dir_fd)
}
