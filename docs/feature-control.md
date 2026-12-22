# Wasmoon feature and runtime controls

Wasmoon configures Core validation independently of host imports and native
heap allocation. For example, enabling the GC proposal permits GC instructions.
A numeric program still runs without allocating a native object heap.
The [runtime capability API](native_runtime_capability_api.md) reports build
support independently of these settings. See also the [CLI guide](cli.md).

## Command line

Use `wasmoon run -W help` for Core settings and `wasmoon run -S help` for
Preview 1. Each group lists the defaults, a short description and its
requirements for the selected command. The spelling follows a subset of
[Wasmtime option groups](https://docs.wasmtime.dev/cli-options.html) with
additional Wasmoon-specific keys.

```sh
wasmoon run -D debug-info,logging --invoke add --arg 5 --arg 3 examples/add.wat
wasmoon run -S cli=n -W gc=n,simd=n app.wasm
wasmoon run -S cli=n -W all-proposals=n app.wasm
wasmoon run -W gc-support=n -O formbt app.wasm
wasmoon run -S cli=y,inherit-stdin=n --dir-ro ./data::/data app.wasm
wasmoon test -W bulk-memory=n suite.wast
wasmoon explore -W gc=n -C enable-cancellation --stage milkir app.wasm
wasmoon-tools validate -W gc=n app.wasm
wasmoon run -W help
```

| Group | Keys and defaults | Scope |
| --- | --- | --- |
| `-W, --wasm` | Proposal switches below. `nan-canonicalization=n` controls floating-point behavior. `gc-support=y` permits managed Wasm heap use. | Core policy, execution semantics |
| `-S, --wasi` | `cli=y`, `inherit-stdin=y`, `inherit-stdout=y`, `inherit-stderr=y`, `inherit-env=n` | Built-in Preview 1 host in `run` |
| `-D, --debug` | `logging=n`, `debug-info=n`, `dump-on-trap=n` | Diagnostics and DWARF registration |
| `-O, --optimize` | `formbt=n` | MoonBit JIT profile |
| `-C, --codegen` | `enable-cancellation=n` | Model cancellation safepoints in `explore` only |

Use `--no-jit` to select the interpreter. File names, `--invoke`, `--arg`,
`--preload`, `--dir`, `--dir-ro`, `--env`, output formats, inspection filters,
network grants and test harness options remain separate command arguments.
Core commands and Component execution share the MilkIR optimization pipeline.
Each execution path retains its required cancellation checks.

### Which commands accept which settings?

| Command | Accepted settings |
| --- | --- |
| `run` | All Core `-W` settings, all `-S` and `-D` keys, `-O formbt`, `--no-jit` |
| `test` | Core proposals, NaN canonicalization, `-O formbt`, `--no-jit`. WAST host fixtures and `--wasmtime-validation` remain independent. |
| `explore` | Core proposals, NaN canonicalization, `-D logging`, `-O formbt`, `-C enable-cancellation`. Compiles without executing or reading the cache. |
| `wasmoon-tools validate`, Core `wat2wasm` | Core proposals only. Component text conversion rejects Core flags. |
| `component --validate`, `--run`, `--invoke`, `component-test`, `serve` | Core proposals for nested modules and middleware, plus `-W component-implements`. Execution accepts `-O formbt`. |
| `component --run --http` | Also accepts `-D logging` for HTTP diagnostics. Network grants and Preview 2/3 host selection remain separate. |
| Parse-only commands, `disasm`, `wasm2wat`, WIT and JSON conversion | No execution or validation switches. Unsupported input can still be inspected. |

The `gc-support` setting applies to `run`. WAST and component Stores can grow
as the script or host adds modules. They keep their existing heap provisioning.

## Resolving dependencies

A bare key means `y`. Accepted values are `y`, `n`, `true` and `false`. Repeat
groups or separate keys with commas. After `--`, the guest receives the
remaining arguments unchanged, including `-W` and `-D`.

1. Start with the defaults in the [feature table](#core-feature-policy).
   `all-proposals` sets a baseline for Core proposals only.
2. Apply individual settings. Equal duplicates coalesce. Conflicting values
   for a key, including aliases, fail. Argument order never breaks a tie.
3. An explicit `y` enables omitted prerequisites. An explicit `n` disables
   implicit dependents. Both rules propagate through the entire chain.
   A conflict between explicit settings is a usage error.

| Command options | Result |
| --- | --- |
| `-W all-proposals=n,gc=y` | Enables only GC, function references and reference types among Core proposals. |
| `-W reference-types=n` | Also disables function references and GC. |
| `-W gc=n` | Keeps function references and reference types available. |
| `-W simd=n` | Also disables relaxed SIMD. |
| `-W simd=n -W relaxed-simd=y` | Exits with 2 in either order. |
| `-W gc-support=n,gc=y` | Exits with 2. Core `run` requires heap permission for GC. |
| `-S cli=n --dir .` | Exits with 2. A directory grant requires the built-in host. |
| `-S cli=n` with an unresolved Preview 1 import | Linking fails even with a warm cache. |

### Host, debugging and execution options

| Setting | Default | Requirement or effect |
| --- | --- | --- |
| `-S cli` | y | Disabling skips the built-in Preview 1 host and turns off implicit stream inheritance. |
| `-S inherit-stdin`, `inherit-stdout`, `inherit-stderr` | y with `cli=y` | Explicit inheritance requires `cli=y`. |
| `-S inherit-env` | n | Requires `cli=y`. Explicit `--env` values take precedence. |
| `-S common` | n | Enables all three streams. Explicitly disabling any of them conflicts. |
| `--dir`, `--dir-ro`, `--env` in Core `run` | none | Require `cli=y`. |
| `-D debug-info`, `dump-on-trap` | n | Require JIT execution. Enabling either with `--no-jit` exits with 2. |
| `-D logging` | n | Independent of DWARF. On `component` it requires `--run --http`. |
| `-O formbt` | n | Enables MoonBit-specific JIT optimizations (closure/adapter specialization, unused GC struct elision, balanced RC and adjacent memory folds). Has no effect in interpreter mode. |
| `-C enable-cancellation` | n | Applies only to `explore`. Execution retains required checks. |

### Reading a diagnostic

Invalid options and conflicting settings exit with 2. For example,
`wasmoon run -W gc=y,reference-types=n app.wasm` reports the entire chain.

```text
Error: conflicting WebAssembly features
  gc=y requires function-references=y
  function-references=y requires reference-types=y
  reference-types=n was explicitly specified
help: remove reference-types=n or disable gc
```

A valid policy can still reject a module. For example, a module declaring a
struct at type index zero fails with exit code 1 under `-W gc=n`, even if
the struct is unused. `run` identifies the main file or the named preload.

```text
Error: module 'app.wasm': requires disabled feature 'gc'
  --> type[0]: struct
help: enable it with -W gc=y and remove conflicting settings
```

For function bodies the location identifies the function and its enclosing
top-level instruction. Nested component errors include the path to the Core
module, such as `component[0] / core module[1]`. For HTTP middleware, the file
name identifies the failing input. Component commands retain their output and
guest status conventions. Use `settings` or `config show` to inspect the defaults.

### Migration

| Previous spelling | Canonical spelling | Transition |
| --- | --- | --- |
| `-W`, `--dwarf` | `-D debug-info` | Reserve `-W` for Wasm. Keep `--dwarf` as an alias. |
| `-D`, `--debug` | `-D logging` | Both now require a value. Migrate HTTP diagnostics too. |
| `--dump-on-trap` | `-D dump-on-trap` | Alias |
| `--formbt` | `-O formbt` | Keep as a documented shortcut |
| `--canonicalize-nans` | `-W nan-canonicalization` | Alias in existing commands |
| `--stack-switching`, `--no-bulk-memory` | `-W stack-switching`, `-W bulk-memory=n` | Aliases in `test` |
| `--no-component-implements` | `-W component-implements=n` | Alias in existing component commands |
| `--enable-cancellation` | `-C enable-cancellation` | Alias in `explore` |
| `-S common` | `-S inherit-stdin,inherit-stdout,inherit-stderr` | Preserve Wasmoon's historical expansion. `common=false` has no effect. |

The old standalone forms of `-W`, `-D` and `--debug` no longer work.
The WASI parser now rejects unknown keys and invalid values. In particular,
`n` disables inheritance. Previously any value other than the literal `false`
could enable it. The [P1 runner](../scripts/run_wasmtime_p1.mbtx) uses Wasmoon's
`-S common` shorthand for inheriting standard streams.

## Core feature policy

Each enabled proposal is subject to the capabilities of the selected backend.
Disabling a proposal rejects its use even in unused declarations and unreachable
instructions. The policy operates on decoded modules. Equivalent encodings that
decode to the same Core constructs share the same policy.

The last column lists settings that turn off automatically when the row is
disabled. Explicitly requesting one of those settings instead causes a
conflict. A dash means there is no configuration-level dependency.

| Core proposal | Default | Enables | Requires | Disabling also turns off |
| --- | --- | --- | --- | --- |
| `reference-types` | y | Reference values and table operations | — | `function-references`, `gc` |
| `function-references` | y | Typed function references and calls | `reference-types` | `gc` |
| `gc` | y | Structs, arrays, subtyping, recursive groups, casts and i31 | `function-references`, plus `gc-support` in Core run | — |
| `simd` | y | v128 types and operations | — | `relaxed-simd` |
| `relaxed-simd` | y | Relaxed vector operations | `simd` | — |
| `bulk-memory` | y | Bulk operations and passive segments | — | — |
| `multi-memory` | y | Multiple linear memories | — | — |
| `memory64` | y | 64-bit tables and memories | — | — |
| `custom-page-sizes` | y | Nonstandard memory page sizes | — | — |
| `threads` | y | Atomic instructions | — | — |
| `shared-memory` | y | Shared memory declarations | — | — |
| `exceptions` | y | Tags, handlers and exception references | — | — |
| `tail-call` | y | Tail calls | — | — |
| `multi-value` | y | Multiple results and block parameters | — | — |
| `extended-const` | y | Extended initializers | — | — |
| `mutable-globals` | y | Mutable global imports and exports | — | — |
| `sign-extension` | y | Scalar sign extension | — | — |
| `saturating-float-to-int` | y | Saturating conversions | — | — |
| `stack-switching` | n | Continuations and handlers | — | — |

`all-proposals` covers those 19 rows, including stack switching. It does
not enforce every original MVP binary encoding rule. MVP funcref tables
and indirect calls remain available with `reference-types=n`.

| Additional `-W` key | Default | Effect outside `all-proposals` |
| --- | --- | --- |
| `gc-support` | y | Core `run` only. Disabling it also disables implicit `gc`. Enabling it permits heap use without forcing allocation. |
| `nan-canonicalization` | n | Controls arithmetic NaNs in `run`, `test` and `explore`. |
| `component-implements` | y | Checks component implements declarations in component commands. |

### Instructions with multiple requirements

Some settings can be selected independently even though a particular module
uses both. The validator checks these cases when it encounters the input.

| Module construct | Required proposals |
| --- | --- |
| `return_call_ref` | `tail-call` and `function-references` |
| `resume_throw` | `stack-switching` and `exceptions` |
| An atomic operation on a declared shared memory | `threads` for the instruction and `shared-memory` for the declaration |

Neither memory setting grants a host thread API.

With `-W gc=n`, a function signature can refer to an earlier function type
when function references are enabled. A signature that refers to itself
requires GC, even in a group of one.

`-W all-proposals=n,stack-switching=y` allows a continuation to name a
function signature without enabling typed function references. Stack switching
and GC can be enabled together. The engine rejects instructions that operate
on structs or arrays with continuation reference fields. An unused declaration
alone does not trigger this restriction.

## Embedding

Pass a `WasmFeatures` value to the [Core validator](../modules/wasm_core/validator)
or [standalone JIT](../modules/wasmoon_jit/validated_jit_input.mbt).
The following excerpt assumes `bytes`, a Store and imports supplied by the
host, and a function that can raise errors.

```moonbit
let features = @validator.WasmFeatures::resolve(gc=false, simd=false)
let input = @wasmoon_jit.ValidatedJITInput::parse(bytes, features~)
let validated = input.validated_module()
let instance = @executor.instantiate_validated_module_with_imports(
  store, validated, imports,
)
```

The CLI and embedders share `WasmFeatures::resolve`. An omitted named
argument inherits its value. Passing `true` or `false` is explicit.
For example, `WasmFeatures::resolve(all_proposals=false, gc=true)` enables
the same three proposals as `-W all-proposals=n,gc=y`. Passing
`gc=true, reference_types=false` raises `FeatureConflict` with the path
`["gc", "function-references", "reference-types"]`. The CLI presents that
path as a usage error. Embedders handle the error before validation.
`WasmFeatures()` retains the ordinary defaults and the legacy
`bulk_memory` and `stack_switching` arguments. Heap permission, host grants
and debug flags belong to the caller and are separate from Core validation.

For parsed input, use `@validator.ValidatedModule::new(module_, features~)`.
The validated snapshot retains its policy. A supplied `features` argument
takes precedence over legacy bulk-memory and stack-switching arguments.
For components, pass `features~` to `ComponentValidationConfig` or
`ComponentRuntime`. A new Core Linker has no built-in WASI bindings.
Use `@wasi.register_wasi` explicitly when embedding.

## Core host and heap lifetime

The CLI checks all `--preload NAME=PATH` arguments before opening files.
Before running any initializer, it validates every preload and the main module
and checks the engine's continuation storage restriction. A failure at either
stage prevents earlier preload start functions from running.
Valid preloads instantiate in argument order. A Preview 1 `proc_exit` in a
preload start function ends the command with the requested exit code.

- With `cli=y`, one Preview 1 context serves the entire invocation when any
  input imports `wasi_snapshot_preview1`. Directories and host environment
  inheritance require explicit grants. Explicit environment values win.
- With `cli=n`, the CLI skips registration, preopens and exclusive stdin
  acquisition. A user-supplied preload can still satisfy an ordinary import.
  Core start functions and exported `_start` remain available.
- Disabled stdin reads EOF. Disabled guest stdout or stderr discards output.
  CLI diagnostics use their own streams. Only the test harness automatically
  registers `spectest`.
- `gc=n` rejects the GC proposal. `gc-support=n` requires GC to be off and
  conflicts with explicit `gc=y`. The CLI allows independent reference metadata
  for typed calls. Host-language memory management is unaffected.
- The standalone JIT reserves one native object heap before initialization if
  any validated input declares a struct or array type, even an unused one.
  This conservative rule relies on the closed set of inputs and the built-in
  host supplying no managed objects. Embedders providing their own objects
  must choose a suitable Store before instantiation.

## Cache behavior

Use only a [trusted native cache](../modules/wasmoon_jit/README.mbt.md#persisted-artifacts).
Source validation precedes cache lookup. Compatible code can be shared across
validation policies once the module passes the selected policy. Imports bind
at runtime. NaN canonicalization, cancellation, target, memory limits, code
selection, profile and table specialization keep their existing roles in
[artifact identity](../modules/wasmoon_compiler/module_compiler.mbt). DWARF is
registered on loaded code. Trap dumps, compiler metrics and
[`run --explore-output FILE`](cli.md#capturing-a-run) bypass the cache.
See [command metrics](compile-metrics.md) for host and native heap evidence.
