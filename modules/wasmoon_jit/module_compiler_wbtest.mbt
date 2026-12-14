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
        milkir: false,
        optimized: false,
        vcode: NoVCode,
        on_function: fn(event) {
          let index = event.index
          match event.native {
            Err(message) => failures.push((index, message))
            Ok(native) => successes.push((index, native.object.code_size() > 0))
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
