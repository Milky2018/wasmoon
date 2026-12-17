///|
pub using @compiler {
  any_convert_extern,
  array_copy,
  array_fill,
  array_get,
  array_get_s,
  array_get_u,
  array_init_data,
  array_init_elem,
  array_len,
  array_new,
  array_new_data,
  array_new_default,
  array_new_elem,
  array_new_fixed,
  array_set,
  atomic_notify,
  atomic_wait,
  call_indirect_multi,
  call_multi,
  call_ref_multi,
  continuation_operation,
  data_drop,
  decode,
  decode_context_field,
  decode_error,
  decode_global_cell_context_field,
  decode_memory_base_context_field,
  decode_opcode,
  delegate,
  descriptor,
  descriptor_by_name,
  elem_drop,
  emit_throw,
  emit_throw_ref,
  encode,
  extern_convert_any,
  get_exception_ref,
  get_exception_tag,
  get_exception_value,
  get_exception_value_count,
  get_func_ref,
  get_spilled_local,
  global_cell_context_field,
  i31_get_s,
  i31_get_u,
  i31_new,
  load_global_cell,
  load_mem_base,
  memory_base_context_field,
  memory_copy,
  memory_fill,
  memory_grow,
  memory_init,
  memory_size,
  ref_cast,
  ref_eq,
  ref_test,
  return_call_indirect_multi,
  return_call_multi,
  return_call_ref_multi,
  spill_locals_for_throw,
  struct_get,
  struct_get_s,
  struct_get_u,
  struct_new,
  struct_new_default,
  struct_set,
  table_copy,
  table_fill,
  table_grow,
  table_init,
  try_table_begin,
  try_table_end,
  validate_extension,
  validate_global_value,
  verify_function,
  verify_function_with_context,
  wasm_externref_type,
  wasm_funcref_type,
  type RuntimeSymbols,
  type WasmContextField,
  type WasmDefinedTypeContract,
  type WasmFieldContract,
  type WasmFunctionContract,
  type WasmFunctionEffects,
  type WasmOpcode,
  type WasmRuntimeHelper,
  type WasmStorageContract,
  type WasmTableContract,
  type WasmValidationContext,
  type WasmValidationResolvers,
  type Function,
}

///|
pub const EXTERNREF_TAG : Int64 = @compiler.EXTERNREF_TAG

///|
pub const FUNCREF_TAG : Int64 = @compiler.FUNCREF_TAG

///|
pub const NULL_REF : Int64 = @compiler.NULL_REF

///|
pub const WASM_DIALECT : String = @compiler.WASM_DIALECT

///|
pub const WASM_TRAP_ATOMIC_WAIT_NON_SHARED_MEMORY : Int32 = @compiler.WASM_TRAP_ATOMIC_WAIT_NON_SHARED_MEMORY

///|
pub const WASM_TRAP_INDIRECT_CALL_TYPE_MISMATCH : Int32 = @compiler.WASM_TRAP_INDIRECT_CALL_TYPE_MISMATCH

///|
pub const WASM_TRAP_TABLE_OUT_OF_BOUNDS : Int32 = @compiler.WASM_TRAP_TABLE_OUT_OF_BOUNDS

///|
pub const WASM_TRAP_UNDEFINED_ELEMENT : Int32 = @compiler.WASM_TRAP_UNDEFINED_ELEMENT

///|
pub const WASM_TRAP_UNINITIALIZED_ELEMENT : Int32 = @compiler.WASM_TRAP_UNINITIALIZED_ELEMENT
