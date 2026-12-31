///|
/// Match the pinned engine's GC-storage capability without rejecting unused
/// declarations or modules that independently use GC and stack switching.
/// This is an engine build restriction, not portable WebAssembly validation.
pub fn validate_continuation_gc_storage(
  module_ : @types.Module,
) -> Unit raise @runtime.RuntimeError {
  check_continuation_storage(@validator.detect_continuation_gc_storage(module_))
}

///|
/// Check engine restrictions using the result recorded during validation.
///
/// ```mbt check
/// test {
///   let validated = @validator.ValidatedModule::new(Module())
///   @executor.check_execution_capabilities(validated)
/// }
/// ```
pub fn check_execution_capabilities(
  validated : @validator.ValidatedModule,
) -> Unit raise @runtime.RuntimeError {
  check_continuation_storage(validated.uses_continuation_gc_storage())
}

///|
fn check_continuation_storage(used : Bool) -> Unit raise @runtime.RuntimeError {
  if used {
    raise UnsupportedGcContinuationStorage
  }
}
