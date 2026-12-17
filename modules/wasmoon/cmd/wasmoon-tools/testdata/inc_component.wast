(component
  (core module $m
    (func (export "inc") (param i32) (result i32)
      local.get 0 i32.const 1 i32.add))
  (core instance $i (instantiate $m))
  (func (export "inc") (param "x" u32) (result u32)
    (canon lift (core func $i "inc"))))

(assert_return (invoke "inc" (u32.const 41)) (u32.const 42))
