///|
const MEMORY_BASE_CONTEXT_FIELD : Int32 = 0

///|
const GLOBAL_CELL_CONTEXT_FIELD : Int32 = 1

///|
pub fn memory_base_context_field(memory_index : Int32) -> @milkir.ContextField {
  ContextField(WASM_DIALECT, MEMORY_BASE_CONTEXT_FIELD, [memory_index], Ptr)
}

///|
pub fn global_cell_context_field(global_index : Int32) -> @milkir.ContextField {
  ContextField(WASM_DIALECT, GLOBAL_CELL_CONTEXT_FIELD, [global_index], Ptr)
}

///|
pub fn decode_memory_base_context_field(field : @milkir.ContextField) -> Int32? {
  if field.dialect != WASM_DIALECT ||
    field.key != MEMORY_BASE_CONTEXT_FIELD ||
    field.parameters.length() != 1 ||
    field.parameters[0] < 0 ||
    field.ty != Ptr {
    return None
  }
  Some(field.parameters[0])
}

///|
pub fn decode_global_cell_context_field(field : @milkir.ContextField) -> Int32? {
  if field.dialect != WASM_DIALECT ||
    field.key != GLOBAL_CELL_CONTEXT_FIELD ||
    field.parameters.length() != 1 ||
    field.parameters[0] < 0 ||
    field.ty != Ptr {
    return None
  }
  Some(field.parameters[0])
}

///|
pub fn validate_global_value(data : @milkir.GlobalValueData) -> String? {
  match data {
    ContextField(field, stability, region) =>
      match decode_memory_base_context_field(field) {
        Some(memory_index) =>
          if region == Heap(memory_index) {
            None
          } else {
            Some(
              "malformed Wasm memory-base global: memory \{memory_index} must produce heap[\{memory_index}] provenance",
            )
          }
        None =>
          match decode_global_cell_context_field(field) {
            Some(global_index) =>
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
}
