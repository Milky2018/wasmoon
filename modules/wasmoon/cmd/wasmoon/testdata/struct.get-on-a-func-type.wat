(module
  (type $f (func))
  (func (export "go") (result i32)
    (struct.get $f 0 (ref.null none))))
