///|
test "default compilation pairs bounds-covered word accesses while isolating formbt-only rewrites and trap barriers" {
  let compile_selected_vcode = (module_ : @types.Module, formbt : Bool) => {
    let code : Map[Int32, String] = Map([])
    let (artifact, debug_info) = compile_validated_module_to_jit(
      validate_module_for_execution(module_),
      debug=false,
      dump_on_trap=true,
      formbt~,
      diagnostics=Some({
        function_index: None,
        milkir: false,
        optimized: false,
        vcode: Selected,
        on_function: event => {
          if event.native is Ok(native) {
            code[event.index] = native.target_vcode.unwrap()
          }
        },
      }),
    )
    (artifact, debug_info.unwrap(), code)
  }
  let m = @core_wat.parse(
    (
      #|(module (memory 1)
      #| (func (export "quad_copy") (param $src i32) (param $dst i32)
      #|   (local $a i32) (local $b i32) (local $c i32) (local $d i32)
      #|   local.get $src i32.load offset=12 local.set $d
      #|   local.get $dst i64.const 0 i64.store offset=8
      #|   local.get $src i32.load local.set $a
      #|   local.get $src i32.load offset=4 local.set $b
      #|   local.get $a i32.const 7 i32.rotl local.set $a
      #|   local.get $src i32.load offset=8 local.set $c
      #|   local.get $dst local.get $a i32.store
      #|   local.get $dst local.get $b i32.const 3 i32.shr_u i32.store offset=4
      #|   local.get $dst local.get $c i32.store offset=8
      #|   local.get $dst local.get $d i32.store offset=12)
      #| (func (export "const_pair_and_mask") (result i32)
      #|   i32.const 32 i32.const 11 i32.store
      #|   i32.const 36 i32.const 22 i32.store
      #|   i32.const 40 i32.load i32.const 255 i32.and)
      #| (func (export "immediate_const_forward") (result i32)
      #|   i32.const 44 i32.const -1 i32.store
      #|   i32.const 40 i32.load offset=4)
      #| (func (export "div_barrier") (param $d i32)
      #|   i32.const 48 i32.const 77 i32.store
      #|   i32.const 52 i32.const 100 local.get $d i32.div_s i32.store)
      #| (func (export "trunc_barrier") (param $x f64)
      #|   i32.const 64 i32.const 91 i32.store
      #|   i32.const 68 local.get $x i32.trunc_f64_s i32.store)
      #| (func (export "asc_oob") (param $p i32)
      #|   local.get $p i32.const 7 i32.store
      #|   local.get $p i32.const 42 i32.store offset=4)
      #| (func (export "desc_oob") (param $p i32)
      #|   local.get $p i32.const 99 i32.store offset=4
      #|   local.get $p i32.const 11 i32.store))
    ),
  )
  let (a, default_ir, code) = compile_selected_vcode(m, false)
  let (_, formbt_ir, _) = compile_selected_vcode(m, true)

  // Verify all three --formbt-only IR rewrites stay off by default and fire under --formbt.
  let def_pair_ir = default_ir.get(1).unwrap().ir
  let fbt_pair_ir = formbt_ir.get(1).unwrap().ir
  inspect(def_pair_ir.contains("store.i64"), content="false")
  inspect(fbt_pair_ir.contains("store.i64"), content="true")
  inspect(def_pair_ir.contains("load8_u.i32"), content="false")
  inspect(fbt_pair_ir.contains("load8_u.i32"), content="true")
  inspect(default_ir.get(2).unwrap().ir.contains("load.i32"), content="true")
  inspect(formbt_ir.get(2).unwrap().ir.contains("load.i32"), content="false")

  let paired = a.manifest.target.architecture is AArch64
  inspect(code[0].contains("LoadPair32(0)"), content=paired.to_string())
  inspect(code[0].contains("StorePair32(0)"), content=paired.to_string())
  inspect(code[0].contains("StorePair32(8)"), content=paired.to_string())
  inspect(code[1].contains("StorePair32(0)"), content=paired.to_string())
  inspect(code[3].contains("StorePair32"), content="false")
  inspect(code[4].contains("StorePair32"), content="false")
  inspect(code[5].contains("StorePair32"), content="false")
  inspect(code[6].contains("StorePair32"), content="false")

  let shared_mod = @core_wat.parse(
    (
      #|(module (memory 1 1 shared)
      #| (func (export "shared_pair") (param $a i32) (param $b i32)
      #|   i32.const 16 local.get $a i32.store
      #|   i32.const 20 local.get $b i32.store))
    ),
  )
  let (_, _, shared_code) = compile_selected_vcode(shared_mod, false)
  inspect(shared_code[0].contains("StorePair32"), content="false")

  let jit = @jit.JITModule::load_artifact(
    verify_compiled_jit_artifact(a),
    @core_jit.build_func_signatures(m),
  )
  defer jit.close()
  let mem = jit.alloc_guarded_memory(1, Some(1))
  assert_false(mem.is_null())
  @wasmoon_jit.memory_atomic_store(mem, 40L, 4, 0x123400abL)
  @wasmoon_jit.memory_atomic_store(mem, 100L, 4, 0x01020304L)
  @wasmoon_jit.memory_atomic_store(mem, 104L, 4, 80L)
  @wasmoon_jit.memory_atomic_store(mem, 108L, 4, 303L)
  @wasmoon_jit.memory_atomic_store(mem, 112L, 4, 404L)
  jit.call_with_context(jit.get_func(0).unwrap(), [100L, 200L]) |> ignore
  inspect(
    @wasmoon_jit.memory_atomic_load(mem, 200L, 4),
    content="\{((0x01020304 << 7) | (0x01020304 >> 25)).reinterpret_as_uint().to_int64()}",
  )
  inspect(@wasmoon_jit.memory_atomic_load(mem, 204L, 4), content="10")
  inspect(@wasmoon_jit.memory_atomic_load(mem, 208L, 4), content="303")
  inspect(@wasmoon_jit.memory_atomic_load(mem, 212L, 4), content="404")
  debug_inspect(
    jit.call_with_context(jit.get_func(1).unwrap(), []),
    content="[171]",
  )
  debug_inspect(
    jit.call_with_context(jit.get_func(2).unwrap(), []),
    content="[4294967295]",
  )

  // Division trap barrier preserves earlier write at 48.
  try jit.call_with_context(jit.get_func(3).unwrap(), [0L]) catch {
    JITTrap(IntegerDivisionByZero, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost division trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 48L, 4), content="77")

  // FloatToSignedInt (NaN) trap barrier preserves earlier write at 64.
  let nan_bits = (0.0 / 0.0).reinterpret_as_int64()
  try jit.call_with_context(jit.get_func(4).unwrap(), [nan_bits]) catch {
    JITTrap(InvalidConversionToInteger, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost float-to-int trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 64L, 4), content="91")

  // Guard-page boundary partial-write semantics for ascending and descending pairs.
  @wasmoon_jit.memory_atomic_store(mem, 65532L, 4, 0L)
  try jit.call_with_context(jit.get_func(5).unwrap(), [65532L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost ascending store trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), content="7")
  @wasmoon_jit.memory_atomic_store(mem, 65532L, 4, 555L)
  try jit.call_with_context(jit.get_func(6).unwrap(), [65532L]) catch {
    JITTrap(MemoryOutOfBounds, _) => ()
    e => fail(e.to_string())
  } noraise {
    _ => fail("lost descending store trap")
  }
  inspect(@wasmoon_jit.memory_atomic_load(mem, 65532L, 4), content="555")
}
