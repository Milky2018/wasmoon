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

## Caching a validated binary

An embedder can reuse compiled code across processes with the same trusted
cache directory. Call `load_or_compile` from an async function, then bind the
returned artifact to the current instance’s imports.

```mbt
let input = @wasmoon_jit.ValidatedJITInput::parse(bytes)
let loaded = input.load_or_compile(cache_dir=cache_dir, opt_level=2, formbt~)
let module_ = @jit.JITModule::load_artifact_with_imports(
  loaded, signatures, imports,
)
```

The cache uses the CLI's artifact identity and compatibility checks. Changing
the source bytes or compilation policy, including `formbt`, selects a separate
entry. A hit skips compilation and its progress events. A missing or rejected
entry triggers compilation and verification. Wasmoon creates the cache
directory if its parent exists. If the cache is unavailable, the caller can
still use the freshly compiled artifact.
