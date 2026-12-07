///|
fn main {
  let d = @p1.scratch()
  let clock : @p1.Subscription = Clock(0, 1, 0)
  for subs in [[clock], [clock, clock]] {
    for _ in 0..<1000 {
      ignore(@p1.poll(subs).unwrap())
    }
  }
  let fd = @p1.open_file(
    d,
    "hello.txt",
    @p1.RIGHTS_FD_WRITE |
    @p1.RIGHTS_FD_READ |
    @p1.additional_rights(@p1.RIGHTS_POLL_FD_READWRITE),
    create=true,
  )
  for _ in 0..<1000 {
    ignore(@p1.poll([clock, Read(0, fd), Write(0, fd)]).unwrap())
  }
}
