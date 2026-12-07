///|
fn main {
  let argv = @p1.args()
  let chunk = @p1.utf8(argv[1])
  let count = @string.parse_int(argv[2]) catch {
    _ => abort("invalid repetition count")
  }
  for _ in 0..<count {
    for pos = 0; pos < chunk.length(); {
      let n = @p1.write(1, chunk[pos:].to_owned()).unwrap()
      @p1.check(n > 0)
      continue pos + n
    }
  }
}
