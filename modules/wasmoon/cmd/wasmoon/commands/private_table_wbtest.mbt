///|
test "only closed standalone table calls with a known valid slot become direct" {
  let wat =
    #|(module (type $f (func (param i32) (result i32))) (table 4 4 funcref)
    #| (elem (i32.const 1) func $add $wrong)
    #| (func $add (type $f) local.get 0 if (result i32) local.get 0 else i32.const 1 end)
    #| (func $wrong (result i64) i64.const 0)
    #| (func (export "hit") (result i32) i32.const 7 i32.const 1 call_indirect (type $f))
    #| (func (export "null") (result i32) i32.const 7 i32.const 0 call_indirect (type $f))
    #| (func (export "type") (result i32) i32.const 7 i32.const 2 call_indirect (type $f))
    #| (func (export "oob") (result i32) i32.const 7 i32.const 4 call_indirect (type $f))
    #| (func (export "dynamic") (param i32) (result i32) i32.const 7 local.get 0 call_indirect (type $f)))
  let m = @core_wat.parse(wat)
  let validated = validate_module_for_execution(m)
  let (embedded, _) = compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
  )
  let (closed, _) = compile_validated_module_to_jit(
    validated,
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

///|
test "a folded table slot inlines its leaf within the caller's remaining scalar budget" {
  let calls = "call $add ".repeat(256)
  let wat =
    $|(module (type $f (func (param i32) (result i32))) (table 2 2 funcref)
    $| (elem (i32.const 1) func $add)
    $| (func $add (type $f) local.get 0 i32.const 1 i32.add)
    $| (func (export "hit") (type $f) local.get 0 i32.const 3 i32.const 2 i32.sub call_indirect (type $f))
    $| (func (export "full") (type $f) local.get 0 \{calls} i32.const 1 call_indirect (type $f)))
  let m = @core_wat.parse(wat)
  let validated = validate_module_for_execution(m)
  let (embedded, _) = compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
  )
  let (closed, _) = compile_validated_module_to_jit(
    validated,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    closed_table=true,
  )
  assert_true(closed.functions[1].relocations.is_empty())
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(closed),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  assert_eq(jit.call_with_context(jit.get_func(1).unwrap(), [41L]), [42L])
  let direct_calls = fn(a : @artifact.Artifact) {
    a.functions[2].relocations
    .filter(r => r.target is Code({ name: "wasm.func.0", }))
    .length()
  }
  assert_true(direct_calls(embedded) > 0)
  assert_eq(direct_calls(closed), direct_calls(embedded) + 1)
}

///|
test "inlined table targets retain the faulting instruction and indirect call site" {
  let wat =
    #|(module (type $f (func (param i32) (result i32))) (table 1 1 funcref)
    #| (elem (i32.const 0) func $divide)
    #| (func $divide (type $f) i32.const 12 local.get 0 i32.div_s)
    #| (func (export "run") (type $f) local.get 0 i32.const 0 call_indirect (type $f)))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (m, sources) = @parser.parse_module_with_sources(bytes)
  let (closed, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    closed_table=true,
    instruction_sources=sources,
  )
  assert_false(
    closed.functions[1].relocations.any(r => {
      r.target is Code({ name: "wasm.func.0", })
    }),
  )
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(closed),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  try jit.call_with_context(jit.get_func(1).unwrap(), [0L]) catch {
    JITTrap(_, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("expected division by zero")
  }
  guard jit.get_last_trap_report().unwrap().wasm_frames
    is [
      { func_idx: 0, wasm_offset: Some(divide), .. },
      { func_idx: 1, wasm_offset: Some(site), .. },
      ..,
    ] else {
    fail("missing inlined table target")
  }
  assert_eq(bytes[divide.to_int()], b'\x6d')
  assert_eq(bytes[site.to_int()], b'\x11')
}
