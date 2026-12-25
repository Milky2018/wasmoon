# Wasmoon Architecture

Wasmoon is a WebAssembly runtime written in MoonBit. It provides a portable interpreter (`native+wasm`) and native JIT compilation for AArch64 and AMD64, built atop standalone, reusable hardware-target, register-allocation, compiler-backend, and WebAssembly-specification modules.

## System Overview

```text
WAT text ───────────────→ wasm_core/wat ─────┐
core Wasm binary ───────→ wasm_core/parser ──┴→ wasm_core model → wasm_core/validator
                                                                     ├→ instantiation → wasmoon/executor (native + wasm)
                                                                     └→ wasmoon_compiler/wasm_milkir/frontend
                                                                          → MilkIR (milkir + milkir/optimize)
                                                                          → direct target lowering (milkir/native + wasm_milkir/native)
                                                                          → target VCode (milkir/{x64,aarch64})
                                                                          → register allocation (milkir/vcode_regalloc → regalloc)
                                                                          → target emission (x64_target / aarch64_target assemblers)
                                                                          → verified code object (milkir/code_object)
                                                                          → v16 artifact (wasmoon_compiler/artifact)
                                                                          → wasmoon_jit installer & native runtime

WAST test script → wasm_core/wat → wasmoon/wast runner → the same validation and execution paths
```

The `wasmoon run` command and public Core executor instantiation APIs validate module snapshots before instantiation. Reusable `ValidatedModule` evidence owns an accepted snapshot; Store and instance metadata is private or immutable. Reference-bearing embedding calls use Store-bound `Function` and `RootedValue` handles. Deliberate raw engine and native ABI seams retain explicit preconditions; see [Core embedding boundaries](core-embedding.md).

## Workspace and Ownership

Each module in [moon.work](../moon.work) can be published independently.

### Reusable platform, specification, and compiler infrastructure

| Module | Internal dependencies | Responsibility |
| --- | --- | --- |
| `x64_target` | None (0 deps) | Pure x64 hardware platform module: ISA assembler (`CodeBuffer`, `x86_emit_*`), immediate/addressing predicates, SysV/Win64 ABI constants, and relocation/RIP-veneer linker (`prepare_x64_link`). |
| `aarch64_target` | None (0 deps) | Pure AArch64 hardware platform module: ISA assembler (`CodeBuffer`, local labels, `imm19` conditional branch relaxation), immediate/bitmask encoders, AAPCS64 ABI constants, and relocation/16B-veneer linker (`prepare_aarch64_link`). |
| `regalloc` | None (0 deps) | Machine-IR-independent backtracking register allocator and basic allocation types (`allocation_types`). |
| [`objdump`](../modules/objdump/disasm/README.mbt.md) | `x64_target`, `aarch64_target` | The `disasm` package decodes raw machine code with optional inline data and formats listings for Explore and the root CLI. |
| `milkir` | `regalloc`, `x64_target`, `aarch64_target`, `objdump` | General-purpose SSA IR and native compiler backend: IR & verification (`milkir`), optimization (`milkir/optimize`), streaming lowering (`milkir/native`, `native_types`, `native_lowering`), dense Target VCode (`milkir/vcode`, `milkir/vcode_regalloc`), target instruction selection/frames/emission (`milkir/x64`, `milkir/aarch64`), and verified unlinked machine code (`milkir/code_object`). |
| `wasm_core` | None (0 deps) | Core WebAssembly specification data model, binary codec, validator, and WAT/WAST parser & renderer. |
| `wasm_component` | `wasm_core` | Portable Component Model syntax, binary and text codecs, Canonical ABI modeling, validation, and WIT tooling. |

The compiler emits symbolic relocations so these modules can work independently of the runtime. `wasmoon_jit` resolves runtime addresses during installation.

### WebAssembly JIT and universal runtime modules

| Module | Targets & internal dependencies | Responsibility |
| --- | --- | --- |
| `wasmoon_compiler` | All targets, depends on `wasm_core`, `milkir`, `aarch64_target` and `x64_target` | Nova, Wasm dialect, frontend, optimization, lowering, VMContext layout, module compilation, v16 `.cwasm` codec and offline Explorer. |
| `wasmoon_jit` | Native, depends on `wasmoon_compiler`, `wasm_core` and `milkir` | Artifact verification, cache, trampolines, transactional installation, JIT C runtime and managed descriptors. Reexports compiler APIs for native callers. |
| `wasmoon` | `native+wasm`; depends on `wasm_core`, `wasm_component`, and on native only, `wasmoon_compiler` and `wasmoon_jit` | Universal WebAssembly runtime: portable Core `runtime` and `executor` on both `wasm` and `native`; Store-integrated `jit`/`jit/execution`, `host_io`, WASI Preview 1 (`wasi`), Component runtime facade (`component`), WASI Preview 2/0.3 (`wasi_component`, `wasi_http`), `wit_binding`, WAST runners, and CLIs (`wasmoon`, `wasmoon-tools`) on `native`. |

## Parsing and Validation

| Input | Entry package | Result |
| --- | --- | --- |
| Core `.wasm` binary | `wasm_core/parser` | `wasm_core/types.Module` |
| Core `.wat` text | `wasm_core/wat` | `wasm_core/types.Module` |
| `.wast` script | `wasm_core/wat` plus `wasmoon/wast` runner | Test commands and modules |
| Component binary | `wasm_component` plus `wasm_component/validator` | Validated portable component model |
| Component text | `wasm_component/text` plus `wasm_component/validator` | Validated portable component model |
| Persisted JIT artifact | `wasmoon_compiler/artifact` | Decoded v16 data, subject to native verification and producer trust |

Core modules pass through `wasm_core/validator` before the CLI instantiates or
compiles them. Portable component syntax and validation live in
`wasm_component` and `wasm_component/validator`; `wasmoon/component` composes
that validated model with product-owned execution.

## Execution Paths

### Interpreter

1. Parse WAT or core Wasm into the shared `wasm_core` model.
2. Validate the decoded module.
3. Instantiate imports, memories, tables, globals, elements, data segments, and the start function.
4. Execute through `wasmoon/executor` using runtime state from `wasmoon/runtime` (on either `native` or `wasm`).

### Compilation and native execution

[Nova](nova.md) emits machine code directly from validated Wasm on first
call. Tiered execution promotes hot functions through the optimizing
compiler described below. Both paths share the native ABI and installer.

The portable compiler performs steps 1–7. The offline
[`wasmoon_compiler/explore`](../modules/wasmoon_compiler/README.mbt.md)
API observes the same compilation in memory and renders text or HTML.
When hosted in WebAssembly, it requires an explicit x64 or AArch64 target
and uses the baseline Linux GNU ABI. Step 8 requires the native runtime.

1. Parse and validate the core module.
2. Build a canonical `wasmoon_compiler/wasm_milkir/frontend` translation context.
3. Translate each selected function into MilkIR and optimize it.
4. Stream verified core and WebAssembly-dialect MilkIR operations directly into an AArch64 or x64 lowering session (`milkir/aarch64` or `milkir/x64`), which constructs verified Target VCode.
5. Expose Target VCode directly through the read-only `regalloc.FunctionView`, run the verified backtracking allocator through `milkir/vcode_regalloc`, materialize its `AllocationPlan`, and construct a verified target frame.
6. Emit machine code via the zero-dependency `aarch64_target` or `x64_target` assembler along with relocations, traps, and safepoint metadata into a `milkir/code_object.UnlinkedCodeObject`.
7. Lay out the final function order and patch in-range, module-local calls and tail calls. The v16 artifact stores hot execution metadata (manifest, interned signatures and symbols, compact relocations, and safepoints) separately from cold diagnostic metadata (source sites, trap sites, and unwind directives) and the page-aligned code image.
8. Verify the manifest and code metadata in `wasmoon_jit`. Install live code from a staging buffer or map the code section of a trusted cache file privately. Resolve imports and runtime symbols, apply remaining fixups and publish executable code. Then initialize VMContext state and enter through trampolines. `wasmoon/jit/execution` binds this context to a `wasmoon/runtime.Store`.

The [artifact codec](../modules/wasmoon_compiler/artifact/README.mbt.md)
bounds decoding. The [native loader](../modules/wasmoon_jit/README.mbt.md#persisted-artifacts)
checks compatibility and metadata. Neither authenticates the producer or
proves that arbitrary machine instructions respect the Wasm sandbox.

The initial MilkIR pipeline unrolls canonical counted loops only when checked
signed or unsigned I32 or I64 arithmetic proves a constant trip count without
wraparound and the copies fit the code-growth budget. It remaps SSA values and
preserves effect order. Later, after GC memory placement, a separate pass can
unroll a memory loop with a dynamic bound. Each copied header keeps its own
condition so the loop can still exit on either iteration.

MilkIR uses its authoritative DFG for handwritten acyclic rewrites and GVN in
one dominator-order walk, not a separate equality-saturation graph. See the
[current optimizer design](milkir-optimizer.md) for semantic,
profitability and verification boundaries.

The `wasmoon_compiler/wasm_milkir/frontend` package is the reusable Wasm-to-MilkIR
translation boundary (`frontend/translator` and `frontend/embedding` separate
translation internals from embedding configuration).

### Component Core Execution

The component linker owns a `CoreExecutionEngine` seam rather than calling the
core interpreter directly. After a core module is instantiated, the engine
registers the shared module instance and receives a typed request for each
entry:

- `RunToCompletion` enters native JIT code and returns ordinary core results.
- `CallbackStep` enters native code for one Component Async callback step and
  returns normally to the scheduler.
- `Stackful` enters native code on a guarded fiber stack. A suspending canonical
  hostcall parks the activation and returns an opaque continuation.

Native resumption restores the original machine stack, hostcall and trap
activation state, and precise GC roots, then continues after the suspended
hostcall without replay. Explicit interpreter mode provides the equivalent
structured continuation. `PreferNative` is strict; an unavailable native route
is a structured error rather than an implicit fallback. Interpreter-owned
imports and re-exports request `InterpreterOnly` explicitly.

The `component` (`--run` and `--invoke`), `component-test`, and `serve`
commands select the unified core execution engine through
`--engine interp|nova|tiered|eager` (`tiered` by default for `component` and
`component-test`, `eager` by default for `serve`, with `--no-jit` retained as
an alias for `--engine interp`).

The stable library surface is `Milky2018/wasmoon/component`. It owns opaque
engine, runtime, instance, function, and call handles plus typed values and
structured errors; applications and CLI commands do not depend on
`component/runtime_impl` or `component_native`. WASI host worlds (`wasi_component`,
`wasi_http`) layer atop `wasmoon/component` rather than the reverse.
Default construction uses the strict native engine, `component_engine(engine)`
maps a unified `jit/execution.Engine` onto the matching component session
policy, and `interpreter_component_engine()` selects the continuation-aware
interpreter explicitly.
`Milky2018/wasm_component/wit` owns portable WIT parsing and resolution.
`Milky2018/wasmoon/wit_binding` can bind a resolved world eagerly against a
stable component instance, rejecting missing or incompatible exports before
the first call.

Component async execution uses one cooperative host event loop. MoonBit
processes and component tasks are logical scheduling units, not operating-system
threads. `component/runtime_impl` owns guest-visible tasks, waitables, and
continuations. The native adapter translates kqueue on macOS, epoll on Linux and the
interruptible descriptor wait on Windows into opaque `Pending`, `Ready`, or
`Cancelled` host registrations. Host futures observe those registrations through non-blocking `poll` and idempotent
`cancel` operations; the component scheduler resumes the stored continuation
when a host event becomes ready.

A Store and its continuations remain on their creation thread. Multiple parked
continuations may exist, but only one component entry chain is active at a
time. Cancellation is cooperative at scheduler and hostcall boundaries; it
releases the host registration, native stack, and parked GC roots without
arbitrary-instruction preemption.

Native WASI 0.3 runs on macOS AArch64, Linux AMD64 and Windows AMD64.
See the [threading limits](component-model-plan.md#supported-native-contract).
Use `ComponentCall::cancel` to abandon an invocation. The public
[`ComponentRuntime::close`](../modules/wasmoon/component/runtime_facade.mbt)
marks the runtime closed and cancels outstanding calls. If called during
execution, final cleanup waits for the active entry to unwind.

## IR and ABI Boundaries

MilkIR uses SSA values and block parameters rather than WebAssembly operand-stack state. Its core opcode contract consists of five semantic families: scalar, memory, call, vector, and typed extension operations. WebAssembly-specific operations are represented through the `wasmoon_compiler/wasm_milkir` dialect (with Wasm-specific traps carried via `TrapReason::User(code)`) or lowered into ordinary MilkIR operations by the frontend. Source-only fields such as WebAssembly SIMD memory indices, alignment hints, and immediate offsets are consumed before core IR construction.

`milkir/native_lowering` passes opaque transient value and block handles plus one operation at a time to the selected target, canonicalizing target-unsupported fused forms (`TargetSink` capability queries) before selection. It deliberately does not own function CFG, SSA, instruction, or verification storage; MilkIR remains the sole target-independent program representation. Target-specific VCode operations exist only inside `milkir/aarch64` or `milkir/x64`, while `aarch64_target` and `x64_target` remain zero-dependency hardware assemblers, ABI definitions, and relocation linkers. `wasmoon_compiler` defines the VMContext layout. Native tests verify field offsets against the C declarations in `wasmoon_jit`.

Register allocation does not own or copy a second machine-IR graph. `milkir/vcode_regalloc` adapts the selected target VCode to `regalloc`'s read-only `FunctionView`; both production targets use the same bundle-aware allocator. The aggregate target pipeline verifies selected VCode before allocation and independently verifies the materialized VCode allocation before frame planning. There is no lower-quality fallback allocator.

Target-neutral parallel assignments are linearized in `milkir/vcode` with one
dedicated transfer scratch per register bank. A shared legalization pass emits
explicit emergency save and restore steps when a stack-to-stack transfer would
otherwise clobber a live cycle value. Each target owns the optional physical
16-byte frame area and verifies its presence against the resolved move groups;
the area is raw codegen storage rather than an allocated stack slot or GC root.

Each target emitter produces machine code and symbolic metadata. Resolving Wasmoon runtime helpers, allocating executable memory, installing signal/trap integration, and constructing VMContext state occur after emission in `wasmoon_jit`. See [JIT ABI](jit-abi.md) for the embedding contract.

## Capability Coverage and Readiness

The repository includes broad implementation and test coverage for core WebAssembly, WASI Preview 1, SIMD, GC/reference proposals, exceptions, memory/table extensions, and an evolving subset of the component model. Presence in the source tree or test suite does not mean every specification corner, embedding configuration, operating system, or adversarial input has been audited.

Wasmoon is primarily developed with AI assistance and has not received the security review expected of a production WebAssembly sandbox. The interpreter, JIT native glue, process-level trap handling, WASI host access, component runtime, and proposal implementations should be treated as experimental unless independently audited for the intended deployment. Do not use the project as a security boundary or in production merely because a feature is listed as supported.

See the [support and evidence inventory](support.md) for current capability and command owners. Component-model limitations are tracked in [component/unsupported-matrix.md](component/unsupported-matrix.md), and development validation commands are documented in [development.md](development.md).

The native JIT uses the same verified register-allocation seam on both targets.
Target correctness, ABI behavior, metadata, and artifact validity are enforced
by CI. Historical backends are not retained or rebuilt as performance or
code-size baselines.
