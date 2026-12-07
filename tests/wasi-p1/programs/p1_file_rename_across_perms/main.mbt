///|
fn main {
  let rw = @p1.scratch()
  let ro = @p1.scratch(path="readonly")
  @p1.readonly_contents(ro, 0)
  @p1.check(
    @p1.path_rename(ro, "test.txt", rw, "test.txt").unwrap_err() ==
    @p1.denied_readonly(),
  )
  @p1.readonly_contents(ro, 0)
}
