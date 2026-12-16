(module
  (type $f (func))
  (func (export "go") (result i32)
    (array.get $f (ref.null none) (i32.const 0))))
