///|
fn wasm_internal_bridge_plan(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  target : NativeTarget,
) -> @vcode.InternalCallPlan raise HostcallImportTrampolineError {
  let params : Array[@native.ValueType] = [Ptr64]
  for ty in param_types {
    params.push(@compiler.wasm_value_type(ty))
  }
  let signature = @native.Signature(
    params,
    result_types.map(@compiler.wasm_value_type),
  )
  @compiler.wasm_internal_abi(target).call_plan(signature) catch {
    error =>
      raise UnsupportedHostcallImportTrampoline(message=error.to_string())
  }
}
