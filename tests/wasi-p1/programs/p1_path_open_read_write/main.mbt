///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    @p1.create_file(d, "file")
    let ro = @p1.open_file(
      d,
      "file",
      @p1.RIGHTS_FD_READ |
      @p1.additional_rights(@p1.RIGHTS_FD_TELL | @p1.RIGHTS_FD_FILESTAT_GET),
      flags~,
    )
    let st = @p1.fd_fdstat_get(ro).unwrap()
    @p1.check(
      (st.fs_rights_base & @p1.RIGHTS_FD_READ) != 0 &&
      (st.fs_rights_base & @p1.RIGHTS_FD_WRITE) == 0,
    )
    let b = FixedArray::make(100, (0xA5 : Byte))
    let data = b"\x01".repeat(50)
    @p1.check(@p1.transfer(ro, [b], write=false, flags~).unwrap() == 0)
    @p1.check(@p1.io_denied(@p1.write(ro, data, flags~).unwrap_err()))
    if !@p1.upstream() {
      @p1.check(
        @p1.fd_tell(ro).unwrap() == 0 &&
        @p1.fd_filestat_get(ro).unwrap().size == 0,
      )
      @p1.check(@p1.transfer(ro, [b], write=false, flags~).unwrap() == 0)
    }
    @p1.fd_close(ro).unwrap()
    let wo = @p1.open_file(
      d,
      "file",
      @p1.RIGHTS_FD_WRITE | @p1.additional_rights(@p1.RIGHTS_FD_TELL),
      flags~,
    )
    let rights = @p1.fd_fdstat_get(wo).unwrap().fs_rights_base
    @p1.check(
      (rights & (@p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_READDIR)) == 0 &&
      (rights & @p1.RIGHTS_FD_WRITE) != 0,
    )
    @p1.check(
      @p1.io_denied(@p1.transfer(wo, [b], write=false, flags~).unwrap_err()),
    )
    if !@p1.upstream() {
      @p1.check(@p1.fd_tell(wo).unwrap() == 0 && b.iter().all(x => x == 0xA5))
    }
    @p1.check(@p1.write(wo, data, flags~).unwrap() == 50)
    @p1.fd_close(wo).unwrap()
    let rw = @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE
    let fd = @p1.open_file(
      d,
      "file",
      rw |
      @p1.additional_rights(@p1.RIGHTS_FD_TELL | @p1.RIGHTS_FD_FILESTAT_GET),
      flags~,
    )
    @p1.check((@p1.fd_fdstat_get(fd).unwrap().fs_rights_base & rw) == rw)
    @p1.check(@p1.read(fd, 100, flags~).unwrap() == data)
    @p1.check(@p1.write(fd, b"\x02".repeat(25), flags~).unwrap() == 25)
    @p1.check(@p1.fd_filestat_get(fd).unwrap().size == 75)
    @p1.remove_file(d, "file", fd)
  }
}
