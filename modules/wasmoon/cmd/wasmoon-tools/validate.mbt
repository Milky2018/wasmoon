///|
async fn cmd_validate(
  file : String,
  features : @validator.WasmFeatures,
) -> Unit {
  let mod_ = parse_module(file)

  // Validate the module
  @validator.validate_module_with_context(mod_, features~) catch {
    e => {
      println("\{file}: invalid")
      println(@validator.format_validation_error(e))
      @env.exit(1)
    }
  }
  println("\{file}: valid")
}
