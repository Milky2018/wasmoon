///|
test "validation evidence retains the configured proposal policy" {
  let features = @validator.WasmFeatures(
    bulk_memory=false,
    stack_switching=true,
  )
  let m = @wat.parse("(module (memory 1))")
  let accepted = @validator.ValidatedModule::new_with_context(m, features~)
  assert_true(accepted.features() == features)
  let passive = @wat.parse("(module (memory 1) (data \"x\"))")
  try @validator.ValidatedModule::new(passive, features~) catch {
    _ => ()
  } noraise {
    _ => fail("accepted a passive segment with bulk memory disabled")
  }
}
