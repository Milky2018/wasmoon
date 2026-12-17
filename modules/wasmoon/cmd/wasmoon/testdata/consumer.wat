(module
  (import "wasi_snapshot_preview1" "answer" (func $a (result i32)))
  (func (export "_start") (result i32) call $a))
