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
  let identities = []
  for formbt in [false, true] {
    for closed_table in [false, true] {
      let (artifact, _) = compile_validated_module_to_jit(
        validated,
        debug=false,
        dump_on_trap=false,
        opt_level=2,
        formbt~,
        closed_table~,
      )
      let identity = artifact.manifest.module_identity
      assert_false(identities.contains(identity))
      identities.push(identity)
      for i in 2..<7 {
        assert_eq(
          artifact.functions[i].relocations.any(r => {
            r.target is Code({ name: "wasm.func.0", })
          }),
          closed_table && i == 2,
        )
      }
    }
  }
}

///|
test "a stored constant slot becomes direct with the profile's usual getter budget" {
  let m = @core_wat.parse(
    (
      #|(module (type $t (func (param i32) (result i32)))
      #| (memory 1) (table 2 2 funcref) (elem (i32.const 1) func $get)
      #| (func $get (type $t) local.get 0 i32.load)
      #| (func (export "run") (param i32 i32) (result i32)
      #|   local.get 0 i32.const 1 i32.store offset=4
      #|   local.get 1 local.get 0 i32.load offset=4 call_indirect (type $t)))
    ),
  )
  let validated = validate_module_for_execution(m)
  for formbt in [false, true] {
    let (artifact, _) = compile_validated_module_to_jit(
      validated,
      debug=false,
      dump_on_trap=false,
      opt_level=3,
      formbt~,
      closed_table=true,
    )
    let calls = artifact.functions[1].relocations
    assert_eq(
      calls.any(r => r.target is Code({ name: "wasm.func.0", })),
      !formbt,
    )
  }
}

///|
test "table initialization and nested writes constrain the slot proof" {
  fn slots(extra : String) -> Int32 raise {
    let wat =
      $|(module (table 2 2 funcref) (func $f) (elem (i32.const 0) func $f)
      $| \{extra})
    @wasmoon_jit.private_table_targets(@core_wat.parse(wat)).length()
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
    build_jit_func_signatures(m),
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
    build_jit_func_signatures(m),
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

///|
test "private WASI tables specialize only defined slots in a closed Store" {
  for
    (import_module, trusted) in [
      ("wasi_snapshot_preview1", true),
      ("host", false),
    ] {
    let source =
      $|(module (type $t (func (param i32) (result i32)))
      $| (import "\{import_module}" "fd_close" (func $host (type $t)))
      #| (table 2 2 funcref) (elem (i32.const 0) func $host $local)
      #| (func $local (type $t) local.get 0 i32.const 1 i32.add)
      #| (func (export "run") (type $t) local.get 0 i32.const 1 call_indirect (type $t)))
    let m = @core_wat.parse(source)
    let slots = @wasmoon_jit.private_table_targets(m)
    assert_eq(slots.get(0), None)
    assert_eq(slots.get(1), if trusted { Some(1) } else { None })
    let v = validate_module_for_execution(m)
    for closed in [false, true] {
      let (a, _) = compile_validated_module_to_jit(
        v,
        debug=false,
        dump_on_trap=false,
        opt_level=2,
        formbt=true,
        closed_table=closed,
      )
      let run = a.functions[1]
      assert_eq(run.identity.function_index, 2)
      assert_eq(run.relocations.is_empty(), trusted && closed)
    }
  }
}

///|
test "inlined wrapper reloads the slot written by its first indirect target" {
  let source =
    #|(module (type $t (func (param i32) (result i32)))
    #| (memory 1) (table 2 2 funcref) (elem (i32.const 0) func $write $inc)
    #| (func $write (type $t) i32.const 16 i32.const 1 i32.store local.get 0)
    #| (func $inc (type $t) local.get 0 i32.const 1 i32.add)
    #| (func $apply (param $p i32) (param $x i32) (result i32)
    #|   local.get $x local.get $p i32.load call_indirect (type $t)
    #|   local.get $p i32.load call_indirect (type $t))
    #| (func (export "run") (type $t) i32.const 16 i32.const 0 i32.store
    #|   i32.const 16 local.get 0 call $apply))
  let m = @core_wat.parse(source)
  let (a, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    closed_table=true,
  )
  let sites = a.functions[3].relocations
  assert_false(sites.any(r => r.target is Code({ name: "wasm.func.2", })))
  assert_true(sites.any(r => r.target is Code({ name: "wasm.func.0", })))
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    build_jit_func_signatures(m),
  )
  defer jit.close()
  assert_false(jit.alloc_guarded_memory(1, Some(1)).is_null())
  jit.init_indirect_table(2, [(0, 0, m.funcs[0]), (1, 1, m.funcs[1])])
  assert_eq(jit.call_with_context(jit.get_func(3).unwrap(), [41L]), [42L])
}

///|
test "an inlined wrapper consumes both results of an indirect call in order" {
  let m = @core_wat.parse(
    (
      #|(module (type $pair (func (param i32) (result i32 i32)))
      #| (table 1 1 funcref) (elem (i32.const 0) func $split)
      #| (func $split (type $pair) local.get 0 i32.const 2)
      #| (func $wrapper (param i32) (result i32)
      #|   local.get 0 i32.const 0 call_indirect (type $pair) i32.sub)
      #| (func (export "run") (param i32) (result i32) local.get 0 call $wrapper))
    ),
  )
  let (artifact, _) = compile_validated_module_to_jit(
    validate_module_for_execution(m),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    formbt=true,
    closed_table=true,
  )
  let calls = artifact.functions[2].relocations
  assert_false(calls.any(r => r.target is Code({ name: "wasm.func.1", })))
  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(artifact),
    build_jit_func_signatures(m),
  )
  defer jit.close()
  assert_eq(jit.call_with_context(jit.get_func(2).unwrap(), [7L]), [5L])
}
