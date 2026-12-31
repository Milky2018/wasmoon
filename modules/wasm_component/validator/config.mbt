///|
/// Validation knobs for component-model validation.
///
/// This validator currently mixes:
/// - generic component-model structural validation, and
/// - WIT-encoding-specific name rules (kebab-case / package names).
///
/// Some upstream suites (e.g. wasmtime) use non-kebab import names like "I1".
/// Keep this configurable so we can validate both suites.
pub struct ComponentValidationConfig {
  wit_names : Bool
  component_implements : Bool
  features : @core_validator.WasmFeatures
}

///|
pub fn ComponentValidationConfig::ComponentValidationConfig(
  wit_names : Bool,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> ComponentValidationConfig {
  { wit_names, component_implements, features, }
}

///|
pub fn ComponentValidationConfig::default() -> ComponentValidationConfig {
  ComponentValidationConfig(true)
}

///|
/// Evidence that a component completed structural validation successfully.
///
/// The constructor is package-private. Runtime instantiation boundaries accept
/// this type instead of a raw component so validation failure cannot be
/// swallowed before execution.
struct ValidatedComponent {
  component_bytes : Bytes
  validated_core_by_bytes : Map[Bytes, @core_validator.ValidatedModule]
}

///|
/// Return evidence only for the exact Core binary checked in this component
/// or one of its nested components, under this component's feature policy.
pub fn ValidatedComponent::core_module(
  self : ValidatedComponent,
  bytes : Bytes,
) -> @core_validator.ValidatedModule? {
  self.validated_core_by_bytes.get(bytes)
}

///|
/// Return the immutable binary snapshot covered by this validation evidence.
///
/// `Bytes` has no mutation interface, so returning the stored value cannot
/// invalidate the evidence or affect later instantiations.
pub fn ValidatedComponent::component_bytes(self : ValidatedComponent) -> Bytes {
  self.component_bytes
}
