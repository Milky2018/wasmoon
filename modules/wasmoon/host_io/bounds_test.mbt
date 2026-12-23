///|
test "native buffer bounds reject negative and oversized counts" {
  let buffer : FixedArray[Byte] = [b'x']
  let truncated : FixedArray[Int32] = [123]
  for count in [-1, 2] {
    inspect(@host_io.c_read(-1, buffer, count), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_write(-1, buffer, count), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_pread(-1, buffer, count, 0L), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_pwrite(-1, buffer, count, 0L), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_getrandom(buffer, count), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_p1_send(-1, buffer, count), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
    inspect(@host_io.c_p1_recv(-1, buffer, count, 0, truncated), content="-1")
    inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
  }
  inspect(buffer[0].to_int(), content="120")
  inspect(truncated[0], content="123")
}

///|
test "native polling rejects mismatched parallel arrays" {
  inspect(@host_io.c_poll([0], [], [0], 1, 0), content="-1")
  inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
  inspect(@host_io.c_poll([], [], [], -1, 0), content="-1")
  inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
}

///|
test "native output buffers are checked before descriptor access" {
  inspect(@host_io.c_socket_address_get(-1, 0, [], [], [], []), content="-1")
  inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
  inspect(@host_io.c_p1_recv(-1, [], 0, 0, []), content="-1")
  inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
  inspect(@host_io.c_fstat(-1, [], [], [], [], [], [], [], []), content="-1")
  inspect(@host_io.c_errno_to_wasi(@host_io.c_get_errno()), content="28")
}
