///|
test "module linking resolves local calls and tail calls before encoding" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (import "host" "run" (func $host))
      #| (func $a call $host call $b)
      #| (func $b return_call $a))
    ),
  )
  for target in [NativeTarget::AArch64, X64] {
    let (a, _) = compile_module_to_jit(
      m,
      debug=false,
      dump_on_trap=false,
      opt_level=0,
      target=Some(target),
    )
    let decoded = @artifact.decode(@artifact.encode(a))
    assert_eq(decoded, a)
    guard decoded.functions is [first, second] else {
      fail("missing functions")
    }
    guard first.relocations is [host] else { fail("expected only the import") }
    assert_true(host.target is Code({ name: "wasm.func.0", }))
    assert_true(second.relocations.is_empty())
  }
}

///|
test "far branch reservations move local targets before the final patch" {
  let m = @core_wat.parse("(module (func) (func))")
  for target in [NativeTarget::AArch64, X64] {
    let (a, _) = compile_module_to_jit(
      m,
      debug=false,
      dump_on_trap=false,
      opt_level=0,
      target=Some(target),
    )
    let first = a.functions[0]
    let second = a.functions[1]
    let code = Array::make(60, b'\x00')
    let arm = target is AArch64
    if arm {
      code[3] = b'\x94'
      code[7] = b'\x14'
    }
    let dest = @code_object.RelocationTarget::Code(second.identity.symbol)
    let far = @code_object.Relocation(
      4,
      if arm {
        AArch64Jump26
      } else {
        X64PcRelative32
      },
      dest,
      addend=0x80000000L,
    )
    let near = @code_object.Relocation(
      0,
      if arm {
        AArch64Call26
      } else {
        X64PcRelative32
      },
      dest,
      addend=4L,
    )
    let functions = [
      { ..first, code, relocations: [far, near], },
      { ..second, entry_offset: 4, code: Array::make(12, b'\x00'), },
    ]
    assert_true(link_module_functions(functions))
    assert_eq(functions[0].relocations, [far])
    // The veneer moves the second function from 64 to 128. Target its
    // entry at +4, then apply the additional +4 displacement.
    assert_eq(code[0], if arm { b'\x22' } else { b'\x84' })
    assert_eq(code[3], if arm { b'\x94' } else { b'\x00' })
  }
}

///|
test "module diagnostics continue after lowering errors and reject partial artifacts" {
  check_lowering_diagnostics(None, [0, 1], [(2, true)])
}

///|
test "filtering diagnostics still visits functions after earlier lowering errors" {
  check_lowering_diagnostics(Some(2), [], [(2, true)])
  check_lowering_diagnostics(Some(1), [1], [])
}

///|
fn check_lowering_diagnostics(
  function_index : Int32?,
  expected_failures : Array[Int32],
  expected_successes : Array[(Int32, Bool)],
) -> Unit raise {
  let mod_ = @core_wat.parse("(module (func) (func) (func))")
  @validator.validate_module(mod_)
  let attempts = []
  let failures = []
  let successes = []
  let mut done = false
  let first = try
    compile_trusted_module_to_jit(
      mod_,
      debug=false,
      dump_on_trap=false,
      opt_level=2,
      // Exercise native rejection after Wasm and optimizer validation.
      lowering_input=Some(fn(index, ir) {
        attempts.push(index)
        if index == 2 {
          return ir
        }
        let builder = @milkir.FunctionBuilder("invalid_wasm_dialect")
        builder.add_param(Ptr) |> ignore
        builder.emit_void_ext_inst(ExtOp("wasm", "typo", []), [])
        builder.return_([])
        builder.get_function()
      }),
      on_progress=fn(event) {
        if event.stage is Done {
          done = true
        }
        None
      },
      diagnostics=Some({
        function_index,
        on_function: fn(index, _, _, result) {
          match result {
            Err(message) => failures.push((index, message))
            Ok(native) =>
              successes.push((index, !native.machine_code.is_empty()))
          }
        },
      }),
    )
  catch {
    LoweringFailed(index, message) => (index, message)
    err => fail(err.to_string())
  } noraise {
    _ => fail("returned a partial artifact after lowering failed")
  }
  assert_eq(attempts, [0, 1, 2])
  assert_eq(failures.map(f => f.0), expected_failures)
  assert_eq(first.0, 0)
  if function_index is None {
    assert_eq(first, failures[0])
  }
  assert_true(first.1.contains("NativeLoweringFailed"))
  assert_eq(successes, expected_successes)
  assert_false(done)
}
