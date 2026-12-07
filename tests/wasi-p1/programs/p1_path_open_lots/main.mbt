///|
fn main {
  let d = @p1.scratch()
  let seek = @p1.additional_rights(@p1.RIGHTS_FD_SEEK)
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    @p1.create_file(d, "file")
    for writing in [false, true] {
      for positioned in [false, true] {
        for _ in 0..<2000 {
          let rights = @p1.RIGHTS_FD_READ |
            seek |
            (if writing { @p1.RIGHTS_FD_WRITE } else { 0L })
          let fd = @p1.open_file(d, "file", rights, flags~)
          let b = @p1.buffer(100)
          let n = @p1.transfer(
            fd,
            [b],
            write=writing,
            offset?=if positioned { Some(0L) } else { None },
            flags~,
          ).unwrap()
          @p1.check(n == (if writing { 100 } else { 0 }))
          @p1.fd_close(fd).unwrap()
        }
      }
    }
    @p1.path_unlink_file(d, "file").unwrap()
  }
}
