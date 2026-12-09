///|
test "one semantic poll lowers with the receiving embedding's layout" {
  let b = @milkir.FunctionBuilder("embedding_poll")
  b.add_param(Ptr) |> ignore
  b.emit_void_ext_inst(@wasm_milkir.encode(SafepointPoll), [])
  b.return_([])
  let function = b.finalize()
  fn lower(layout : @wasm_native.SafepointPollLayout?) -> Array[Byte] raise {
    let field = @native.EnvironmentField("unused", Ptr64)
    let environment = @wasm_native.Environment(
      _ => abort("unexpected guest call"),
      _ => field,
      field,
      _ => field,
      _ => field,
      helper => {
        ExternalSymbol(@wasm_milkir.RuntimeSymbols("test").symbol_name(helper))
      },
      safepoint_poll_layout=layout,
    )
    let session = @aarch64_target.DirectLoweringSession::new(
      function.name,
      Internal,
      [Ptr64],
      [],
      native_lowering_context(AArch64),
    )
    @wasm_native.lower_to_sink(
      function,
      @wasm_milkir.WasmValidationContext::empty(),
      environment,
      session.sink(),
    )
    let (object, _) = @aarch64_target.compile_selected(
      session.finish_selected(),
    )
    assert_true(
      object
      .relocations()
      .any(r => r.target is External({ name: "test.cancel_poll", })),
    )
    object.code()
  }
  let direct = lower(None)
  let layout : @wasm_native.SafepointPollLayout = {
    execution_offset: -8,
    controls_offset: 0,
    callback_offset: 16,
    budget_offset: 24,
  }
  let countdown = lower(Some(layout))
  assert_true(direct.length() < countdown.length())
  assert_not_eq(countdown, lower(Some({ ..layout, budget_offset: 32, })))
}
