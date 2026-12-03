(module
      (type $t (func (result i32)))
      (func $f (type $t) i32.const 42)
      (global $fref (ref $t) (ref.func $f))
      (table 1 funcref)
      (elem (i32.const 0) $f)
      (elem $passive func $f)
      (func (export "indirect") (result i32)
        i32.const 0 call_indirect (type $t))
      (func (export "reference") (result i32)
        global.get $fref call_ref $t)
      (func (export "bulk") (result i32)
        i32.const 0 i32.const 0 i32.const 1 table.init $passive
        i32.const 0 call_indirect (type $t)))
