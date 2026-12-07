///|
fn main {
  let dir_fd = @p1.scratch()
  @p1.check(
    @p1.path_open(
      dir_fd, 0, "file", 0, // not passing O_CREAT here
       0, 0, 0,
    ).unwrap_err() ==
    @p1.ERRNO_NOENT,
  )
}
