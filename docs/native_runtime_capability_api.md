# Native Runtime Capability Query API

The [runtime interface](../modules/wasmoon/runtime/pkg.generated.mbti) exposes
`runtime_version()`, `supports_feature(RuntimeFeature)`, individual
`supports_*()` helpers and `runtime_capabilities()`. The snapshot contains
`version` and one boolean per feature. These are build properties.

| [Feature](../modules/wasmoon/runtime/capability.mbt) | native | wasm |
| --- | --- | --- |
| Interpreter, SIMD, RelaxedSIMD, ReferenceTypes, FunctionReferences, TailCall, ExceptionHandling, GC, Memory64, MultiMemory | true | true |
| JIT, ComponentModel, WasiPreview1 | true | false |
| Threads | false | false |

For example, `supports_jit()` remains true in a native build running with
`run --engine interp`. It does not probe CPU features, executable mappings or success
compiling a particular module. `supports_threads()` remains false even when
[Core validation](feature-control.md#core-feature-policy) allows atomic
instructions and shared memory. That policy provides no guest thread launcher.

Check the [target tests](../modules/wasmoon/runtime/capability_wbtest.mbt)
on both backends. Consult [platform and release evidence](support.md)
separately for OS constraints, host grants and native artifact compatibility.
