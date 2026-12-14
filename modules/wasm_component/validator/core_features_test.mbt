///|
test "nested Core modules inherit the component's proposal policy" {
  let bytes = @text.parse_component_wat(
    "(component (component (core module (type (struct)))))",
  )
  let parsed = @model.parse_component(bytes)
  @validator.validate_component(parsed)
  let features = @core_validator.WasmFeatures::resolve(gc=false)
  try
    @validator.validate_component_for_instantiation_with_config(
      parsed,
      ComponentValidationConfig(true, features~),
    )
  catch {
    CoreModuleError(message) =>
      assert_true(message.contains("disabled feature 'gc'"))
    error => fail(error.to_string())
  } noraise {
    _ => fail("accepted a nested GC declaration")
  }
}
