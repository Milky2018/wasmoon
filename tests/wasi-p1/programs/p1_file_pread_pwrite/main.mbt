///|
fn main {
  let d = @p1.scratch()
  let flags = 0
  let rights = @p1.RIGHTS_FD_READ |
    @p1.RIGHTS_FD_WRITE |
    @p1.additional_rights(
      @p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_TELL | @p1.RIGHTS_FD_FILESTAT_GET,
    )
  let fd = @p1.open_file(d, "file", rights, flags~, create=true)
  @p1.check_vector_io(fd, positioned=true)
  @p1.remove_file(d, "file", fd)
  let fd = @p1.open_file(d, "file2", rights, create=true)
  @p1.check(@p1.fd_tell(fd).unwrap() == 0)
  @p1.check(
    @p1.transfer(fd, [@p1.buffer(0)], write=true, offset=50).unwrap() == 0,
  )
  @p1.check(
    @p1.fd_tell(fd).unwrap() == 0 && @p1.fd_filestat_get(fd).unwrap().size == 0,
  )
  @p1.check(
    @p1.transfer(fd, [@p1.buffer(1)], write=true, offset=50).unwrap() == 1,
  )
  @p1.check(
    @p1.fd_tell(fd).unwrap() == 0 && @p1.fd_filestat_get(fd).unwrap().size == 51,
  )
  @p1.remove_file(d, "file2", fd)
  let fd = @p1.open_file(
    d,
    "file3",
    rights,
    create=true,
    flags=@p1.FDFLAGS_APPEND,
  )
  for pos in [50L, 0L] {
    @p1.check(
      @p1.transfer(fd, [@p1.buffer(1)], write=true, offset=pos).unwrap() == 1,
    )
    @p1.check(
      @p1.fd_filestat_get(fd).unwrap().size == (if pos == 50 { 1L } else { 2L }),
    )
  }
  @p1.remove_file(d, "file3", fd)
}
