///|
pub(all) enum Subscription {
  Clock(Int64, Int32, Int64)
  Read(Int64, Int32)
  Write(Int64, Int32)
}

///|
#derive(Eq)
pub(all) struct Event {
  id : Int64
  kind : Int32
  errno : Int32
}

///|
pub fn poll(subscriptions : Array[Subscription]) -> Result[Array[Event], Int32] {
  let input = buffer(48 * subscriptions.length())
  let output = buffer(32 * subscriptions.length())
  for i, sub in subscriptions {
    let p = i * 48
    let (id, kind, value) = match sub {
      Clock(id, clock, timeout) => {
        input.unsafe_write_uint64_le(p + 24, timeout.reinterpret_as_uint64())
        (id, 0, clock)
      }
      Read(id, fd) => (id, 1, fd)
      Write(id, fd) => (id, 2, fd)
    }
    input.unsafe_write_uint64_le(p, id.reinterpret_as_uint64())
    input[p + 8] = kind.to_byte()
    input.unsafe_write_uint32_le(p + 16, value.reinterpret_as_uint())
  }
  poll_oneoff(input, output, subscriptions.length()).map(n => {
    Array::makei(n, i => {
      let p = i * 32
      {
        id: i64(output, p),
        kind: output[p + 10].to_int(),
        errno: output[p + 8].to_int() | (output[p + 9].to_int() << 8),
      }
    })
  })
}
