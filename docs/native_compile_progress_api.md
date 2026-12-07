# Native Compile Progress API

The `Milky2018/wasmoon/cmd/wasmoon/commands` package compiles a Wasm binary with
`compile_module(module_bytes, opt_level?, on_progress?, enable_cancellation?, nan_canonicalization?, formbt?) -> Artifact raise JITCompileError`.
The caller can catch parse, validation, target, manifest, optimization and lowering errors directly.
Optimization and lowering errors include the function index. A failed compilation emits one
`failed` event with the diagnostic before raising the error.

## Progress callback

`on_progress` receives `CompileProgress` events with:

- `stage`: `parse`, `verify`, `translate`, `optimize`, `lower`, `regalloc`, `codegen`, `link`, `done`, `failed`
- `func_idx`, `func_name` (for per-function stages)
- `total_funcs`, `compiled_funcs`
- `elapsed_us` (microseconds since compile start)
- `message` (set on failed stage)

This API is intended for deterministic progress UI and better operator visibility during module compilation.
