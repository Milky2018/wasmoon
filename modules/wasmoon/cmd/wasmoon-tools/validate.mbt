///|
async fn cmd_validate(file : String) -> Unit {
  let mod_ = parse_module(file)

  // Validate the module
  @validator.validate_module_with_context(mod_) catch {
    e => {
      println("\{file}: invalid")
      println(@validator.format_validation_error(e))
      @env.exit(1)
    }
  }
  println("\{file}: valid")
}
