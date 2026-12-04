///|
extern "c" fn watch_term() -> Bool = "wasmoon_test_watch_term"

///|
extern "c" fn term_received() -> Bool = "wasmoon_test_term_received"

///|
extern "c" fn restore_term() -> Unit = "wasmoon_test_restore_term"

///|
test "WASI signal numbers map to host signals" {
  assert_eq(@native_host.c_raise_signal(0), 0)
  for invalid in [-1, 31] {
    let rc = @native_host.c_raise_signal(invalid)
    let errno = @native_host.c_errno_to_wasi(@native_host.c_get_errno())
    assert_eq(rc, -1)
    assert_eq(errno, 28)
  }
  assert_true(watch_term())
  defer restore_term()
  assert_eq(@native_host.c_raise_signal(15), 0)
  assert_true(term_received())
}

///|
#borrow(fds)
extern "c" fn make_pipe(fds : FixedArray[Int32]) -> Int32 = "wasmoon_async_test_pipe"

///|
extern "c" fn high_fd(fd : Int32) -> Int32 = "wasmoon_test_high_fd"

///|
test "poll reports per-descriptor readiness, timeout and pipe hangup" {
  let null = @wasi.native_open_read(@test_fs.null_device()).unwrap()
  defer @native_host.c_close(null) |> ignore
  let pipe : FixedArray[Int32] = [0, 0]
  assert_eq(make_pipe(pipe), 0)
  defer @native_host.c_close(pipe[0]) |> ignore
  fn check(
    fds : FixedArray[Int32],
    events : FixedArray[Int32],
    timeout : Int32,
    expected : Array[Int32],
  ) -> Unit raise {
    let ready = FixedArray::make(fds.length(), -1)
    assert_eq(
      @native_host.c_poll(fds, events, ready, fds.length(), timeout),
      expected.iter().count_if(x => x != 0),
    )
    assert_eq(ready.iter().collect(), expected)
  }
  {
    defer @native_host.c_close(pipe[1]) |> ignore
    check([null, pipe[0]], [1, 1], 0, [1, 0])
    check([pipe[1], null, -1, 1234567], [4, 1, 1, 1], 0, [4, 1, 0, 32])
    check([pipe[0]], [1], 20, [0])
    assert_eq(@native_host.c_write(pipe[1], [b'x'], 1), 1)
    check([null, pipe[0]], [1, 1], 0, [1, 1])
    assert_eq(@native_host.c_read(pipe[0], [b'\x00'], 1), 1)
  }
  let ready : FixedArray[Int32] = [0]
  assert_eq(@native_host.c_poll([pipe[0]], [1], ready, 1, 0), 1)
  assert_true((ready[0] & 16) != 0)
  if !@native_host.is_windows() {
    let fd = high_fd(null)
    if fd != -2 {
      assert_true(fd >= 2048)
      defer @native_host.c_close(fd) |> ignore
      check([fd, fd, 0x7fffffff], [1, 1, 1], 0, [1, 1, 32])
    }
  }
}

///|
test "Windows pipe write readiness returns when a full pipe is drained" {
  guard @native_host.is_windows() else { return }
  let pipe : FixedArray[Int32] = [0, 0]
  assert_eq(make_pipe(pipe), 0)
  defer @native_host.c_close(pipe[0]) |> ignore
  defer @native_host.c_close(pipe[1]) |> ignore
  let ready : FixedArray[Int32] = [0]
  let writer : FixedArray[Int32] = [pipe[1]]
  let events : FixedArray[Int32] = [4]
  let byte : FixedArray[Byte] = [b'x']
  let mut count = 0
  while @native_host.c_poll(writer, events, ready, 1, 0) == 1 {
    assert_eq(ready[0], 4)
    assert_true(count < 1048576)
    assert_eq(@native_host.c_write(pipe[1], byte, 1), 1)
    count += 1
  }
  assert_true(count > 0)
  assert_eq(ready[0], 0)
  assert_eq(@native_host.c_read(pipe[0], byte, 1), 1)
  assert_eq(@native_host.c_poll(writer, events, ready, 1, 0), 1)
  assert_eq(ready[0], 4)
}
