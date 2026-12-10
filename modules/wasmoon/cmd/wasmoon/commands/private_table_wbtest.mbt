///|
test "only closed standalone table calls with a known valid slot become direct" {
  let wat =
    #|(module (type $f (func (param i32) (result i32))) (table 4 4 funcref)
    #| (elem (i32.const 1) func $add $wrong)
    #| (func $add (type $f) local.get 0 i32.const 1 i32.add)
    #| (func $wrong (result i64) i64.const 0)
    #| (func (export "hit") (result i32) i32.const 7 i32.const 1 call_indirect (type $f))
    #| (func (export "null") (result i32) i32.const 7 i32.const 0 call_indirect (type $f))
    #| (func (export "type") (result i32) i32.const 7 i32.const 2 call_indirect (type $f))
    #| (func (export "oob") (result i32) i32.const 7 i32.const 4 call_indirect (type $f))
    #| (func (export "dynamic") (param i32) (result i32) i32.const 7 local.get 0 call_indirect (type $f)))
  let m = @core_wat.parse(wat)
  let (embedded, _) = compile_validated_module_to_jit(
    m,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
  )
  let (closed, _) = compile_validated_module_to_jit(
    m,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    closed_table=true,
  )
  assert_not_eq(
    embedded.manifest.module_identity,
    closed.manifest.module_identity,
  )
  for (artifact, standalone) in [(embedded, false), (closed, true)] {
    for i in 2..<7 {
      assert_eq(
        artifact.functions[i].relocations.any(r => {
          r.target is Code({ name: "wasm.func.0", })
        }),
        standalone && i == 2,
      )
    }
  }
}

///|
test "table initialization and nested writes constrain the slot proof" {
  fn slots(extra : String) -> Int32 raise {
    let wat =
      $|(module (table 2 2 funcref) (func $f) (elem (i32.const 0) func $f)
      $| \{extra})
    private_table_targets(@core_wat.parse(wat)).length()
  }
  assert_eq(slots(""), 1)
  for
    extra in [
      "(elem (i32.const 0) func $f)", "(export \"t\" (table 0))", "(func block i32.const 0 if else i32.const 0 ref.null func i32.const 1 table.fill 0 end end)",
      "(func i32.const 0 ref.func $f table.set 0)", "(func i32.const 0 i32.const 0 i32.const 1 table.copy 0 0)",
      "(func ref.null func i32.const 1 table.grow 0 drop)", "(func i32.const 0 i32.const 0 i32.const 1 table.init 0 0)",
    ] {
    assert_eq(slots(extra), 0)
  }
}
