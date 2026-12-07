///|
fn main {
  let d = @p1.scratch()
  @p1.create_file(d, "target")
  @p1.path_symlink("target", d, "symlink").unwrap()
  let b = @p1.buffer(10)
  @p1.check(@p1.path_readlink(d, "symlink", b, 10).unwrap() == 6)
  @p1.check(
    Bytes::from_array(b[:6]) == b"target" &&
    Bytes::from_array(b[6:]) == b"\x00".repeat(4),
  )
  let short = @p1.buffer(4)
  @p1.check(
    @p1.path_readlink(d, "symlink", short, 4).unwrap() == 4 &&
    Bytes::from_array(short) == b"targ",
  )
  @p1.path_unlink_file(d, "symlink").unwrap()
  @p1.path_unlink_file(d, "target").unwrap()
  let name = "Действие"
  let target = @p1.utf8(name)
  @p1.create_file(d, name)
  @p1.path_symlink(name, d, "symlink").unwrap()
  for size in 0..<(target.length() + 2) {
    let b = @p1.buffer(size)
    let used = @p1.path_readlink(d, "symlink", b, size).unwrap()
    @p1.check(Bytes::from_array(b[:used]) == target[:used].to_owned())
    if size > target.length() {
      @p1.check(used == target.length())
    }
  }
  @p1.path_unlink_file(d, name).unwrap()
  @p1.path_unlink_file(d, "symlink").unwrap()
}
