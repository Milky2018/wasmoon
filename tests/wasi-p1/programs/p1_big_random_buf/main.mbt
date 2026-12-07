///|
fn main {
  let b = @p1.buffer(1024)
  @p1.random_get(b, b.length()).unwrap()
  @p1.check(b.iter().any(byte => byte != 0))
}
