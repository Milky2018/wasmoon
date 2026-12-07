// This guest requires Wasmtime's hostcall fuel limits.

///|
fn main {
  let d = @p1.scratch()
  @p1.check(
    @p1.poll(Array::make(10000, Clock(0, 1, 0))).unwrap_err() == @p1.ERRNO_NOMEM,
  )
  @p1.check(
    @p1.path_create_directory(d, "hello world".repeat(10000)) ==
    Err(@p1.ERRNO_NOMEM),
  )
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    let fd = @p1.open_file(
      d,
      "hi",
      @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
      flags~,
      create=true,
    )
    for
      iovs in [
        Array::make(10000, @p1.buffer(0)),
        [@p1.buffer(0), @p1.buffer(10000)],
      ] {
      for write in [true, false] {
        @p1.check(@p1.transfer(fd, iovs, write~) == Err(@p1.ERRNO_NOMEM))
        @p1.check(
          @p1.transfer(fd, iovs, write~, offset=0) == Err(@p1.ERRNO_NOMEM),
        )
      }
    }
  }
}
