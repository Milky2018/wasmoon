///|
pub using @milkir {type Function}

///|
/// Native trap payload codes reserved by the WebAssembly dialect.
pub const WASM_TRAP_INDIRECT_CALL_TYPE_MISMATCH : Int32 = 2

///|
pub const WASM_TRAP_TABLE_OUT_OF_BOUNDS : Int32 = 7

///|
pub const WASM_TRAP_UNINITIALIZED_ELEMENT : Int32 = 11

///|
pub const WASM_TRAP_UNDEFINED_ELEMENT : Int32 = 12

///|
pub const WASM_TRAP_ATOMIC_WAIT_NON_SHARED_MEMORY : Int32 = 13
