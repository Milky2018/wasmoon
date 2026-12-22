///|
fn optimize_memory_test(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
) -> Bool raise @milkir.VerifyError {
  let changed = @wasm_opt.optimize(function, context)
  prepare_gc_memory(function, context)
  changed
}
