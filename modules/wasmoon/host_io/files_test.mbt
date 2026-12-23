///|
fn c_path(path : String) -> FixedArray[Byte] {
  @utf8.encode(path + "\u0000").to_fixedarray()
}

///|
async fn with_directory(check : async (String, Int32) -> Unit) -> Unit {
  let tmp = @fs.tmpdir(prefix="wasmoon-files-")
  defer @async.protect_from_cancel(() => @fs.remove(tmp, recursive=true))
  let path = tmp + "/root"
  @fs.mkdir(path)
  let fd = @host_io.c_open(c_path(path), @host_io.c_o_directory(), 0)
  assert_true(fd >= 0)
  defer @host_io.c_close(fd) |> ignore
  check(path, fd)
}

///|
fn open_at(dir : Int32, name : String, flags : Int32) -> Int32 {
  @host_io.c_openat_beneath(dir, c_path(""), c_path(name), flags, 0o600, 0)
}

///|
async test "positioned I/O retains the opened file and its cursor after rename" {
  with_directory((path, root) => {
    let name = "中文😀.txt"
    let fd = open_at(root, name, @host_io.c_o_rdwr() | @host_io.c_o_creat())
    assert_true(fd >= 0)
    defer @host_io.c_close(fd) |> ignore
    let original = b"a\r\nb\x1ac"
    inspect(@host_io.c_write(fd, original.to_fixedarray(), 6), content="6")
    inspect(@host_io.c_lseek(fd, 0, 0), content="0")
    let buf = FixedArray::make(6, b'\x00')
    inspect(@host_io.c_read(fd, buf, 6), content="6")
    assert_eq(Bytes::from_array(buf), original)
    @fs.rename(path + "/" + name, path + "/moved")
    @fs.write_binary(path + "/" + name, b"replacement")
    inspect(@host_io.c_pread(fd, buf, 3, 1), content="3")
    assert_eq(Bytes::from_array(buf[:3]), b"\r\nb")
    inspect(@host_io.c_pwrite(fd, b"xyz".to_fixedarray(), 3, 2), content="3")
    inspect(@host_io.c_pread(fd, buf, 4, 100), content="0")
    assert_eq(@fs.read_binary(path + "/moved"), b"a\rxyzc")
    inspect(@host_io.c_ftruncate(fd, -1), content="-1")
    inspect(@host_io.c_ftruncate(fd, 3), content="0")
    inspect(@host_io.c_lseek(fd, 0, 1), content="6")
    assert_eq(@fs.read_binary(path + "/moved"), b"a\rx")
    let read_fd = open_at(root, name, @host_io.c_o_rdonly())
    assert_true(read_fd >= 0)
    defer @host_io.c_close(read_fd) |> ignore
    inspect(
      @host_io.c_pwrite(read_fd, b"bad".to_fixedarray(), 3, 0),
      content="-1",
    )
    assert_eq(@fs.read_binary(path + "/" + name), b"replacement")
    inspect(@host_io.c_ftruncate(1234567, 0), content="-1")
    inspect(@host_io.c_close(1234567), content="-1")
  })
}

///|
async test "dup2 shares append flags and keeps the replacement descriptor alive" {
  with_directory((path, root) => {
    let rw = @host_io.c_o_rdwr()
    let append = @host_io.c_o_append()
    let second = open_at(root, "second", rw | @host_io.c_o_creat())
    assert_true(second >= 0)
    defer @host_io.c_close(second) |> ignore
    {
      let first = open_at(root, "first", rw | @host_io.c_o_creat() | append)
      assert_true(first >= 0)
      defer @host_io.c_close(first) |> ignore
      assert_eq(@host_io.c_dup2(first, second), second)
      assert_true((@host_io.c_fcntl_getfl(second) & append) != 0)
      inspect(@host_io.c_fcntl_setfl(second, rw), content="0")
      assert_eq(@host_io.c_fcntl_getfl(first) & append, 0)
    }
    inspect(@host_io.c_write(second, b"same".to_fixedarray(), 4), content="4")
    assert_eq(@fs.read_binary(path + "/first"), b"same")
    assert_eq(@fs.read_binary(path + "/second"), b"")
  })
}

///|
async test "relative link and rename operations use the held directory" {
  with_directory((path, root) => {
    @fs.mkdir(path + "/held")
    let dir = open_at(root, "held", @host_io.c_o_directory())
    assert_true(dir >= 0)
    defer @host_io.c_close(dir) |> ignore
    {
      let fd = open_at(
        dir,
        "file",
        @host_io.c_o_creat() | @host_io.c_o_wronly(),
      )
      assert_true(fd >= 0)
      defer @host_io.c_close(fd) |> ignore
      inspect(@host_io.c_write(fd, b"target".to_fixedarray(), 6), content="6")
    }
    @fs.rename(path + "/held", path + "/moved")
    @fs.mkdir(path + "/held")
    let file = c_path("file")
    let hard = c_path("hard")
    let target = c_path("target")
    let link = c_path("link")
    inspect(@host_io.c_linkat(dir, file, dir, hard, 0), content="0")
    inspect(@host_io.c_linkat(dir, file, dir, hard, 0), content="-1")
    inspect(@host_io.c_renameat(dir, file, dir, target), content="0")
    assert_eq(@fs.read_binary(path + "/moved/hard"), b"target")
    assert_eq(@fs.readdir(path + "/held"), [])
    guard @test_fs.host_symlinks_available() else { return }
    inspect(@host_io.c_symlinkat(target, dir, link), content="0")
    assert_eq(@fs.read_binary(path + "/moved/link"), b"target")
    assert_eq(@fs.readdir(path + "/held"), [])
    let buf = FixedArray::make(32, b'\x00')
    let len = @host_io.c_readlinkat(dir, link, buf, 32)
    inspect(len, content="6")
    assert_eq(Bytes::from_array(buf[:6]), b"target")
  })
}

///|
async test "Windows rename replacement and missing symlink target errors" {
  guard @host_io.is_windows() else { return }
  with_directory((path, root) => {
    let src = c_path("src")
    let dst = c_path("dst")
    inspect(@host_io.c_renameat(root, src, root, dst), content="-1")
    @fs.mkdir(path + "/src")
    @fs.mkdir(path + "/dst")
    inspect(@host_io.c_renameat(root, src, root, dst), content="0")
    @fs.mkdir(path + "/src")
    @fs.write_binary(path + "/dst/keep", b"retained")
    inspect(@host_io.c_renameat(root, src, root, dst), content="-1")
    assert_eq(@fs.read_binary(path + "/dst/keep"), b"retained")
    @fs.write_binary(path + "/file", b"replace")
    let file = c_path("file")
    inspect(@host_io.c_renameat(root, src, root, file), content="0")
    @fs.write_binary(path + "/src", b"retain")
    inspect(@host_io.c_renameat(root, src, root, file), content="-1")
    assert_eq(@fs.read_binary(path + "/src"), b"retain")
    for destination in [src, dst] {
      let rc = @host_io.c_symlinkat(c_path("missing"), root, destination)
      let errno = @host_io.c_errno_to_wasi(@host_io.c_get_errno())
      assert_eq(rc, -1)
      assert_eq(errno, 44) // WASI ENOENT
    }
  })
}

///|
async test "directory constraints and no-follow opens preserve file contents" {
  with_directory((path, root) => {
    let write = @host_io.c_o_wronly() | @host_io.c_o_trunc()
    @fs.write_binary(path + "/data", b"keep")
    inspect(
      open_at(root, "data", @host_io.c_o_directory() | write),
      content="-1",
    )
    assert_eq(@fs.read_binary(path + "/data"), b"keep")
    inspect(
      @host_io.c_open(
        c_path(path),
        @host_io.c_o_rdwr() | @host_io.c_o_directory(),
        0,
      ),
      content="-1",
    )
    let names = ["..", "../outside", "sub/file"]
    if @host_io.is_windows() {
      names.append(["sub\\file", "file:stream"])
    }
    for name in names {
      assert_eq(open_at(root, name, @host_io.c_o_creat() | write), -1)
    }
    guard @test_fs.host_symlinks_available() else { return }
    let outside = path + "/../outside"
    @fs.write_binary(outside, b"keep")
    let link = c_path("link")
    inspect(@host_io.c_symlinkat(c_path("../outside"), root, link), content="0")
    assert_eq(@fs.kind(path + "/link", follow_symlink=false), SymLink)
    inspect(
      open_at(root, "link", write | @host_io.c_o_nofollow()),
      content="-1",
    )
    inspect(
      @host_io.c_openat_beneath(root, c_path(""), link, write, 0, 1),
      content="-1",
    )
    assert_eq(@fs.read_binary(outside), b"keep")
  })
}

///|
async test "absolute source and destination paths for links" {
  with_directory((path, root) => {
    @fs.write_binary(path + "/data", b"target")
    let data = c_path(path + "/data")
    inspect(
      @host_io.c_linkat(0, data, 0, c_path(path + "/hard"), 0),
      content="0",
    )
    assert_eq(@fs.read_binary(path + "/hard"), b"target")
    inspect(
      @host_io.c_linkat(0, data, 0, c_path(path + "/trailing/"), 0),
      content="-1",
    )
    guard @test_fs.host_symlinks_available() else { return }
    inspect(
      @host_io.c_symlinkat(c_path("data"), 0, c_path(path + "/relative")),
      content="0",
    )
    assert_eq(@fs.read_binary(path + "/relative"), b"target")
    let absolute = c_path("absolute")
    inspect(@host_io.c_symlinkat(data, root, absolute), content="0")
    let expected = @utf8.encode((path + "/data").replace_all(old="\\", new="/"))
    let buf = FixedArray::make(expected.length() + 1, b'\x00')
    assert_eq(
      @host_io.c_readlinkat(root, absolute, buf, buf.length().to_int64()),
      expected.length().to_int64(),
    )
    assert_eq(Bytes::from_array(buf[:expected.length()]), expected)
  })
}

///|
async test "repeated directory reads return exactly the serialized entries" {
  with_directory((path, root) => {
    assert_eq(@host_io.c_readdir_fd(root), Some(b"\x00\x00\x00\x00"))
    @fs.write_binary(path + "/file", b"")
    for _ in 0..<2 {
      assert_eq(
        @host_io.c_readdir_fd(root),
        Some(b"\x01\x00\x00\x00\x04\x04\x00\x00\x00file"),
      )
    }
  })
}

///|
async test "zero-size readlink still checks whether the link exists" {
  guard !@host_io.is_windows() else { return }
  with_directory((_, root) => {
    let link = c_path("link")
    assert_eq(@host_io.c_symlinkat(c_path("missing"), root, link), 0)
    assert_eq(@host_io.c_readlinkat(root, link, [], 0), 0)
    let buf = FixedArray::make(7, b'\x00')
    assert_eq(@host_io.c_readlinkat(root, link, buf, 7), 7)
    assert_eq(Bytes::from_array(buf), b"missing")
    assert_eq(@host_io.c_unlinkat(root, link, 0), 0)
    let rc = @host_io.c_readlinkat(root, link, [], 0)
    let errno = @host_io.c_errno_to_wasi(@host_io.c_get_errno())
    assert_eq(rc, -1)
    assert_eq(errno, 44)
  })
}

///|
async test "allocation validates ranges and preserves the file cursor and contents" {
  with_directory((path, root) => {
    let fd = open_at(root, "ranges", @host_io.c_o_rdwr() | @host_io.c_o_creat())
    assert_true(fd >= 0)
    defer @host_io.c_close(fd) |> ignore
    assert_eq(@host_io.c_write(fd, b"keep".to_fixedarray(), 4), 4)
    for
      (offset, length, expected) in [
        (0L, 0L, 28),
        (-1L, 1L, 61),
        (0L, -1L, 61),
        (0x7fffffffffffffffL, 1L, 61),
      ] {
      assert_eq(
        @host_io.c_errno_to_wasi(@host_io.c_allocate(fd, offset, length)),
        expected,
      )
    }
    assert_eq(@host_io.c_allocate(fd, 4096, 4096), 0)
    assert_eq(@host_io.c_lseek(fd, 0, 1), 4)
    assert_eq(@host_io.c_lseek(fd, 0, 2), 8192)
    assert_eq(@host_io.c_allocate(fd, 0, 1), 0)
    assert_eq(@host_io.c_lseek(fd, 0, 1), 8192)
    let read_fd = open_at(root, "ranges", @host_io.c_o_rdonly())
    assert_true(read_fd >= 0)
    defer @host_io.c_close(read_fd) |> ignore
    assert_eq(
      @host_io.c_errno_to_wasi(@host_io.c_allocate(read_fd, 0, 16384)),
      8,
    )
    assert_eq(@fs.read_binary(path + "/ranges"), b"keep" + b"\x00".repeat(8188))
  })
}

///|
async test "poll reports read and write readiness for a regular file" {
  with_directory((_, root) => {
    let fd = open_at(root, "file", @host_io.c_o_rdwr() | @host_io.c_o_creat())
    assert_true(fd >= 0)
    defer @host_io.c_close(fd) |> ignore
    let ready : FixedArray[Int32] = [0, 0, 0, 0]
    assert_eq(
      @host_io.c_poll([fd, fd, -1, 1234567], [1, 4, 1, 1], ready, 4, 0),
      3,
    )
    assert_eq(ready.iter().collect(), [1, 4, 0, 32])
  })
}
