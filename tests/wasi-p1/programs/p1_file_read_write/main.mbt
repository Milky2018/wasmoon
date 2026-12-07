///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let rights = @p1.RIGHTS_FD_READ |
      @p1.RIGHTS_FD_WRITE |
      @p1.additional_rights(
        @p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_TELL | @p1.RIGHTS_FD_FILESTAT_GET,
      )
    let fd = @p1.open_file(d, "file", rights, flags~, create=true)
    @p1.check_vector_io(fd, positioned=false, flags~)
    @p1.remove_file(d, "file", fd)
    let fd = @p1.open_file(d, "file2", rights, create=true)
    @p1.check(@p1.fd_tell(fd).unwrap() == 0)
    ignore(@p1.fd_seek(fd, 2, @p1.WHENCE_SET).unwrap())
    @p1.check(@p1.write(fd, b"", flags~).unwrap() == 0)
    @p1.check(
      @p1.fd_tell(fd).unwrap() == 2 &&
      @p1.fd_filestat_get(fd).unwrap().size == 0,
    )
    ignore(@p1.fd_seek(fd, 50, @p1.WHENCE_SET).unwrap())
    @p1.check(@p1.write(fd, b"\x00", flags~).unwrap() == 1)
    @p1.check(
      @p1.fd_tell(fd).unwrap() == 51 &&
      @p1.fd_filestat_get(fd).unwrap().size == 51,
    )
    @p1.remove_file(d, "file2", fd)
  }
}
