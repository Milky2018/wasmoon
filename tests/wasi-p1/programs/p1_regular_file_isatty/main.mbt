///|
fn main {
  let d = @p1.scratch()
  let fd = @p1.open_file(d, "file", 0, create=true)
  @p1.check(!@p1.isatty(fd))
  @p1.remove_file(d, "file", fd)
}
