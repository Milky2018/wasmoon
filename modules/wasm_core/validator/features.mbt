///|
/// Core validation policy shared by compilers, interpreters and tools.
#derive(Eq, Debug)
pub(all) struct WasmFeatures {
  bulk_memory : Bool
  stack_switching : Bool
}

///|
pub fn WasmFeatures::WasmFeatures(
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
) -> WasmFeatures {
  { bulk_memory, stack_switching, }
}
