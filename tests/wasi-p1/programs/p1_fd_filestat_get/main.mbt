///|
fn main {
  let stat = @p1.fd_filestat_get(0).unwrap()
  @p1.check(stat.size == 0)
  @p1.check(stat.atim == 0)
  @p1.check(stat.mtim == 0)
  @p1.check(stat.ctim == 0)

  let stat = @p1.fd_filestat_get(1).unwrap()
  @p1.check(stat.size == 0)
  @p1.check(stat.atim == 0)
  @p1.check(stat.mtim == 0)
  @p1.check(stat.ctim == 0)

  let stat = @p1.fd_filestat_get(2).unwrap()
  @p1.check(stat.size == 0)
  @p1.check(stat.atim == 0)
  @p1.check(stat.mtim == 0)
  @p1.check(stat.ctim == 0)
}
