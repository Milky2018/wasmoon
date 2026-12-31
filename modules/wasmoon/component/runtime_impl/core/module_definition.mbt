///|
/// A decoded definition owns the syntax and positions from the same binary.
/// Only snapshots cross the boundary into callers that can edit a Module.
struct DecodedCoreModule {
  module_ : @types.Module
  bytes : Bytes
  validated : @core_validator.ValidatedModule?
  sources : Array[Array[@types.InstructionSource]]
}

///|
pub fn DecodedCoreModule::bytes(self : DecodedCoreModule) -> Bytes {
  self.bytes
}

///|
pub fn DecodedCoreModule::instruction_sources(
  self : DecodedCoreModule,
) -> Array[Array[@types.InstructionSource]] {
  self.sources.map(entries => entries.copy())
}

///|
pub(all) enum CoreModuleDefinition {
  HostModule(@types.Module)
  BinaryModule(DecodedCoreModule)
}

///|
pub fn CoreModuleDefinition::syntax(
  self : CoreModuleDefinition,
) -> @types.Module {
  match self {
    HostModule(module_) => module_
    BinaryModule(decoded) => decoded.module_.snapshot()
  }
}

///|
pub fn CoreModuleDefinition::decode(
  store : @runtime.Store,
  bytes : Bytes,
) -> CoreModuleDefinition raise ComponentRuntimeError {
  let (module_, sources) = store.decode_module_with_sources(bytes) catch {
    error =>
      match @runtime.RuntimeError::from_error(error) {
        Some(cause) => raise ComponentRuntimeError::from_core(cause)
        None => raise CoreModuleParseError(error.to_string())
      }
  }
  BinaryModule({ module_, bytes, sources, validated: None, })
}

///|
/// A custom decoder may substitute a different definition. Match the bytes
/// owned by the decoder, never the requested section or a mutable host AST.
pub fn CoreModuleDefinition::with_validation(
  self : CoreModuleDefinition,
  component : @component_validator.ValidatedComponent,
) -> CoreModuleDefinition {
  match self {
    HostModule(_) => self
    BinaryModule(decoded) =>
      BinaryModule({
        ..decoded,
        validated: component.core_module(decoded.bytes),
      })
  }
}

///|
/// Return the validation of the immutable binary, if available.
pub fn CoreModuleDefinition::validation(
  self : CoreModuleDefinition,
) -> @core_validator.ValidatedModule? {
  match self {
    HostModule(_) => None
    BinaryModule(decoded) => decoded.validated
  }
}
