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
test "diagnostics finish the plan after lowering failures and reject partial results" {
  // One imported function, a skipped body and a leaf compiled before its caller.
  for filter in [None, Some(1), Some(4)] {
    let attempts = []
    let observed = []
    let diagnostics : JitDiagnosticsObserver = {
      function_index: filter,
      milkir: false,
      optimized: false,
      vcode: NoVCode,
      on_function: _ => (),
    }
    try
      compile_planned_functions(
        4,
        1,
        Some([2, 0, 1, 3]),
        Some([true, false, true, true]),
        Some(diagnostics),
        (body, index, observer) => {
          attempts.push(body)
          if observer is Some(_) {
            observed.push(index)
          }
          if index != 4 {
            raise LoweringFailed(index, "native rejection")
          }
        },
      )
    catch {
      LoweringFailed(3, "native rejection") => ()
      err => fail(err.to_string())
    } noraise {
      _ => fail("accepted a partial result")
    }
    assert_eq(attempts, [2, 0, 3])
    assert_eq(observed, if filter is Some(index) { [index] } else { [3, 1, 4] })
  }
}

///|
test "ordinary compilation stops at the first lowering failure" {
  let attempts = []
  try
    compile_planned_functions(2, 0, None, None, None, (_, index, _) => {
      attempts.push(index)
      raise LoweringFailed(index, "native rejection")
    })
  catch {
    LoweringFailed(0, _) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("accepted a partial result")
  }
  assert_eq(attempts, [0])
}
