///|
pub fn wasm_runtime_symbols() -> @wasm_milkir.RuntimeSymbols {
  RuntimeSymbols("wasmoon.runtime")
}

///|
pub fn gc_function_frame_enter_symbol() -> String {
  "wasmoon.runtime.gc.function_frame_enter"
}

///|
pub fn gc_function_frame_leave_symbol() -> String {
  "wasmoon.runtime.gc.function_frame_leave"
}
