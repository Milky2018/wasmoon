///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let fd = @p1.open_file(
      d,
      "test.txt",
      @p1.RIGHTS_FD_WRITE,
      flags~,
      create=true,
    )
    let content = b"this content will be truncated!"
    @p1.check(@p1.write(fd, content, flags~).unwrap() == content.length())
    @p1.fd_close(fd).unwrap()
    let fd = @p1.path_open(
      d,
      0,
      "test.txt",
      @p1.OFLAGS_CREAT | @p1.OFLAGS_TRUNC,
      @p1.RIGHTS_FD_WRITE | @p1.RIGHTS_FD_READ,
      0,
      flags,
    ).unwrap()
    @p1.check(@p1.read(fd, 100, flags~).unwrap().length() == 0)
    @p1.fd_close(fd).unwrap()
  }
}
