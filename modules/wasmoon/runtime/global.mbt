///|
/// Runtime representation of a global variable
#derive(Debug)
struct GlobalInstance {
  mut binding : ResourceBinding?
  type_ : @types.GlobalType
  mut value : @types.Value
  mut native : NativeGlobalStorage?
}

///|
pub fn GlobalInstance::GlobalInstance(
  type_ : @types.GlobalType,
  value : @types.Value,
) -> GlobalInstance raise RuntimeError {
  guard value_fits_kind(value, type_.value_type) else { raise TypeMismatch }
  { type_, value, native: None, binding: None, }
}

///|
pub fn GlobalInstance::get(
  self : GlobalInstance,
) -> @types.Value raise RuntimeError {
  check_resource_open(self.binding)
  match self.native {
    Some(state) => (state.binding.read)()
    None => self.value
  }
}

///|
pub fn GlobalInstance::set(
  self : GlobalInstance,
  value : @types.Value,
) -> Unit raise RuntimeError {
  check_resource_open(self.binding)
  guard value_fits_kind(value, self.type_.value_type) else {
    raise TypeMismatch
  }
  if !self.type_.mutable {
    raise TypeMismatch // attempting to mutate immutable global
  }
  match self.native {
    Some(state) => (state.binding.write)(value)
    None => self.value = value
  }
}

///|
/// Get global type for type checking
pub fn GlobalInstance::get_type(self : GlobalInstance) -> @types.GlobalType {
  self.type_
}

///|
/// Shared native storage for one store global, independent of module indices.
pub(all) struct NativeGlobalBinding {
  address : Int64
  root : () -> @types.Value
  read : () -> @types.Value raise RuntimeError
  write : (@types.Value) -> Unit raise RuntimeError
  release : () -> Unit
}

///|
pub impl Debug for NativeGlobalBinding with fn to_repr(_self) {
  Repr::literal("NativeGlobalBinding")
}

///|
pub fn GlobalInstance::native_binding(
  self : GlobalInstance,
) -> NativeGlobalBinding? {
  self.native.map(state => state.binding)
}

///|
#derive(Debug)
pub struct NativeGlobalStorage {
  binding : NativeGlobalBinding
  words : FixedArray[Int64]?
}

///|
pub fn GlobalInstance::native_storage(
  self : GlobalInstance,
) -> NativeGlobalStorage? {
  self.native
}

///|
pub fn GlobalInstance::bind_storage(
  self : GlobalInstance,
  storage : NativeGlobalStorage,
) -> Unit {
  self.native = Some(storage)
}

///|
pub fn GlobalInstance::bind_native(
  self : GlobalInstance,
  binding : NativeGlobalBinding,
) -> Unit {
  self.bind_storage({ binding, words: None, })
}

///|
fn GlobalInstance::close(self : GlobalInstance) -> Unit {
  if self.binding is Some(binding) {
    binding.active.val = false
  }
  self.value = Null
  if self.native is Some(state) {
    self.native = None
    (state.binding.release)()
  }
}

///|
fn GlobalInstance::root(self : GlobalInstance) -> @types.Value {
  match self.native {
    Some(state) => (state.binding.root)()
    None => self.value
  }
}

///|
pub extend NativeGlobalBinding with Debug::{to_repr}
