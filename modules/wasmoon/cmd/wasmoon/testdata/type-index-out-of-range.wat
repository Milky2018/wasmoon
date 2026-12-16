(module
  (type $f (func))
  (func (export "go") (result i32)
    (struct.get 99 0 (ref.null none))))
