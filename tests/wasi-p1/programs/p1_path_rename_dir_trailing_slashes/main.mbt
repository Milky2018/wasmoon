///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "source").unwrap()
  @p1.path_rename(dir_fd, "source/", dir_fd, "target").unwrap()
  @p1.path_rename(dir_fd, "target", dir_fd, "source/").unwrap()
  @p1.path_rename(dir_fd, "source/", dir_fd, "target/").unwrap()
  @p1.path_rename(dir_fd, "target", dir_fd, "source").unwrap()
  @p1.path_remove_directory(dir_fd, "source").unwrap()
}
