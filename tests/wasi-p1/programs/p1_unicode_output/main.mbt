///|
fn main {
  let bytes = @p1.utf8("مرحبا بكم\n")
  @p1.check(@p1.write(1, bytes).unwrap() == bytes.length())
}
