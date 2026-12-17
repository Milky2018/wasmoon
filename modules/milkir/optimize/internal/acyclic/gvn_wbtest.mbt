///|
test "GVN excludes instructions with multiple results" {
  let func = @milkir.Function("multi_result")
  let inst = func.new_inst(Scalar(IntConst(1L)), [], [
    func.new_value(I64),
    func.new_value(I64),
  ])
  inspect(
    is_gvn_candidate(inst, opcode_semantics(inst.opcode)),
    content="false",
  )
}
