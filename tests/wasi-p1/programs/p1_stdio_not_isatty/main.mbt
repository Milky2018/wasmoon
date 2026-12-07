///|
fn main {
  for fd in 0..<3 {
    @p1.check(!@p1.isatty(fd))
  }
}
