# Native Compile Progress API

Use [`Milky2018/wasmoon_compiler.compile_module`](../modules/wasmoon_compiler/pkg.generated.mbti)
for binary compilation on main. The [native facade](../modules/wasmoon_jit/pkg.generated.mbti)
reexports it. Pass `on_progress` alongside optional features, target,
diagnostics, cancellation, NaN and MoonBit profile settings.
The caller can catch parse, validation, target, manifest, optimization and lowering errors directly.
Optimization and lowering errors include the function index. A failed compilation emits one
`Failed` event with the diagnostic before raising the error.

## Progress callback

Omitting `on_progress` skips progress timing and event construction.
With a listener, `Regalloc` and `Codegen` mark the start of register allocation
and machine code emission. An allocation retry for the same function does
not repeat the `Regalloc` notification.

Each `CompileProgress` event includes the following fields.

- `stage`: `Parse`, `Verify`, `Translate`, `Optimize`, `Lower`, `Regalloc`, `Codegen`, `Link`, `Done`, `Failed`
- `func_idx`, `func_name` (for per-function stages)
- `total_funcs`, `compiled_funcs`
- `elapsed_us` (microseconds since compile start)
- `message` (set on failed stage)

This API is intended for deterministic progress UI and better operator visibility during module compilation.

## Caching a validated binary

An embedder can reuse compiled code across processes with the same trusted
[cache directory](../modules/wasmoon_jit/README.mbt.md#persisted-artifacts).
Call `load_or_compile` from an async function, then bind the returned
artifact to the current instance’s imports.

```mbt
let input = @wasmoon_jit.ValidatedJITInput::parse(bytes)
let loaded = input.load_or_compile(cache_dir=cache_dir, formbt~)
let module_ = @jit.JITModule::load_with_import_resolver(
  loaded,
  signatures,
  @core_jit.jit_import_resolver(instance, store),
)
defer module_.close()
```

The cache uses the CLI's artifact identity and compatibility checks. Changing
the source bytes or compilation policy, including `formbt`, selects a separate
entry. A hit skips compilation and its progress events. A missing or rejected
entry triggers compilation and verification. Wasmoon creates the cache
directory if its parent exists. If the cache is unavailable, the caller can
still use the freshly compiled artifact.
