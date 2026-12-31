///|
test "component evidence covers nested Core binaries by content" {
  let parsed = @model.parse_component(
    @text.parse_component_wat(
      "(component (component (core module (func))) (core module (func)))",
    ),
  )
  let evidence = @validator.validate_component_for_instantiation(parsed)
  let nested = parsed.components[0].core_modules[0]
  let root = parsed.core_modules[0]
  let first = evidence.core_module(nested).unwrap()
  assert_true(physical_equal(first, evidence.core_module(root).unwrap()))
  let other = @model.parse_component(
    @text.parse_component_wat("(component (core module (func unreachable)))"),
  )
  assert_true(evidence.core_module(other.core_modules[0]) is None)
  let snapshot = first.snapshot()
  snapshot.codes.clear()
  assert_eq(evidence.core_module(root).unwrap().snapshot().codes.length(), 1)
}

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

///|
test "nested Core feature errors preserve component, module and instruction indices" {
  let bytes = @text.parse_component_wat(
    (
      #|(component
      #|  (component)
      #|  (component
      #|    (core module)
      #|    (core module (func i32.const 0 i32.extend8_s drop))))
    ),
  )
  let parsed = @model.parse_component(bytes)
  let features = @core_validator.WasmFeatures::resolve(sign_extension=false)
  try
    @validator.validate_component_with_config(
      parsed,
      ComponentValidationConfig(true, features~),
    )
  catch {
    CoreModuleError(message) => {
      assert_true(message.contains("component[1]"))
      assert_true(message.contains("core module[1]"))
      assert_true(message.contains("disabled feature 'sign-extension'"))
      assert_true(message.contains("func[0] instruction[1]: I32Extend8S"))
    }
    error => fail(error.to_string())
  } noraise {
    _ => fail("accepted a disabled instruction in a nested component")
  }
}
