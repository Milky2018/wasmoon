///|
extern "c" fn allocated_bytes(fd : Int32) -> Int64 = "wasmoon_test_allocated_bytes"

///|
extern "c" fn punch_hole(fd : Int32) -> Bool = "wasmoon_test_punch_hole"

///|
async test "fd_allocate reserves disk space in both execution engines" {
  let dir = @async_fs.tmpdir(prefix="wasmoon-allocation-")
  defer @async.protect_from_cancel(() => @async_fs.remove(dir, recursive=true))
  for sparse in [false, true] {
    let (offset, length) = if sparse { (0, 4096) } else { (1048576, 65536) }
    let source =
      $|(module
      $|  (import "wasi_snapshot_preview1" "path_open"
      $|    (func $open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
      $|  (import "wasi_snapshot_preview1" "fd_allocate"
      $|    (func $allocate (param i32 i64 i64) (result i32)))
      $|  (import "wasi_snapshot_preview1" "fd_seek"
      $|    (func $seek (param i32 i64 i32 i32) (result i32)))
      $|  (import "wasi_snapshot_preview1" "fd_tell"
      $|    (func $tell (param i32 i32) (result i32)))
      $|  (memory (export "memory") 1)
      $|  (data (i32.const 64) "file")
      $|  (func (export "probe") (result i32) (local $fd i32) (local $errno i32)
      $|    (if (call $open (i32.const 3) (i32.const 0) (i32.const 64) (i32.const 4)
      $|          (i32.const 0) (i64.const 358) (i64.const 0) (i32.const 0) (i32.const 0))
      $|      (then unreachable))
      $|    (local.set $fd (i32.load (i32.const 0)))
      $|    (if (call $seek (local.get $fd) (i64.const 7) (i32.const 0) (i32.const 16))
      $|      (then unreachable))
      $|    (local.set $errno (call $allocate (local.get $fd) (i64.const \{offset}) (i64.const \{length})))
      $|    (if (call $tell (local.get $fd) (i32.const 16)) (then unreachable))
      $|    (if (i64.ne (i64.load (i32.const 16)) (i64.const 7)) (then unreachable))
      $|    (local.get $errno)))
    for jit in [false, true] {
      let path = dir + "/file"
      @async_fs.write_binary(path, b"x".repeat(131072), sync=Full)
      defer @async.protect_from_cancel(() => @async_fs.remove(path))
      let fd = @host_io.native_open(path, [ReadWrite], 0).unwrap()
      defer @host_io.native_close(fd) |> ignore
      if sparse {
        assert_true(punch_hole(fd))
      }
      let before = @async_fs.read_binary(path)
      let first = allocated_bytes(fd)
      assert_true(first >= 0)
      if sparse {
        assert_eq(before, b"\x00".repeat(65536) + b"x".repeat(65536))
        assert_true(first < before.length().to_int64())
      }
      let mod_ = @wat.parse(source)
      @validator.validate_module(mod_)
      let preopens = [(dir, ".")]
      let (result, _) = if jit {
        let index = find_wasi_func_index(mod_, "probe").unwrap()
        run_wasi_jit_quiet(mod_, "probe", index, [I32], preopens, None)
      } else {
        run_wasi_interp_quiet(mod_, "probe", preopens, None)
      }
      let unsupported = sparse && !(@async.platform is Linux)
      assert_eq(
        wasi_errno_from_result(result),
        if unsupported {
          58
        } else {
          0
        },
      )
      let last = allocated_bytes(fd)
      let after = @async_fs.read_binary(path)
      if sparse {
        assert_eq(after, before)
        if unsupported {
          assert_eq(last, first)
        } else {
          assert_true(last > first)
        }
      } else {
        assert_eq(
          after,
          before + b"\x00".repeat(offset + length - before.length()),
        )
        assert_true(last >= first + length.to_int64())
      }
    }
  }
}
