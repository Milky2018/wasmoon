///|
test "wasi readdir writes UTF-8 byte lengths and truncated names" {
  let root = @test_fs.temp_dir() + "/wasmoon-p1-readdir"
  native_unlinkat(0, root + "/Д", 0) |> ignore
  native_unlinkat(0, root, @host_io.AT_REMOVEDIR) |> ignore
  assert_true(native_mkdir(root, 0o700))
  defer native_unlinkat(0, root, @host_io.AT_REMOVEDIR) |> ignore
  guard native_open(root + "/Д", [WriteOnly, Create, Truncate], 0o600)
    is Some(fd) else {
    fail("could not create readdir UTF-8 fixture file")
  }
  native_close(fd) |> ignore
  defer native_unlinkat(0, root + "/Д", 0) |> ignore
  let ctx = WasiContextBuilder().preopen_dir(root, "/").build()
  let mem = @runtime.Memory(1, None)
  // Cookie 2 skips the synthetic dot entries. Buffer holds one byte of name.
  inspect(fd_readdir(ctx, mem, 3, 0, 25, 2L, 100), content="0")
  inspect(mem.read_i32(100), content="25")
  inspect(mem.read_i32(16), content="2")
  inspect(mem.read_byte(24).to_int(), content="208")
  inspect(fd_readdir(ctx, mem, 3, 0, 26, 2L, 100), content="0")
  inspect(mem.read_i32(100), content="26")
  inspect(mem.read_byte(25).to_int(), content="148")
}
