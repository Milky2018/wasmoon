///|
fn main {
  let dir_fd = @p1.scratch()
  if !@p1.has_env("NO_DANGLING_FILESYSTEM=1") {
    let fd = @p1.path_open(dir_fd, 0, "file", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap()
    @p1.fd_close(fd).unwrap()
    let file_fd = @p1.path_open(dir_fd, 0, "file", 0, 0, 0, 0).unwrap()
    @p1.check(file_fd > 2)
    @p1.path_unlink_file(dir_fd, "file").unwrap()
    let fd = @p1.path_open(dir_fd, 0, "file", @p1.OFLAGS_CREAT, 0, 0, 0).unwrap()
    @p1.fd_close(fd).unwrap()

    @p1.path_create_directory(dir_fd, "subdir").unwrap()
    let subdir_fd = @p1.path_open(
      dir_fd,
      0,
      "subdir",
      @p1.OFLAGS_DIRECTORY,
      0,
      0,
      0,
    ).unwrap()
    @p1.check(subdir_fd > 2)
    @p1.path_remove_directory(dir_fd, "subdir").unwrap()
    @p1.path_create_directory(dir_fd, "subdir").unwrap()
  }
}
