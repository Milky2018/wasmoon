///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let reader = @p1.open_file(
      d,
      "file",
      @p1.RIGHTS_FD_READ,
      flags~,
      create=true,
    )
    let writer = @p1.open_file(d, "file", @p1.RIGHTS_FD_WRITE, flags~)
    @p1.check(@p1.write(writer, b"\x01", flags~).unwrap() == 1)
    @p1.check(@p1.read(reader, 1, flags~).unwrap() == b"\x01")
    @p1.fd_close(writer).unwrap()
    @p1.remove_file(d, "file", reader)
  }
}
