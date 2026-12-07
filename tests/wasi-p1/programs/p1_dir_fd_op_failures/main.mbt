///|
fn main {
  let fd = @p1.scratch()
  @p1.check(@p1.fd_filestat_get(fd).unwrap().filetype == @p1.FILETYPE_DIRECTORY)
  let (preopen, n) = for i = 3; ; i = i + 1 {
    if @p1.fd_prestat_get(i).unwrap() is Some(n) {
      break (i, n)
    }
  }
  @p1.check(
    @p1.fd_prestat_dir_name(preopen, @p1.buffer(0), 0) ==
    Err(@p1.ERRNO_NAMETOOLONG),
  )
  @p1.fd_prestat_dir_name(preopen, @p1.buffer(n + 1), n + 1).unwrap()
  for write in [false, true] {
    @p1.check(
      @p1.transfer(fd, [@p1.buffer(128)], write~) == Err(@p1.ERRNO_BADF),
    )
    @p1.check(
      @p1.transfer(fd, [@p1.buffer(128)], write~, offset=0) ==
      Err(@p1.ERRNO_BADF),
    )
  }
  for how in [@p1.WHENCE_SET, @p1.WHENCE_CUR, @p1.WHENCE_END] {
    @p1.check(@p1.fd_seek(fd, 0, how) == Err(@p1.ERRNO_BADF))
  }
  @p1.check(@p1.fd_tell(fd) == Err(@p1.ERRNO_BADF))
  for
    status in [
      @p1.fd_advise(fd, 0, 0, @p1.ADVICE_DONTNEED),
      @p1.fd_allocate(fd, 0, 0),
      @p1.fd_datasync(fd),
      @p1.fd_sync(fd),
      @p1.fd_fdstat_set_flags(fd, @p1.FDFLAGS_NONBLOCK),
      @p1.fd_filestat_set_size(fd, 0),
    ] {
    @p1.check(status == Err(@p1.ERRNO_BADF))
  }
}
