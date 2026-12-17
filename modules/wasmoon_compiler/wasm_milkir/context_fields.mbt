///|
const MEMORY_BASE_CONTEXT_FIELD : Int32 = 0

///|
const GLOBAL_CELL_CONTEXT_FIELD : Int32 = 1

///|
#derive(Eq, Debug)
pub(all) enum WasmContextField {
  MemoryBase(Int32)
  GlobalCell(Int32)
}

///|
pub extend WasmContextField with Eq::{equal, not_equal}

///|
pub extend WasmContextField with Debug::{to_repr}

///|
pub fn memory_base_context_field(memory_index : Int32) -> @milkir.ContextField {
  ContextField(WASM_DIALECT, MEMORY_BASE_CONTEXT_FIELD, [memory_index], Ptr)
}

///|
pub fn global_cell_context_field(global_index : Int32) -> @milkir.ContextField {
  ContextField(WASM_DIALECT, GLOBAL_CELL_CONTEXT_FIELD, [global_index], Ptr)
}

///|
pub fn decode_context_field(field : @milkir.ContextField) -> WasmContextField? {
  if field.dialect != WASM_DIALECT ||
    field.parameters.length() != 1 ||
    field.parameters[0] < 0 ||
    field.ty != Ptr {
    return None
  }
  match field.key {
    MEMORY_BASE_CONTEXT_FIELD => Some(MemoryBase(field.parameters[0]))
    GLOBAL_CELL_CONTEXT_FIELD => Some(GlobalCell(field.parameters[0]))
    _ => None
  }
}

///|
pub fn decode_memory_base_context_field(field : @milkir.ContextField) -> Int32? {
  match decode_context_field(field) {
    Some(MemoryBase(index)) => Some(index)
    _ => None
  }
}

///|
pub fn decode_global_cell_context_field(field : @milkir.ContextField) -> Int32? {
  match decode_context_field(field) {
    Some(GlobalCell(index)) => Some(index)
    _ => None
  }
}

///|
pub fn validate_global_value(data : @milkir.GlobalValueData) -> String? {
  match data {
    ContextField(field, stability, region) =>
      match decode_context_field(field) {
        Some(MemoryBase(memory_index)) =>
          if region == Heap(memory_index) {
            None
          } else {
            Some(
              "malformed Wasm memory-base global: memory \{memory_index} must produce heap[\{memory_index}] provenance",
            )
          }
        Some(GlobalCell(global_index)) =>
          if region == Context && stability == Stable {
            None
          } else {
            Some(
              "malformed Wasm global-cell global \{global_index}: expected stable context provenance",
            )
          }
        None =>
          Some(
            "unknown or malformed Wasm context field \{field.dialect}:\{field.key}",
          )
      }
  }
}
