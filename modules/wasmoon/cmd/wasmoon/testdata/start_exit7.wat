(module
  (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
  (func $init i32.const 7 call $exit)
  (start $init))
