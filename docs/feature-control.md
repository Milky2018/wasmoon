# Wasmoon feature and runtime controls

Implementation plan against `1a9792bd`. The examples below describe the intended CLI.
See the [current CLI guide](cli.md) for shipped behavior.

## Decisions

1. Keep ordinary Core programs working without extra flags, including WASIp1
   commands and MoonBit programs compiled for Wasm GC. Give embedders explicit
   control over validation and imports. Keep a newly created Linker empty.
2. Separate what a program may use, what the host provides, and what the
   runtime must allocate. A numeric module with no imports should get no WASI
   context, registered test module, or native GC heap, including on a cache hit.
3. Validate once per immutable input under one policy. Use the result for
   instantiation, compilation, and cache admission. Apply the same restrictions
   to preloads and nested Core modules.
4. Keep the current engine defaults and command-specific optimization levels.
   Provide controls only where the implementation can enforce them. No new
   proposals, config file reader, environment overrides, or compilation modes
   are required.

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

Keep `--no-jit` as the engine selector. Keep file names, `--invoke`, `--arg`,
`--preload`, `--dir`, `--dir-ro`, `--env`, output formats, inspection filters,
network grants, and test harness options as command arguments. Keep O2 for
`run` and `explore`, O0 for Core WAST, and existing component settings.
Do not expose a way to disable required cancellation checks in execution paths.

### Which commands accept which settings?

| Command | Accepted settings at completion |
| --- | --- |
| `run` | All Core `-W` settings, all `-S` and `-D` keys, `-O formbt`, `--no-jit` |
| `test` | Core proposals, NaN canonicalization, `-O formbt`, `--no-jit`. Keep the WAST host fixtures and `--wasmtime-validation` separate. |
| `explore` | Core proposals, NaN canonicalization, `-D logging`, `-O formbt`, `-C enable-cancellation`. Compile without linking, executing, or reading the cache. |
| `wasmoon-tools validate`, Core `wat2wasm` | Core proposals only. Reject Core flags for component text conversion until that path validates nested modules. |
| `component --validate`, `--run`, `--invoke`, `component-test`, `serve` | Core proposals for nested modules and `-W component-implements` where enforced. Keep `-O formbt` for execution and existing `--no-jit` scopes. Apply the same Core policy to middleware. |
| `component --run --http` | Additionally accept `-D logging` for HTTP diagnostics. Preserve `--http`, `--network`, and Preview 2/3 host selection. |
| Parse-only commands, `disasm`, `wasm2wat`, WIT and JSON conversion | No execution or validation switches. Preserve the ability to inspect unsupported input. |

Expose a key only after all paths for that command honor it. In particular,
`gc-support` starts on `run` only. WAST scripts and component instances can
extend a live Store and need separate lifetime tests before gaining this switch.

### Parsing and diagnostics

- Accept repeated groups and comma-separated keys. A bare key means `y`.
  Accept exactly `y`, `n`, `true`, `false`. Split only grouped arguments.
  Keep commas and equals signs in guest arguments, environment values and paths.
  Preserve recognized options before or after the file. Everything after `--`
  goes to the guest unchanged, including `-W` and `-D`.
- Resolve defaults, then `all-proposals`, then explicit keys, independent of
  order. Equal duplicates coalesce. Conflicting values for one key, including
  aliases, fail. A disabled prerequisite turns off implicit dependents.
  Explicitly enabling a dependent enables implicit prerequisites, including
  after `all-proposals=n`. Explicit contradictions fail in either order.
- Reject missing values, empty entries, unknown keys, invalid booleans and
  command-level conflicts before file I/O, stdin acquisition or event loop
  setup. Check input-dependent constraints as soon as the format is known.
  Use stderr and exit 2 for CLI errors. Keep module, linking, trap, guest exit,
  and component JSON/status conventions. A policy rejection is a validation
  error with the feature, input name and available instruction context.
- `-W help`, `-S help` and peers print applicable keys, defaults, dependencies
  and aliases to stdout and exit 0 without a file. Handle these before required
  positional checks, respecting `--`. Render `settings` and `config show` from
  the same defaults, with command-specific differences. Remove stale claims
  about O1 and a fixed AArch64 target. Keep file persistence out of scope.
- Reject enabled `debug-info` or `dump-on-trap` with `--no-jit`. Preserve the
  documented inert `formbt` profile in interpreter mode. Never switch engines
  to satisfy an unsupported feature.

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

The three ambiguous spellings `-W`, `-D` and `--debug` are a breaking change.
Do not guess whether the following token is a file. Show a migration hint on
missing or unrecognized values. Update the README, LLDB recipe, CLI guide,
trap guide, HTTP examples, release notes and in-tree callers in the same release.
Keep unambiguous aliases without unsolicited stderr output. Test both forms in
[CLI behavior tests](../scripts/cli_behavior_test.mbtx). In particular,
[the P1 runner](../scripts/run_wasmtime_p1.mbtx) uses `-S common`.
Call out the stricter WASI parser in release notes. Today unknown keys warn
and values other than the literal `false` can enable inheritance. After the
change `n` disables inheritance and misspelled settings fail.

## Core feature policy

Start from the behavior accepted by the current validator. Enabled means that
the existing implementation is available, with its current limits. A switch
cannot add instructions to a backend. Keep new experimental proposals opt-in.
Ship each row only with positive and negative tests for both WAT and binaries.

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
component options or debug settings. Do not advertise strict MVP byte encoding
validation. Where decoding erases a distinction needed by a gate, preserve it
through validation or defer that key. For example, an ordinary function type
must remain valid with `gc=n` even when represented internally as a subtype.

Use a single dependency table in Core. Require `simd` for `relaxed-simd`,
`reference-types` for `function-references`, and `function-references` for
`gc`. Cover mixed instructions at the use site. For example, `return_call_ref`
requires both tail calls and function references. Keep the existing independent
bulk-memory test mode. Document additional dependencies only when a test
demonstrates the requirement. `component-implements` defaults on where it is
currently accepted and belongs to component validation.

## Implementation and ownership

| Owner | Interface and responsibility |
| --- | --- |
| [CLI options](../modules/wasmoon/cmd/wasmoon/commands/options) | Share parsing and help between both executables. Resolve sparse overrides once into typed command options. Keep source spelling only for diagnostics. |
| [Core validator](../modules/wasm_core/validator) | Own `WasmFeatures` and feature dependencies. Check declarations, expressions and bodies during existing validation. Record used features and relevant type/import facts on the immutable `ValidatedModule`. |
| [Executor](../modules/wasmoon/executor/instantiate.mbt) | Consume validated input with imports. Preserve admission, rollback, start execution, async behavior and registration order. |
| [Runtime](../modules/wasmoon/runtime/store.mbt) and [WASI](../modules/wasmoon/wasi) | Own Store representation, lifetime and host bindings. The CLI chooses a host and explicit grants. Keep the portable interpreter independent of native libraries. |
| [JIT](../modules/wasmoon_jit/validated_jit_input.mbt) | Derive native requirements from validated facts. Feed the same compilation settings into compilation, exploration and manifest construction. |
| [Component validator](../modules/wasm_component/validator/validate.mbt) and [WAST](../modules/wasmoon/wast) | Forward Core policy into each nested validation, including script assertions. Retain their own world, naming, test and host rules. |

Use one typed value per owner. Keep CLI parsing, WASI and native types out of
`wasm_core`. Keep the eight-module dependency graph intact. The CLI can combine
these values in `RunOptions` instead of extending the positional
[`run_wasm` argument list](../modules/wasmoon/cmd/wasmoon/commands/run.mbt).
Keep the existing public function as a thin adapter for current callers.

### Embedding and validation

Proposed MoonBit call shape for a host that excludes Wasm GC and supplies its
own imports, shown as design pseudocode.

```text
let features = @validator.WasmFeatures::default().with_gc(false)
let input = @wasmoon_jit.ValidatedJITInput::parse(bytes, features~)
let validated = input.validated_module()
let instance = @executor.instantiate_validated_module_with_imports(
  store, validated, imports,
)
```

- Provide a feature-aware `ValidatedModule` constructor for parsed input and
  matching validator entry points with and without instruction context. Reuse
  them in `ValidatedJITInput::parse`, `compile_module`, `compile_module_to_jit`
  and the tools. Keep old labeled arguments and defaults in compatibility
  adapters. Avoid two competing sources of policy on the same call.
- Add the started counterpart of the existing validated, unstarted import
  path. Use it for main and preload instances. Today raw executor validation
  sets `stack_switching=true`. Preserve the legacy raw interface for existing
  callers, and keep it out of configured execution. Never pair a validated
  snapshot with an independently mutable module for execution.
- If [alias rewriting](../modules/wasmoon/cmd/wasmoon/commands/native_module.mbt)
  changes the module, validate that result under the original policy and bind
  its identity to the rewritten code. For a stricter consuming policy, check
  the full recorded requirements or revalidate before use.
- Check all code, even unreachable bodies and unused types. Preserve malformed
  versus invalid versus unsupported distinctions in WAST. A configured feature
  rejection can satisfy `assert_invalid`. A missing implementation cannot.
  Apply policy to text, quoted and binary script modules and component JSON
  replay. Reject unsupported backend combinations before entering guest code.

### Host preparation

For Core `run`, parse and validate preloads and main before initializing any
guest. Aggregate their imports and runtime requirements. Then prepare a shared
Store, bind the host, instantiate preloads in argument order, and instantiate
main. Release each temporary input when consumed. This deliberately changes
error ordering and suppresses preload start side effects if a later input is
invalid. Measure peak memory for large preload sets.

- With `cli=y`, construct one P1 context and register its imports only if any
  module requests `wasi_snapshot_preview1`. Keep argument passing, explicit
  environment precedence, preopen rights and guest exit behavior. Validate
  grant syntax even when no module uses the host.
- With `cli=n`, skip built-in P1 registration, environment inheritance,
  preopens and exclusive stdin acquisition. Reject explicit P1 grants or
  enabled inheritance settings. Leave ordinary import resolution intact,
  including explicit preload definitions. An unsatisfied import names its
  module and field. Continue to support Core start and exported `_start`.
- Acquire stdin only for an active inheriting host and release it on all
  paths. Disabled stdin reads EOF. Disabled stdout or stderr discards guest
  bytes without writing host descriptors. Set explicit sinks because the
  [builder](../modules/wasmoon/wasi/context.mbt) defaults to native output.
  Test writes, descriptor queries and polling. Leave CLI diagnostics untouched.
- Remove automatic `spectest` registration from `run`. Keep it in WAST alongside
  its existing test hosts. Preserve component command and HTTP host grants.

### GC and Store lifetime

`gc=n` rejects the Wasm GC proposal. It still permits independent features that
use runtime type metadata. `gc-support=n` additionally forbids creating a native
GC heap and allocating managed Wasm objects for this invocation. It implies
`gc=n` and conflicts with explicit `gc=y`. Keep ordinary interpreter Store
bookkeeping. This Wasmoon-specific guarantee excludes host-language memory
management and permits standalone type metadata.

Derive separate needs for managed objects and native reference metadata.
Check globals, tables, segments, imports and signatures as well as code.
Cover typed funcrefs, exceptions, continuations, host roots and cross-module
calls. Split metadata installation from heap binding in
[global setup](../modules/wasmoon/jit/execution/support.mbt),
[call setup](../modules/wasmoon/jit/execution/call.mbt) and the direct CLI path.
Preserve tracing, type identity, resource budgets and teardown on every exit.
Publish `gc-support=n` only after these paths can enforce it. Report a specific
incompatible requirement before execution if a backend still needs a heap.

Choose the Store representation before constant evaluation or any start
function. Allocate one native heap when a JIT execution group needs it.
`Store::enable_c_heap` rejects conversion with live managed objects.
Do not try to convert on first allocation. Preserve explicit
`Store::with_c_heap` for embedders. Keep current heap provisioning in open-ended
WAST and component Stores until their future module requirements are known.

### Compilation and cache

Validate source and enforce host and heap policy on every invocation, including
warm loads. Derive [manifest inputs](../modules/wasmoon_jit/module_compiler.mbt)
and compiler inputs from the same settings. Enforce the following rules.

| Setting | Cache behavior |
| --- | --- |
| Validation-only switches | Share code when the input passes both policies and generated code is identical. A previous hit cannot authorize a rejected module. |
| P1, stdio, paths, env, logging | Bind at runtime. Keep host data out of keys. Compute closed-table eligibility from the actual binding assumptions, including preloads. |
| NaN mode, cancellation, profile, target, compile mask, memory maximum, rewritten code, table specialization | Preserve existing identity and compatibility checks. Apply NaN mode to the Store, main JIT, preload JIT and manifest together. |
| DWARF and trap dumps | Register DWARF on loaded code for both hits and misses. Preserve cache bypass for trap dumps and compiler metrics. Test logging independently. |

Keep v13 while admission uses validated source and the serialized layout is
unchanged. Reject restricted execution of opaque artifacts lacking sufficient
evidence. If code generation or heap ABI changes, update the codegen revision
or ABI as appropriate. A serialized schema change requires a format bump and
compatibility tests.

## Delivery and acceptance

Deliver the design, implementation, tests and migration guide in **one pull
request** from a single branch targeting `main`. Use the six groups below as
the suggested commit order. Include each change's focused tests and generated
interfaces in the same commit. Keep intermediate commits buildable and expose
only keys that already have working consumers.

| Commit group | Deliverable | Focused checks |
| --- | --- | --- |
| 1 | Group parser, debug migration, optimization and exploration aliases, help, corrected defaults | CLI snapshots cover short and long forms, repeated keys, collisions, omitted file for help, old aliases, HTTP logging, invalid input and guest passthrough. DWARF works with a warm cache. |
| 2 | Typed validation policy and validated execution paths | Port bulk memory and stack switching first. Verify main, preloads, rewritten modules, tools, standalone JIT, WAST assertions and portable interpreter against the same fixtures. Preserve legacy library calls. |
| 3 | Core host selection and preload planning | Pure `run` creates zero P1 bindings and no spectest. P1 imported only by a preload still works. Test disabled imports, explicit providers, start exits, stdin, both output streams, environment precedence, read-only preopens and invalid later inputs. |
| 4 | Proposal gates in families and NaN propagation | Start with GC and references, then SIMD, memory, control flow and scalar extensions. For each gate test enabled, disabled, declaration-only, nested, unused and cached cases where applicable. Expose `all-proposals` after the complete set is covered. |
| 5 | Native heap planning and `gc-support` | Assert zero native heap creations for numeric, linear-memory and P1-only fixtures, one per shared Store for GC fixtures. Test mixed preloads in both orders, initializers, typed tables, exceptions, host reentry, traps, cancellation and cleanup. |
| 6 | Nested component enforcement and release audit | Test components, middleware, WAST and JSON, both engines where supported, with a disabled feature used only by a nested module. Verify unchanged Preview 2/3 permissions, error formats, and exit codes. |

Include cache and help tests with each applicable group. Include a warm-cache
sequence that first accepts a GC module, then rejects the same bytes under
`gc=n`. Verify a numeric module reuses compatible code across both policies.
Verify a warm P1 module cannot regain host imports with `cli=n`.

Run the repository checks and applicable suites on the combined branch.
Record the results, performance measurements and breaking CLI changes in the
PR description. Merge the complete change once review and CI pass.

```sh
moon info
moon fmt
moon check --warn-list +73 --deny-warn
moon test
moonx scripts/audit_module_boundaries.mbtx
./install.sh
moonx scripts/cli_behavior_test.mbtx
moonx scripts/run_all_wast.mbtx --rec
moonx scripts/run_wasmtime_misc.mbtx --mode both
moonx scripts/run_wasmtime_p1.mbtx --mode both
```

Check generated interfaces and the portable target when touching shared code.
Compare baseline and proposed binaries on the same host with isolated cold
and warm caches. Measure end-to-end startup, peak RSS, heap creation count
and registration count for numeric, MoonBit linear-memory, P1, GC and mixed
preload modules. Record median and p95 over 30 serial launches per case.
Use [run metrics](../modules/wasmoon/cmd/wasmoon/commands/run_metrics.mbt)
for attribution, preserving or explicitly versioning phase changes when
moving preload work. Keep experiments outside the repository. Treat allocation
counts as correctness checks and report measured timing separately.
