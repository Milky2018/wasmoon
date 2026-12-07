///|
fn main {
  let dir_fd = @p1.scratch()
  let _fd = @p1.path_open(dir_fd, 0, ".", 0, 0, 0, @p1.FDFLAGS_NONBLOCK).unwrap()
}
