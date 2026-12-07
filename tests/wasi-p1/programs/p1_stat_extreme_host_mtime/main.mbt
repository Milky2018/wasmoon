///|
fn main {
  let d = @p1.scratch()
  let st = @p1.path_filestat_get(d, 0, "extreme.dat").unwrap()
  @p1.check(st.size == 5)
  let fd = @p1.open_file(d, "extreme.dat", @p1.RIGHTS_FD_READ)
  @p1.check(@p1.read(fd, 16).unwrap() == b"hello")
  @p1.fd_close(fd).unwrap()
}
