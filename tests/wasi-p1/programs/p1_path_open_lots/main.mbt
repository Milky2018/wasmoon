///|
fn main {
  let dir = @p1.scratch()
  let path = b"file".to_fixedarray()
  let size = 100
  let iovec = @p1.pack_iovecs([@p1.buffer(size)])
  let result = @p1.buffer(4)
  let seek = @p1.additional_rights(@p1.RIGHTS_FD_SEEK)
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    @p1.create_file(dir, "file")
    for writing in [false, true] {
      let rights = @p1.RIGHTS_FD_READ |
        seek |
        (if writing { @p1.RIGHTS_FD_WRITE } else { 0L })
      let expected = if writing { size } else { 0 }
      for offset in [None, Some(0L)] {
        for _ in 0..<2000 {
          let open_errno = @p1.raw_path_open(
            dir,
            0,
            path,
            path.length(),
            0,
            rights,
            0,
            flags,
            result,
          )
          @p1.check(open_errno == 0)
          let fd = @p1.i32(result, 0)
          @p1.check(fd > 2)
          // The single iovec occupies eight bytes before its payload.
          iovec.fill(0, start=8)
          let io_errno = @p1.transfer_iovecs_into(
            fd,
            iovec,
            1,
            result,
            write=writing,
            offset?,
            flags~,
          )
          @p1.check(io_errno == 0)
          @p1.check(@p1.i32(result, 0) == expected)
          @p1.check(@p1.raw_fd_close(fd) == 0)
        }
      }
    }
    @p1.path_unlink_file(dir, "file").unwrap()
  }
}
