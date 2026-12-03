(component
  (import "wasi:cli/exit@0.3.0" (instance $exit (export "exit-with-code" (func (param "status-code" u8)))))
  (core func $exit (canon lower (func $exit "exit-with-code")))
  (core module $M
    (import "" "exit" (func $exit (param i32)))
    (func (export "run") (result i32) i32.const 7 call $exit i32.const 0))
  (core instance $m (instantiate $M (with "" (instance (export "exit" (func $exit))))))
  (func $run (result (result)) (canon lift (core func $m "run")))
  (instance $command (export "run" (func $run)))
  (export "wasi:cli/run@0.2.11" (instance $command)))
