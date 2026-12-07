///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let rights = @p1.RIGHTS_FD_READ |
      @p1.RIGHTS_FD_WRITE |
      @p1.additional_rights(@p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_TELL)
    let fd = @p1.open_file(d, "file", rights, flags~, create=true)
    @p1.check(@p1.fd_tell(fd).unwrap() == 0)
    @p1.check(@p1.write(fd, b"\x00".repeat(100), flags~).unwrap() == 100)
    @p1.check(@p1.fd_tell(fd).unwrap() == 100)
    @p1.check(@p1.fd_seek(fd, -50, @p1.WHENCE_CUR).unwrap() == 50)
    @p1.check(@p1.fd_seek(fd, 0, @p1.WHENCE_SET).unwrap() == 0)
    @p1.check(@p1.fd_seek(fd, 1000, @p1.WHENCE_CUR).unwrap() == 1000)
    @p1.check(@p1.fd_seek(fd, -2000, @p1.WHENCE_CUR) == Err(@p1.ERRNO_INVAL))
    ignore(@p1.fd_seek(fd, 0, @p1.WHENCE_SET).unwrap())
    @p1.check(@p1.read(fd, 100, flags~).unwrap().length() == 100)
    @p1.check(@p1.fd_tell(fd).unwrap() == 100)
    @p1.remove_file(d, "file", fd)
    let append = @p1.open_file(
      d,
      "file2",
      rights,
      flags=flags | @p1.FDFLAGS_APPEND,
      create=true,
    )
    @p1.check(
      @p1.fd_seek(append, 0, @p1.WHENCE_CUR).unwrap() == 0 &&
      @p1.fd_tell(append).unwrap() == 0,
    )
    @p1.check(@p1.write(append, b"\x00".repeat(100), flags~).unwrap() == 100)
    @p1.check(
      @p1.fd_seek(append, 0, @p1.WHENCE_CUR).unwrap() == 100 &&
      @p1.fd_tell(append).unwrap() == 100,
    )
    @p1.remove_file(d, "file2", append)
  }
}
