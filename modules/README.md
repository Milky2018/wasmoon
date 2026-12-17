# Workspace Modules

The [current workspace](../moon.work) contains 10 standalone publishable MoonBit modules forming a strict acyclic dependency graph across hardware targets, compiler infrastructure, WebAssembly specifications, JIT compilation, and universal runtime execution:

| Module / Package | Role | Stable entry points |
| --- | --- | --- |
| `Milky2018/x64_target` | Zero-dependency x64 hardware platform module: ISA assembler, immediate/addressing predicates, SysV/Win64 ABI constants, and relocation/veneer linker. | `CodeBuffer`, `x86_emit_*`, `X64Reloc`, `X64LinkPlan`, and `prepare_x64_link`. |
| `Milky2018/aarch64_target` | Zero-dependency AArch64 hardware platform module: ISA assembler (with conditional branch relaxation), immediate/bitmask encoders, AAPCS64 ABI constants, and relocation/veneer linker. | `CodeBuffer`, `emit_*`, `AArch64Reloc`, `AArch64LinkPlan`, and `prepare_aarch64_link`. |
| [`Milky2018/objdump`](objdump/disasm/README.mbt.md) | Portable x64 and AArch64 disassembly with inline data support. | `objdump` CLI on native and Wasm hosts, `disassemble` and `dump` in `Milky2018/objdump/disasm`. |
| `Milky2018/regalloc` | Zero-dependency, machine-IR-independent register allocator and basic allocation types. | Read-only `FunctionView`, `MachineEnv`, `RegallocConfig`, `AllocationSink`, and verified `AllocationPlan`. |
| `Milky2018/milkir` | Cranelift-like SSA IR and general native compiler backend. | `Function`, `FunctionBuilder`, `Signature`, `Type`, verification, CFG, and `milkir/optimize` passes. |
| `Milky2018/milkir/native` | Direct MilkIR-to-native-target streaming producer (`native_types`, `native_lowering`). | `lower_core_to_sink`, `TargetSink`, `DirectBuilder`, `function_signature`, and dialect-adapter entry points. |
| `Milky2018/milkir/backend` | End-to-end MilkIR-to-`UnlinkedCodeObject` compiler over internal `vcode`, `vcode_regalloc`, `x64`, `aarch64`, and `code_object`. | `compile_core_function` and `UnlinkedCodeObject`. |
| `Milky2018/wasm_core` | Zero-dependency Core WebAssembly spec model, binary parser/encoder, validator, and WAT/WAST parser & renderer. | `types.Module`, `parser`, `encoder`, `validator.validate_module`, `ValidatedModule`, and `wat.parse`/`parse_wast`/`render`. |
| `Milky2018/wasm_component` | Portable Component Model binary/text codec, validator, Canonical ABI model, and WIT tooling. | `parse_component`, `encode_component`, `validator.validate_component`, `text.parse_component_wat`, and `wit.*`. |
| [`Milky2018/wasmoon_compiler`](wasmoon_compiler/README.mbt.md) | Portable Wasm compiler, v15 artifact format and offline Explorer. | `compile_module`, `compile_module_to_jit`, `NativeCompiler`, `NovaCompiler`, `wasm_milkir/*`, `artifact`, and `explore`. |
| `Milky2018/wasmoon_jit` | Native JIT runtime, Nova entry tables, artifact verification, caching and installation. | `ValidatedJITInput`, `load_artifact`, `JitCodeInstaller`, and reexported compiler APIs. |
| `Milky2018/wasmoon` | Universal WebAssembly runtime (`native+wasm`): portable Core `runtime`/`executor` on `wasm` and `native`, plus Store-bound `jit`/`jit/execution`, `wasi`, `component`, `wasi_component`, `wasi_http`, `wit_binding`, and CLIs on `native`. | `runtime.Store`, `runtime.Linker`, `executor.Function`, `jit/execution.JITModuleContext`, `component.ComponentRuntime`, and `wit_binding.bind_world`. |

Native execution binds existing Store tables through `bind_instance_tables`;
instantiation owns element initialization.

For published packages, check the [release comparison](../docs/support.md#source-and-release).

## Tested READMEs

From the workspace root, run the checked examples on native and repeat the
portable embedding, compiler and disassembly examples on wasm. Fences marked
`skip` or `nocheck` require separate review in their enclosing application.

```bash
moon test $(git ls-files 'modules/**/README.mbt.md') --target native --warn-list +73 --deny-warn
moon test modules/wasmoon/README.mbt.md modules/wasmoon/executor/README.mbt.md \
  modules/wasmoon_compiler/README.mbt.md modules/objdump/disasm/README.mbt.md \
  --target wasm --deny-warn
```

Use these examples as user-facing smoke tests. They should demonstrate normal
end-to-end workflows such as assembling x64/AArch64 machine code, building and
compiling MilkIR to unlinked code objects, compiling WebAssembly modules into
verified JIT artifacts, and executing WebAssembly through the runtime API.
