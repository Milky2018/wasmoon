# Wasmoon feature and runtime controls

Wasmoon configures Core validation independently of host imports and native
heap allocation. For example, enabling the GC proposal permits GC instructions.
A numeric program still runs without allocating a native object heap.
See also the [CLI guide](cli.md).

## Command line

Use the [Wasmtime option groups](https://docs.wasmtime.dev/cli-options.html)
for equivalent settings. This is a subset with Wasmoon-specific keys.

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
`run` and `explore` use O2. Core WAST uses O0. Execution paths retain their
required cancellation checks.

### Which commands accept which settings?

| Command | Accepted settings |
| --- | --- |
| `run` | All Core `-W` settings, all `-S` and `-D` keys, `-O formbt`, `--no-jit` |
| `test` | Core proposals, NaN canonicalization, `-O formbt`, `--no-jit`. Keep the WAST host fixtures and `--wasmtime-validation` separate. |
| `explore` | Core proposals, NaN canonicalization, `-D logging`, `-O formbt`, `-C enable-cancellation`. Compile without linking, executing, or reading the cache. |
| `wasmoon-tools validate`, Core `wat2wasm` | Core proposals only. Reject Core flags for component text conversion until that path validates nested modules. |
| `component --validate`, `--run`, `--invoke`, `component-test`, `serve` | Core proposals for nested modules and `-W component-implements` where enforced. Keep `-O formbt` for execution and existing `--no-jit` scopes. Apply the same Core policy to middleware. |
| `component --run --http` | Additionally accept `-D logging` for HTTP diagnostics. Preserve `--http`, `--network`, and Preview 2/3 host selection. |
| Parse-only commands, `disasm`, `wasm2wat`, WIT and JSON conversion | No execution or validation switches. Preserve the ability to inspect unsupported input. |

The `gc-support` setting applies to `run`. WAST and component Stores can grow
as the script or host adds modules. They keep their existing heap provisioning.

### Parsing and diagnostics

- Repeat groups or separate keys with commas. A bare key means `y`.
  Accepted values are `y`, `n`, `true` and `false`. After `--`, the guest
  receives the remaining arguments unchanged, including `-W` and `-D`.
- Resolution starts with defaults, applies `all-proposals`, then applies
  explicit keys independent of order. Equal duplicates coalesce. Conflicting
  values for a key, including aliases, fail. A disabled prerequisite turns
  off implicit dependents. Enabling a dependent explicitly enables implicit
  prerequisites, including after `all-proposals=n`.
- Invalid options and conflicting dependencies produce a diagnostic and
  exit code 2. A module using a disabled proposal fails validation. Component
  commands retain their existing output and guest status conventions.
- Use `wasmoon run -W help`, `wasmoon run -S help` and similar commands to see
  the applicable keys and defaults. `settings` and `config show` include the
  defaults for `run`.
- `debug-info` and `dump-on-trap` require the JIT. `formbt` has no effect
  in interpreter mode.

| Example | Expected outcome |
| --- | --- |
| `-W all-proposals=n,gc=y` | Enable GC, function references and reference types. All other Core proposal switches stay off. |
| `-W simd=n,relaxed-simd=y` | Exit 2. Relaxed SIMD requires SIMD. |
| `-S cli=n --dir .` | Exit 2. A directory grant requires the built-in host. |
| `-W gc=n` with a valid, unused struct declaration | Validation fails before linking. |
| `-S cli=n` with an unresolved P1 import | Linking fails, even with a cache entry. |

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

| Core proposal keys | Default | Coverage |
| --- | --- | --- |
| `gc` | on | Struct, array, subtyping, recursive groups, GC heap types, casts, i31, conversions and constant expressions |
| `function-references`, `reference-types` | on | Typed function references and calls, reference values, tables, elements and instructions. Preserve MVP funcref tables and indirect calls. |
| `bulk-memory` | on | Reuse existing instruction and segment rules, including passive data and elements |
| `simd`, `relaxed-simd` | on | v128 types and operations, relaxed opcodes separately |
| `multi-memory`, `memory64`, `custom-page-sizes` | on | Imported and defined memories, indices, 64-bit tables and memories, page size |
| `threads`, `shared-memory` | on | Atomic instructions and shared memory declarations respectively. Neither grants a thread host import. |
| `exceptions`, `tail-call`, `multi-value` | on | Tags, handlers and exception references, return calls, multi-result signatures and block parameters |
| `extended-const`, `mutable-globals`, `sign-extension`, `saturating-float-to-int` | on | Extended initializers, mutable global imports and exports, scalar sign extension and non-trapping conversions |
| `stack-switching` | off | Continuation types, references, instructions and handlers |

`all-proposals` changes the Core rows above, including stack switching. It
does not change host grants, engine choice, NaN handling, heap permission,
component options or debug settings. The group controls the listed proposals.
It does not enforce every binary encoding rule of the original Wasm MVP.

Relaxed SIMD requires SIMD. GC requires function references, which require
reference types. A `return_call_ref` instruction needs both tail calls and
function references. Bulk memory remains independently configurable.
`component-implements` defaults on and belongs to component validation.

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

For parsed input, use `@validator.ValidatedModule::new(module_, features~)`.
The validated snapshot retains its policy. A supplied `features` argument
takes precedence over legacy bulk-memory and stack-switching arguments.
For components, pass `features~` to `ComponentValidationConfig` or
`ComponentRuntime`. A new Core Linker has no built-in WASI bindings.
Use `@wasi.register_wasi` explicitly when embedding.

## Core host and heap lifetime

The CLI validates preloads and main before running any initializer. If a
later input is invalid, earlier preload start functions no longer run.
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

Source validation precedes cache lookup. Compatible code can be shared across
validation policies once the module passes the selected policy. Imports bind
at runtime. NaN canonicalization, cancellation, target, memory limits, code
selection, profile and table specialization keep their existing roles in
[artifact identity](../modules/wasmoon_jit/module_compiler.mbt). DWARF is
registered on loaded code. Trap dumps and compiler metrics bypass the cache.
See [command metrics](compile-metrics.md) for host and native heap evidence.
