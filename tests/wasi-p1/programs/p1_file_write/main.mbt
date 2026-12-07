///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let name = "long_write.txt"
    let fd = @p1.open_file(
      d,
      name,
      @p1.RIGHTS_FD_WRITE |
      @p1.additional_rights(@p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_FILESTAT_GET),
      create=true,
      flags~,
    )
    let text = StringBuilder()
    for i in 0..<4096 {
      let digits = i.to_string()
      text.write_string(
        "123456789 " + "0".repeat(5 - digits.length()) + digits + " ",
      )
    }
    let bytes = @p1.utf8(text.to_string())
    @p1.check(bytes.length() == 65536)
    @p1.check(@p1.write(fd, bytes, flags~).unwrap() == bytes.length())
    @p1.check(@p1.fd_filestat_get(fd).unwrap().size == 65536)
    @p1.fd_close(fd).unwrap()
    let ro = @p1.open_file(
      d,
      name,
      @p1.RIGHTS_FD_READ |
      @p1.additional_rights(@p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_FILESTAT_GET),
      flags~,
    )
    @p1.check(@p1.read(ro, 100, flags~).unwrap() == bytes[:100].to_owned())
    let pos = bytes.length() - 100
    ignore(@p1.fd_seek(ro, pos.to_int64(), @p1.WHENCE_SET).unwrap())
    @p1.check(@p1.read(ro, 100, flags~).unwrap() == bytes[pos:].to_owned())
    @p1.fd_close(ro).unwrap()
    let fixture = "test-zero-write-fails.txt"
    @p1.fd_close(
      @p1.open_file(
        d,
        fixture,
        @p1.RIGHTS_FD_WRITE |
        @p1.additional_rights(@p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_FILESTAT_GET),
        create=true,
        flags~,
      ),
    ).unwrap()
    let fd = @p1.open_file(
      d,
      fixture,
      @p1.RIGHTS_FD_READ |
      @p1.additional_rights(
        @p1.RIGHTS_FD_SEEK | @p1.RIGHTS_FD_TELL | @p1.RIGHTS_FD_FILESTAT_GET,
      ),
      flags~,
    )
    let iov = @p1.buffer(8)
    iov.unsafe_write_uint32_le(0, 3U)
    @p1.check(
      @p1.io_denied(
        @p1.transfer_iovecs(fd, iov, 1, write=true, flags~).unwrap_err(),
      ),
    )
    if !@p1.upstream() {
      @p1.check(
        @p1.fd_tell(fd).unwrap() == 0 &&
        @p1.fd_filestat_get(fd).unwrap().size == 0,
      )
      let sentinel : FixedArray[Byte] = [0xA5]
      @p1.check(
        @p1.transfer(fd, [sentinel], write=false, flags~).unwrap() == 0 &&
        sentinel[0] == 0xA5,
      )
    }
    @p1.remove_file(d, fixture, fd)
  }
}
