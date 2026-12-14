///|
test "module diagnostics continue after lowering errors and reject partial artifacts" {
  let mod_ = @core_wat.parse("(module (func) (func) (func))")
  @validator.validate_module(mod_)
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
        function_index: None,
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
  assert_eq(failures.map(f => f.0), [0, 1])
  assert_eq(first, failures[0])
  assert_true(first.1.contains("NativeLoweringFailed"))
  assert_eq(successes, [(2, true)])
  assert_false(done)
}
