# Native Structured Trap Report API

The [JIT module](../modules/wasmoon/jit/pkg.generated.mbti) exposes a structured [native report](../modules/wasmoon_jit/pkg.generated.mbti).

- Package: `Milky2018/wasmoon/jit`
- API: `JITModule::get_last_trap_report() -> TrapReport?`

## Behavior

- `JITModule::call_with_context(...)` raises `JITTrap(kind, message)` with a structured kind and enriched text.
- On trap, Wasmoon also stores a machine-readable `TrapReport` in the `JITModule`.
- On a successful call, the previous trap report is cleared.

## `TrapReport` fields

- `trap_kind` carries the decoded `JITTrapKind`. `message` carries the diagnostic text.
- The native context includes `signal`, `signal_name`, `pc`, `link_register`, `fp`, `frame_return_address`, `fault_addr`, and `trap_immediate`. Register dumps use the executing architecture’s register names.
- Resolved wasm location: `wasm_func_idx`, `wasm_func_name`, `wasm_offset`, `native_offset`
- Caller chain: `wasm_frames : Array[WasmTrapFrame]`
- Optional host frame bucket: `host_frames` (reserved for future expansion)
- With debug data enabled, `dump` carries the suggested filename and captured contents. The CLI writes this file on `-D dump-on-trap` (also `--dump-on-trap`) and reports its path. Embedders can write the contents from their own I/O context.

`WasmTrapFrame` includes:
- `pc`
- `func_idx`
- `func_name`
- `wasm_offset`
- `native_offset`

Both offsets are optional on reports and frames. The former is an absolute
byte position in the input Wasm binary, the latter a function-relative machine
code displacement. See [source positions](core-embedding.md#native-trap-source-positions).
