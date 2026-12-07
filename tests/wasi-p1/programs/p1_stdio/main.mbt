///|
fn main {
  for fd in 0..<3 {
    ignore(@p1.fd_fdstat_get(fd).unwrap())
    @p1.check(@p1.fd_renumber(fd, fd + 100) == Err(@p1.ERRNO_BADF))
    @p1.fd_renumber(fd, fd).unwrap()
  }
}
