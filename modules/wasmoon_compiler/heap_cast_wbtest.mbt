///|
test "standalone heap casts share a weighted budget per lowered function" {
  let types = @core_wat.parse(
    "(module (type $base (sub (struct))) (type (sub final $base (struct))))",
  )
  let context = @wasm_frontend.wasm_validation_context(
    @wasm_frontend.translation_context_from_module(
      types,
      wasm_frontend_embedding_environment(),
    ),
  )
  let environment = wasmoon_native_environment(
    vmcontext_layout(),
    mutable_callee=None,
  )
  for (open, final_, expected) in [(9, 0, 8), (0, 17, 16), (4, 9, 12)] {
    let b = @milkir.FunctionBuilder("casts")
    b.add_param(Ptr) |> ignore
    let refs = Array::makei(open + final_, _ => b.add_param(Ref))
    for i, value in refs {
      @wasm_milkir.ref_cast(b, if i < open { 0 } else { 1 }, false, value, Ref)
      |> ignore
    }
    b.return_([])
    let function = b.finalize()
    let mut next_value = 0
    let mut next_block = 1
    let mut expanded = 0
    fn values(count : Int32) -> Array[Int32] {
      let start = next_value
      next_value += count
      Array::makei(count, i => start + i)
    }
    let sink = @native_lowering.TargetSink(
      () => values(function.params.length()),
      () => 0,
      types => {
        let block = next_block
        next_block += 1
        (block, values(types.length()))
      },
      (_, _) => 0,
      _ => (),
      (_, op, _, results, _, _, _) => {
        // Only an expanded cast decodes its reference before the slow path.
        if op is GcRefAddress {
          expanded += 1
        }
        values(results.length())
      },
      (_, _, _) => (),
      () => (),
    )
    lower_wasm_body_to_sink(function, context, environment, sink, 0, false)
    assert_eq(expanded, expected, msg="open=\{open}, final=\{final_}")
  }
}
