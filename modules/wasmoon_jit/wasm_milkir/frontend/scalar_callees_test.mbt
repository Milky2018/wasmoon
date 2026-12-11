///|
test "scalar callee templates use linked local indices and preserve entry polls" {
  let module_ = @types.Module::simple(
    [I32],
    [I64],
    [LocalGet(0), I64ExtendI32S],
    "extend",
  )
  module_.imports.push({ mod_name: "host", name: "imported", desc: Func(0), })
  for polling in [false, true] {
    let context = @frontend.translation_context_from_module(
      module_,
      { ..native_test_env(), cancellation_safepoints: polling, },
      func_base=10,
      import_remap=[100],
    )
    let templates = @frontend.scalar_callees(context, module_)
    assert_eq(templates.length(), 1)
    assert_false(templates.contains(100))
    let template = templates[11]
    @wasm_milkir.verify_function(template)
    assert_eq(template.blocks.length(), 1)
    let mut polls = 0
    for block in template.blocks {
      for id in template.block_instruction_ids(block) {
        if @wasm_milkir.decode_opcode(
            template.instruction_by_id(id).unwrap().opcode,
          )
          is Some(SafepointPoll) {
          polls += 1
        }
      }
    }
    assert_eq(polls, if polling { 1 } else { 0 })
  }
}
