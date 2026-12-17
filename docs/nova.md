# Nova

Nova is Wasmoon's experimental single-pass baseline compiler for AArch64 and x64.
Use `wasmoon run --engine nova` for Nova alone or `--engine tiered` to
promote hot functions to the optimizing JIT.

Before running the start function, Tiered probes the JIT cache independently
for each binary preload and for a binary main module with an entry export.
A hit runs cached JIT code, including any local start function. An imported
start uses the exporter's bound entry regardless of the importer's cache hit.
On a miss, for a text module or for a start-only main module, Tiered uses
Nova with an initial budget of 32,000,000 per function.
Tiered leaves the cache cold on a miss. Use `--engine jit` to populate it.
`--engine nova` always skips the cache.

The [emitter](../modules/wasmoon_compiler/nova/emit.mbt) supports scalar
integers, floating-point arithmetic including min/max, structured control flow, globals,
direct and indirect calls, tail calls and unshared memory32 at index zero.
Floating-point conversions and rounding, SIMD, reference values, GC, exceptions,
threads, memory64 and stack switching remain outside this subset. Unsupported
operations in reachable code fail compilation with the function index and
instruction ordinal. Dead code emits no instructions but counts toward source
positions, including nested `try_table` bodies.

## Native execution

Both tiers compile the same validated Wasm body. Each instance tracks its
own function entries and heat counters. Compilation is synchronous.

For [Store-bound execution](core-embedding.md#native-core-instantiation),
use `instantiate_nova`. Standalone `JITModule::load_nova` installs the resolver
automatically. Set a host callback only for host imports. Synchronous and
resumable calls preserve compilation diagnostics and `JITResourceLimit(CodeBytes)`.

| When | Action |
| --- | --- |
| Before start | Install the entry table inside the [instantiation transaction](../modules/wasmoon/executor/instantiate.mbt). |
| First call | Resolve the function, compile only its body with Nova, publish Tier 0 code and enter it. |
| Baseline execution | Debit the function's budget on returns, tail calls and taken loop backedges. |
| First call after exhaustion | Compile through MilkIR and publish Tier 1 code. Active frames finish in their original tier. |

Nova estimates work from emitted machine code. A backedge costs the byte
distance from its loop header plus 20. A return or tail call costs the byte
offset in the body plus 1,020, including a 1,000-unit call allowance. The
compiler caps each debit at `max(1, initial_budget / 4)`. The counter stops at zero.

The first promotion builds the module's MilkIR translation and validation
contexts. Later promotions reuse them and compile only the selected body.

<!-- TODO(OSR): Define live-value and frame transfer at loop headers. -->

## Compiler interface

The [compiler root](../modules/wasmoon_compiler/nova.mbt) exposes the portable
MoonBit compiler through two operations.

```text
prepare(validated_module, target, instance_facts, policy) -> context
compile_function(context, absolute_function_index) -> FunctionCode | CompileError
```

`prepare` records the target, [internal ABI](../modules/wasmoon_compiler/native_call_abi.mbt),
[VMContext layout](../modules/wasmoon_compiler/native/layout/layout.mbt),
signatures, cancellation and NaN policy once per context.

`compile_function` rejects imports. Subtract the number of function imports
only for [local body lookup](../modules/wasm_core/validator/validated_module.mbt).
Calls, symbols and diagnostics use absolute indices.

## Code generation

Walk the decoded body once in source order. Emit directly into a private
buffer, bypassing MilkIR, Target VCode and global register allocation.

- [CacheState](../modules/wasmoon_compiler/nova/cache.mbt) tracks constants,
  registers and frame slots. Validated instructions supply operand widths.
  A write spills any live aliases of the old local. Integer arithmetic can
  update the left operand in place in one of three caller-saved registers.
- The [assembler](../modules/wasmoon_compiler/nova/assembler.mbt) handles immediates, fixed registers, labels and fixups
  through the [AArch64](../modules/aarch64_target/README.mbt.md) and
  [x64](../modules/x64_target/README.mbt.md) encoders. Patch the prologue
  and forward branches once frame size and label positions are known.

### Control flow

Track stack height, arities, labels and destination slots on a control stack.
Choose fixed frame slots at joins and establish loop headers before emitting
their bodies. Backedges pass loop parameters. Block exits pass results.

Resolve branch depth at compile time. At a branch, operands already have
canonical slots. Branch arguments move only towards lower slots, so copying
in increasing order preserves live inputs. A false `br_if` skips these moves.

### Runtime contracts

- Both tiers use the [Wasm calling convention](jit-abi.md).
  Preserve live caller-saved values, pass the callee's VMContext and move
  arguments in parallel. On x64, save R12 before using it as the hidden
  result pointer for a nested call. Host calls use the existing bridges.
- Check frame limits, preserve integer wrapping, shift masks and
  division traps, and record guest source locations. For memory32, zero-extend
  addresses and check offset plus access width before touching memory.
  Reload memory state after calls that can grow it.
- Cancellation polling is off by default. With `enable_cancellation=true`,
  both tiers poll at function entries and loop headers independently of heat.
  Reference support requires stack maps for collecting calls and saved
  resolver arguments, plus reloading relocated values on return.

## Linking and lifetime

`wasmoon/jit/execution` binds one stable entry to each function and owning
instance. Imports keep the exporter's binding. Track allocation lifetime
because rollback can reuse Store addresses.

Exports, imports and function references keep their instance-bound
[entry stubs](../modules/wasmoon_compiler/nova/entry.mbt). The shared
dispatcher restores the instance and checks the target and budget.
The installer resolves the stubs' symbolic addresses. Both tiers load
the budget and target arrays through VMContext, which retains their storage.

Local calls and tail calls use a separate target array. Each slot starts
at the stable entry and switches to the final body on promotion, or on
first publication in baseline-only mode. Callers compiled before that
switch load the slot inline. Later callers link directly to the body,
as do recursive calls inside a final body. Published code stays immutable.

1. The resolver preserves arguments, return area and VMContext. Allow one
   compilation in flight per function.
2. Package [FunctionCode](../modules/wasmoon_compiler/artifact/pkg.generated.mbti)
   with symbolic relocations in a transient image. `wasmoon_jit` must
   [verify](../modules/wasmoon_jit/artifact/loader/loader.mbt) and
   [install](../modules/wasmoon_jit/artifact/installer/install.mbt) the image,
   charge the [code budget](resource-budgets.md) and register traps, roots
   and unwind data.
3. Switch the target before entering guest code so recursive calls see a
   complete entry. Retain published bodies and metadata until all active
   and suspended invocations have finished.

If compilation or installation fails, release staged resources, restore
the previous entry and report the error to the caller. The Store tracks
errors by invocation across module boundaries, including code quota failures.

## Validation and rollout

Use `compare_jit_interp(..., nova=true)` for baseline parity. Rollout gates
include the following tests.

1. Test i32/i64 arithmetic, branches, loops, memory32,
   recursion and all four caller/callee tier combinations on both targets.
   Compare values, traps and mutations.
2. Call a leaf export twice in a module with 2,000 unused functions.
   Expect one compilation. Test start, preloads, failed
   installation and address reuse after rollback.
3. Run the full Core WAST suite through Nova. Stress
   register pressure, move cycles, stack arguments, tail calls, GC,
   exceptions, cancellation and suspension.
4. Force a tier change. Verify that existing direct callers
   and table entries reach the new body without recompiling callers or
   changing function identity.

### Performance targets

| Metric | Initial goal | Measurement |
| --- | --- | --- |
| Compilation throughput | 10× the optimizing JIT | Compile identical function sets. |
| Execution throughput | 30–70% of the optimizing JIT | Measure repeated calls and long loops separately. |
| Time to first result | Close to the interpreter | Compare tiny and sparse modules with cold caches. |

Report medians and variability per architecture from serial release runs.
Separate [compiler time](compile-metrics.md), verification, installation and
first execution. Record body counts, code bytes, stub and page overhead,
and peak frame size. Use these results to tune promotion and batching.

Keep `--engine jit` as the default until correctness and startup
results have been reviewed on both targets.
Wasm hosts retain the [portable interpreter](portable-interpreter.md).
Component execution stays unchanged.
