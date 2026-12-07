///|
fn main {
  let ro = @p1.scratch(path="readonly")
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    @p1.readonly_contents(ro, flags)
    @p1.check(
      @p1.path_open(
        ro,
        0,
        "test.txt",
        @p1.OFLAGS_TRUNC,
        @p1.RIGHTS_FD_READ,
        0,
        flags,
      ).unwrap_err() ==
      @p1.denied_readonly(),
    )
    @p1.readonly_contents(ro, flags)
  }
}
