///|
/// Protected validation evidence over an independently owned module snapshot.
/// Accessors return editable section copies, never the accepted backing arrays.
struct ValidatedModule {
  module_ : @types.Module
  features : WasmFeatures
}

///|
/// The policy used to validate this snapshot.
pub fn ValidatedModule::features(self : ValidatedModule) -> WasmFeatures {
  self.features
}

///|
/// A closed set of Core modules with no host-provided GC objects can only
/// construct managed objects if one of them declares a struct or array type.
pub fn ValidatedModule::declares_gc_objects(self : ValidatedModule) -> Bool {
  self.module_.types.any(t => t.composite is (Struct(_) | Array(_)))
}

///|
pub fn ValidatedModule::new(
  module_ : @types.Module,
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  features~ : WasmFeatures = WasmFeatures(bulk_memory~, stack_switching~),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  validate_module(module_, features~)
  { module_, features, }
}

///|
/// Validate an independently owned snapshot with function/instruction context
/// diagnostics attached to any raised `ValidationError::WithContext`.
pub fn ValidatedModule::new_with_context(
  module_ : @types.Module,
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  features~ : WasmFeatures = WasmFeatures(bulk_memory~, stack_switching~),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  validate_module_with_context(module_, features~)
  { module_, features, }
}

///|
pub fn ValidatedModule::snapshot(self : ValidatedModule) -> @types.Module {
  self.module_.snapshot()
}

///|
pub fn ValidatedModule::function(
  self : ValidatedModule,
  index : Int32,
) -> (@types.FunctionCode, Int32, @types.FuncType)? {
  guard index >= 0 && index < self.module_.codes.length() else { return None }
  let type_index = self.module_.funcs[index]
  Some(
    (
      self.module_.codes[index],
      type_index,
      self.module_.validated_func_type_at(type_index),
    ),
  )
}

///|
/// The start index from the accepted snapshot, independent of host callbacks.
pub fn ValidatedModule::start(self : ValidatedModule) -> Int32? {
  self.module_.start
}
