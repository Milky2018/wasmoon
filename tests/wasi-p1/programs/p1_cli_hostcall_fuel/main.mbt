// This guest requires Wasmtime's hostcall fuel limits.

///|
fn main {
  @p1.check(
    @p1.poll(Array::make(10000, Clock(0, 1, 0))).unwrap_err() == @p1.ERRNO_NOMEM,
  )
  @p1.check(
    @p1.path_create_directory(
      @p1.scratch(path="."),
      "hello world".repeat(10000),
    ) ==
    Err(@p1.ERRNO_NOMEM),
  )
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let fd = @p1.open_file(
      @p1.scratch(path="."),
      "hi",
      @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
      flags~,
      create=true,
    )
    // Each iovec has a zero guest address. First exhaust fuel on the table,
    // then on the length of the second payload.
    let iovs = @p1.buffer(8 * 10000)
    for count in [10000, 2] {
      if count == 2 {
        iovs.unsafe_write_uint32_le(12, 10000U)
      }
      @p1.check(
        @p1.transfer_iovecs(fd, iovs, count, write=true, flags~) ==
        Err(@p1.ERRNO_NOMEM),
      )
      @p1.check(
        @p1.transfer_iovecs(fd, iovs, count, write=false, flags~) ==
        Err(@p1.ERRNO_NOMEM),
      )
      @p1.check(
        @p1.transfer_iovecs(fd, iovs, count, write=true, offset=0) ==
        Err(@p1.ERRNO_NOMEM),
      )
      @p1.check(
        @p1.transfer_iovecs(fd, iovs, count, write=false, offset=0) ==
        Err(@p1.ERRNO_NOMEM),
      )
    }
  }
}
