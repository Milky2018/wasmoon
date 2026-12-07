///|
fn main {
  let clock : @p1.Subscription = Clock(0x12345678, 1, 200000000)
  let ready = @p1.poll([clock, Read(0x876543210, 0)]).unwrap()
  @p1.check(!ready.is_empty())
  for e in ready {
    @p1.check(
      e.errno == 0 &&
      (
        (e.kind == 0 && e.id == 0x12345678) ||
        (e.kind == 1 && e.id == 0x876543210)
      ),
    )
  }
  let mut stdout = false
  let mut stderr = false
  while !stdout || !stderr {
    let subs : Array[@p1.Subscription] = []
    if !stdout {
      subs.push(Write(1, 1))
    }
    if !stderr {
      subs.push(Write(2, 2))
    }
    subs.push(clock)
    let mut timeout = false
    for event in @p1.poll(subs).unwrap() {
      @p1.check(event.errno == 0)
      match (event.kind, event.id) {
        (0, 0x12345678) => timeout = true
        (2, 1) => {
          @p1.check(!stdout)
          stdout = true
        }
        (2, 2) => {
          @p1.check(!stderr)
          stderr = true
        }
        _ => abort("unexpected polling event")
      }
    }
    @p1.check(!timeout || (stdout && stderr))
  }
}
