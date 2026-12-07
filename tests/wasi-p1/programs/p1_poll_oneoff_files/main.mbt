///|
fn main {
  let d = @p1.scratch()
  for flags in [0, @p1.FDFLAGS_NONBLOCK] {
    for clock in [1, 0] {
      let before = @p1.clock_time_get(1, 0).unwrap()
      let events = @p1.poll([Clock(0x12345678, clock, 5000000)]).unwrap()
      let after = @p1.clock_time_get(1, 0).unwrap()
      @p1.check(events == [{ id: 0x12345678, kind: 0, errno: 0, }])
      @p1.check(after - before >= 5000000)
    }
    @p1.check(@p1.poll([]).unwrap_err() == @p1.ERRNO_INVAL)
    let right = @p1.additional_rights(@p1.RIGHTS_POLL_FD_READWRITE)
    let fd = @p1.open_file(
      d,
      "readable_file",
      @p1.RIGHTS_FD_WRITE | right,
      flags~,
      create=true,
    )
    @p1.check(@p1.write(fd, b"\x01").unwrap() == 1)
    @p1.fd_close(fd).unwrap()
    let r = @p1.open_file(d, "readable_file", @p1.RIGHTS_FD_READ | right)
    let w = @p1.open_file(
      d,
      "writable_file",
      @p1.RIGHTS_FD_WRITE | right,
      create=true,
    )
    let mut reads = 0
    let mut writes = 0
    while reads == 0 || writes == 0 {
      let subs : Array[@p1.Subscription] = []
      if reads == 0 {
        subs.push(Read(1, r))
      }
      if writes == 0 {
        subs.push(Write(2, w))
      }
      let events = @p1.poll(subs).unwrap()
      @p1.check(!events.is_empty())
      for e in events {
        @p1.check(e.errno == 0)
        if e.id == 1 && e.kind == 1 {
          reads += 1
        } else {
          @p1.check(e.id == 2 && e.kind == 2)
          writes += 1
        }
      }
    }
    @p1.check(reads == 1 && writes == 1)
    @p1.remove_file(d, "readable_file", r)
    @p1.remove_file(d, "writable_file", w)
    @p1.check(
      @p1.poll([Read(1, -1), Write(2, -1)]).unwrap_err() == @p1.ERRNO_BADF,
    )
  }
}
