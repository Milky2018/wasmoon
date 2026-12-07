///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let fd = @p1.open_file(
      d,
      "file",
      @p1.RIGHTS_FD_READ |
      @p1.RIGHTS_FD_WRITE |
      @p1.additional_rights(@p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_FDSTAT_SET_FLAGS),
      flags=flags | @p1.FDFLAGS_APPEND,
      create=true,
    )
    for i in 0..<3 {
      if i == 2 {
        @p1.fd_fdstat_set_flags(fd, flags).unwrap()
      }
      if i > 0 {
        ignore(@p1.fd_seek(fd, 0, @p1.WHENCE_SET).unwrap())
      }
      let data = Bytes::from_array(FixedArray::make(100, i.to_byte()))
      @p1.check(@p1.write(fd, data, flags~).unwrap() == 100)
      ignore(
        @p1.fd_seek(fd, if i == 1 { 100 } else { 0 }, @p1.WHENCE_SET).unwrap(),
      )
      @p1.check(@p1.read(fd, 100, flags~).unwrap() == data)
    }
    @p1.fd_close(fd).unwrap()
    @p1.check(@p1.path_filestat_get(d, 0, "file").unwrap().size == 200)
    @p1.path_unlink_file(d, "file").unwrap()
  }
}
