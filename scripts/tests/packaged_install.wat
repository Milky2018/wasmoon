(module
  (import "wasi_snapshot_preview1" "fd_write"
    (func $write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "args_sizes_get"
    (func $args (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "environ_sizes_get"
    (func $env (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_prestat_get"
    (func $preopen (param i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 16) "isolated-install-ok\n")
  (func (export "_start")
    (if (call $args (i32.const 64) (i32.const 68)) (then unreachable))
    (if (i32.ne (i32.load (i32.const 64)) (i32.const 2)) (then unreachable))
    (if (call $env (i32.const 64) (i32.const 68)) (then unreachable))
    (if (i32.ne (i32.load (i32.const 64)) (i32.const 1)) (then unreachable))
    (if (call $preopen (i32.const 3) (i32.const 64)) (then unreachable))
    (if (i32.ne (i32.load (i32.const 68)) (i32.const 8)) (then unreachable))
    (i32.store (i32.const 0) (i32.const 16))
    (i32.store (i32.const 4) (i32.const 20))
    (drop (call $write (i32.const 1) (i32.const 0)
      (i32.const 1) (i32.const 8)))))
