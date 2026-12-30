///|
/// Match the pinned engine's GC-storage capability without rejecting unused
/// declarations or modules that independently use GC and stack switching.
/// This is an engine build restriction, not portable WebAssembly validation.
pub fn validate_continuation_gc_storage(
  module_ : @types.Module,
) -> Unit raise @runtime.RuntimeError {
  if @validator.detect_continuation_gc_storage(module_) {
    raise UnsupportedGcContinuationStorage
  }
}
