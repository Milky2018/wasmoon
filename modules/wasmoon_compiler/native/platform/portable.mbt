///|
/// Non-native builds have no executable host architecture or optional CPU
/// features. Compiling requires an explicit target.
#cfg(not(target="native"))
pub fn target_arch() -> Int32 {
  0
}

///|
#cfg(not(target="native"))
pub fn operating_system_abi_tag() -> Int32 {
  0
}

///|
#cfg(not(target="native"))
pub fn has_aarch64_lse() -> Bool {
  false
}

///|
#cfg(not(target="native"))
pub fn x64_feature_mask() -> Int32 {
  0
}
