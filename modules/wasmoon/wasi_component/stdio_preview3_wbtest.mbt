///|
test "Preview 3 inherited regular-file stdin remains synchronous" {
  let path = @test_fs.temp_dir() + "/wasmoon-preview3-inherited-stdin"
  guard @host_io.native_open(path, [WriteOnly, Create, Truncate], 0o600)
    is Some(output_fd) else {
    return fail("could not create inherited stdin fixture")
  }
  let input = b"hello"
  let buffer = FixedArray::makei(input.length(), i => input[i])
  guard @host_io.native_write(output_fd, buffer, buffer.length())
    is Some(written) &&
    written == buffer.length() else {
    @host_io.native_close(output_fd) |> ignore
    return fail("could not write inherited stdin fixture")
  }
  @host_io.native_close(output_fd) |> ignore
  guard @host_io.native_open(path, [ReadOnly], 0) is Some(input_fd) else {
    return fail("could not open inherited stdin fixture")
  }
  defer @host_io.native_close(input_fd) |> ignore
  guard @host_io.native_dup(0) is Some(saved_stdin) else {
    return fail("could not preserve stdin")
  }
  defer @host_io.native_close(saved_stdin) |> ignore
  guard @host_io.native_dup2(input_fd, 0) else {
    return fail("could not redirect stdin")
  }
  defer @host_io.native_dup2(saved_stdin, 0) |> ignore
  let ctx = WasiComponentCtxBuilder().inherit_stdin().build()
  defer ctx.close()
  guard ctx.get_resource(ctx.stdin_rep) is Some(InputStream(state)) &&
    state.native_fd is Some(fd) else {
    return fail("inherited stdin is not backed by fd zero")
  }
  let source = Preview3StdinSource::new(ctx, state, fd)
  debug_inspect(
    source.pull(5),
    content="Values([U8(104), U8(101), U8(108), U8(108), U8(111)])",
  )
  debug_inspect(source.pull(5), content="Closed")
}

///|
#borrow(fds)
extern "c" fn c_preview3_test_pipe(fds : FixedArray[Int32]) -> Int32 = "wasmoon_async_test_pipe"

///|
extern "c" fn c_preview3_test_close(fd : Int32) -> Unit = "wasmoon_async_test_close"

///|
test "Preview 3 output failures use an enum error payload" {
  let ctx = WasiComponentCtxBuilder().build()
  defer ctx.close()
  let outcomes = []
  for rep in [ctx.stdout_rep, ctx.stderr_rep] {
    guard ctx.get_resource(rep) is Some(OutputStream(output)) else {
      return fail("Preview 3 output stream is unavailable")
    }
    output.closed.val = true
    outcomes.push(
      (preview3_output_write_once(output, b"x", 0), preview3_output_error()),
    )
  }
  debug_inspect(
    outcomes,
    content="[(-1, Variant(1, Some(U32(0)))), (-1, Variant(1, Some(U32(0))))]",
  )
}

///|
test "Preview 3 inherited pipe stdin waits for native readiness" {
  let fds = FixedArray::make(2, -1)
  guard c_preview3_test_pipe(fds) == 0 else {
    return fail("could not create inherited stdin pipe")
  }
  let read_fd = fds[0]
  let write_fd = fds[1]
  defer c_preview3_test_close(read_fd)
  guard @host_io.native_dup(0) is Some(saved_stdin) else {
    c_preview3_test_close(write_fd)
    return fail("could not preserve stdin")
  }
  defer @host_io.native_close(saved_stdin) |> ignore
  guard @host_io.native_dup2(read_fd, 0) else {
    c_preview3_test_close(write_fd)
    return fail("could not redirect stdin")
  }
  defer @host_io.native_dup2(saved_stdin, 0) |> ignore
  let ctx = WasiComponentCtxBuilder().inherit_stdin().build()
  defer ctx.close()
  guard ctx.get_resource(ctx.stdin_rep) is Some(InputStream(state)) &&
    state.native_fd is Some(fd) else {
    c_preview3_test_close(write_fd)
    return fail("inherited stdin is not backed by fd zero")
  }
  let source = Preview3StdinSource::new(ctx, state, fd)
  debug_inspect(source.pull(5), content="Pending")
  let input = b"hello"
  let buffer = FixedArray::makei(input.length(), i => input[i])
  guard @host_io.native_write(write_fd, buffer, buffer.length())
    is Some(written) &&
    written == buffer.length() else {
    c_preview3_test_close(write_fd)
    return fail("could not write inherited stdin pipe")
  }
  c_preview3_test_close(write_fd)
  guard ctx.wait_for_async_event() else {
    return fail("native stdin readiness did not arrive")
  }
  debug_inspect(
    source.pull(5),
    content="Values([U8(104), U8(101), U8(108), U8(108), U8(111)])",
  )
  debug_inspect(source.pull(5), content="Pending")
  guard ctx.wait_for_async_event() else {
    return fail("native stdin EOF readiness did not arrive")
  }
  debug_inspect(source.pull(5), content="Closed")
}
