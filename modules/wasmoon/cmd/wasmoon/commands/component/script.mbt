///|
/// Run the unstable component-spec conformance harness without printing output.
pub async fn run_component_script(
  path : String,
  error_format : ComponentErrorFormat,
  use_jit~ : Bool = true,
  formbt~ : Bool = false,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> Int32 {
  @component_conformance.run_component_script(
    path,
    match error_format {
      Text => Text
      Json => Json
    },
    use_jit~,
    formbt~,
    component_implements~,
    features~,
  )
}

///|
/// Run the unstable component-spec conformance harness as a CLI command.
pub async fn run_component_script_cli(
  path : String,
  error_format : ComponentErrorFormat,
  use_jit~ : Bool = true,
  formbt~ : Bool = false,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> Int32 {
  @component_conformance.run_component_script_cli(
    path,
    match error_format {
      Text => Text
      Json => Json
    },
    use_jit~,
    formbt~,
    component_implements~,
    features~,
  )
}
