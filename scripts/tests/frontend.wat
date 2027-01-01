(module
  (type (func (param i32) (result i32)))
  (table 1 funcref)
  (memory 1)
  (global i64 (i64.const -9223372036854775808))
  (elem (table 0) (i32.const 0) (ref func) (ref.func 0))
  (data "\00\80\ff")
  (func (type 0)
    (i32.add (local.get 0) (i32.const 0xffff_ffff)))
  (func (export "run") (type 0) (local i32)
    f32.const -0x0p+0 drop
    f64.const 0x1p-1074 drop
    v128.const i32x4 0 1 -1 0x80000000 drop
    (memory.init 0 (i32.const 128) (i32.const 0) (i32.const 3))
    (memory.copy (i32.const 0) (i32.const 128) (i32.const 3))
    (local.set 1 (i32.load16_u offset=1 align=1 (i32.const 0)))
    block
      loop
        local.get 0 i32.eqz br_if 1
        local.get 0 i32.const 0 call_indirect (type 0) local.set 0
        br 0
      end
    end
    local.get 1))
