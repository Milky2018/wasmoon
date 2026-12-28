# Nova

Nova is Wasmoon's experimental single-pass baseline compiler for AArch64 and x64.
Native Core `wasmoon run` defaults to `--engine tiered`, which promotes hot
functions to the optimizing JIT. Use `--engine nova` for Nova alone.
`--formbt` tunes Tier 1 promotions in `--engine tiered` as well as
`--engine eager` (on `run` and `test`), using separate `.cwasm` and
`.cwasm.tiered` cache identities; baseline-only `--engine nova` rejects it.

Before running the start function, Tiered probes the JIT cache independently
for each binary preload and for a binary main module with an entry export.
A hit runs cached JIT code, including any local start function. An imported
start uses the exporter's bound entry regardless of the importer's cache hit.
On a miss, for a text module or for a start-only main module, Tiered uses
Nova with an initial budget of 32,000,000 per function.
`--engine eager` compiles and binds each preload and the main module before
running its start function. It populates the complete module cache.
`--engine nova` always skips the cache.

After a complete image miss, Tiered checks one `.cwasm.tiered` file per
unchanged binary module (`try_load_skeleton_tiered_cache` using
`build_nova_promotion_lookup_manifest_from_declarations`) and verifies the image
before start. When the cached artifact carries a persisted `ModuleCacheSummary`
whose `required_wasm_features` satisfies the active `WasmFeatures` policy,
Tiered constructs `ValidatedModule::from_trusted_cache_skeleton` and seeds
`TieredCaches::seed` directly, validating declarations without eagerly scanning
Section-10 function bodies (any unpromoted body decoded later for baseline
compilation still enforces `ParseLimits` and `validate_function`). On the first
call to a cached MilkIR body, Tiered collects the cached bodies reachable through
direct call relocations, stopping at targets that already have final code
in this instance. If another instance promoted a callee while this one was
running its baseline, the batch includes the cached MilkIR callee. This keeps
the direct call from binding permanently to the baseline entry stub.
The installer assigns addresses to the whole batch in one code image before
linking calls. Direct calls within the image use those addresses, including
self-recursion and mutual recursion. This can install a callee on an untaken
branch. Unrelated cached bodies stay on demand.

Instances with the same cache path share the unlinked bodies within a command.
Each instance resolves symbols against its own targets. When a command adds
ordinary promotions, Tiered writes the combined set of old and new bodies
once per affected path at exit. Each replacement is atomic, but concurrent
processes can overwrite each other's additions.
Baseline code, experimental bypasses and private OSR entries stay in memory.
Use `-D logging` to see lookup and write times. The Nova counters include
all preloads and the main module, including runs that call WASI `proc_exit`.
The JIT cache report still describes complete images only.

The [emitter](../modules/wasmoon_compiler/nova/emit.mbt) matches every
decoded instruction. Only experimental stack switching (`cont.new`,
`cont.bind`, `suspend`, `resume`, `resume_throw`, `resume_throw_ref` and
`switch`) can bypass the baseline. On a reachable use, strict Nova reports
the function index and instruction ordinal. Tiered compiles that function
synchronously through MilkIR and publishes it as final. It counts these
entries separately from promotions. Other compilation and installation
errors propagate to the caller.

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
| First call with a cached promotion | Link and publish the batch, then enter the requested MilkIR body. |
| First call without a cached promotion | Compile only the requested body with Nova, publish Tier 0 code and enter it. |
| Baseline execution | Debit the function's budget on returns, tail calls and taken loop backedges. |
| Exhausted budget on an eligible backedge | If the function has already returned under a production budget (`>= 1024`), promote its ordinary Tier 1 entry and let the active loop finish under a one-window grace budget; otherwise (or if the grace budget also expires) transfer the current invocation to a private Tier 1 loop continuation. |
| First ordinary call after exhaustion | Reuse a promotion from another instance if available. Otherwise compile the complete function through MilkIR and publish its Tier 1 entry. |

Nova estimates work from emitted machine code. A backedge costs the byte
distance from its loop header plus 20. A return or tail call costs the byte
offset in the body plus 1,020, including a 1,000-unit call allowance. The
compiler caps each debit at `max(1, initial_budget / 4)`. The counter stops at zero.

`ValidatedModule::from_skeleton` tracks table mutations while validating
Section 10. By default it also collects local instruction effects and direct
call edges. The CLI sets `collect_function_effects=false` for `--engine nova`,
which never promotes functions. Tiered execution reuses the effect summary
at first promotion even if `snapshot()` has already materialized the bodies.
The first promotion builds the module's MilkIR contexts and indexes or
lazily probes bounded inline candidates (including wide
multiplication helpers and, under `--formbt`, void range-check,
conditional-store and allocation helpers). Promotion lazily translates
referenced direct, function-reference, and specialized private-table targets
transitively, along with bounded `call_ref` specialization candidates, caching
templates for later promotions while excluding allocating templates from OSR
continuations. Only the selected function gets a new native entry.

### On-stack replacement

Tiered can switch a running loop to MilkIR code without repeating earlier instructions.
Nova records the loop's preorder instruction ordinal and shares entry
signatures across loops with the same operand layout. Taken backedges move
operands and merge cached locals into the header's expected locations.
The [cold path](../modules/wasmoon_compiler/nova/osr.mbt) spills the header
registers and passes the ordinal to the resolver. Ordinal zero selects
ordinary entry resolution; a zero return value reloads the header's cached
locals and resumes the Nova loop after an in-place ordinary promotion.

The continuation receives current parameters, declared locals, the operand
stack below the loop arguments, and the loop arguments in that order. It
retains the original result signature. On the first transfer, the compiler
appends the argument moves to the optimized body and sets the private entry
offset to these moves. The resolver returns that address while the Nova frame
is still intact. A native tail call then replaces the frame and forwards the
caller's return address and result area. Cold loops pay no code space for
argument moves.

The frontend translates the original body to preserve branch targets and
source offsets. A private entry jumps directly to the selected loop header.
Live locals and stack values flow through the header and enclosing labels
as block arguments. This allows the continuation to branch back to an outer
loop and take a different arm on a later iteration. The compiler removes
blocks unreachable from the private entry, so the initial path to the loop
does not run again. Recursive calls use the ordinary function entry.

Each instance caches continuations by function index and loop ordinal.
They share the installation, code quota and lifetime of ordinary bodies.
They never enter the function table or the persistent cache. Single-call
loops that transfer through OSR and are later called again can pay for a
second MilkIR compilation, whereas repeatedly-called helpers promote their
ordinary Tier 1 entry directly when a loop backedge expires.
`nova_osr_count()` counts installed continuations separately from
`nova_counts()`.

Loops can be nested at any depth inside loops, blocks and either arm of an
`if`. Locals, stack values and loop arguments must be numeric or SIMD values
and fit Nova's outgoing call layout. Functions with `try_table` or GC allocation
instructions retain ordinary entry promotion. Nova checks these constraints
during emission and binds pending backedges after the last instruction, so a
later allocation also rules out earlier OSR exits. Allocation stack maps
currently have one owner per function index.

## Compiler interface

The [compiler root](../modules/wasmoon_compiler/nova.mbt) exposes the portable
MoonBit compiler through two operations.

```text
prepare(validated_module, target, instance_facts, policy) -> context
compile_function(context, absolute_function_index) -> FunctionCode | CompileError
```

`prepare` records the target, [internal ABI](../modules/wasmoon_compiler/native_call_abi.mbt),
[VMContext layout](../modules/wasmoon_compiler/native/layout/layout.mbt),
type-deduplicated signatures, cancellation, NaN and `formbt` policy, and
optional instance specialization facts (`actual_memory_max`,
`force_subtype_indirect_check`, and `closed_table`) once per context. When
backed by `ValidatedModule::from_skeleton`, `prepare` avoids decoding Section-10
ASTs or `"name"` custom sections upfront; baseline compilations release
transient ASTs immediately after emission. Whenever `formbt` or specialization
options depart from the conservative open-Store defaults, `prepare` hashes
semantic feature bytes into `promotion_manifest` so `.cwasm.tiered` files cannot
mix specialized and unspecialized bodies across incompatible instances.
`NovaCompiler::cached_module_summary` exposes the validated module's
`ModuleCacheSummary` so `TieredCache::flush` persists required Wasm feature bits
and compilation-unit accounting alongside `.cwasm.tiered` promotions.

The compiler computes the source binary's SHA-256 digest on demand when
opening the promotion cache or exporting an artifact. In-memory binding
and promotion share the runtime manifest and skip that digest.
`CompiledNovaBody::to_artifact` requires the compiler that produced the body
so the exported code and its module identity stay together.

`compile_function` rejects imports. Subtract the number of function imports
only for [local body lookup](../modules/wasm_core/validator/validated_module.mbt).
Calls, symbols and diagnostics use absolute indices.

## Code generation

Walk the decoded body once in source order. Emit directly into a private
buffer, bypassing MilkIR, Target VCode and global register allocation.

- [CacheState](../modules/wasmoon_compiler/nova/cache.mbt) tracks constants,
  registers and frame slots. Validated instructions supply operand widths.
  A write spills live aliases of the old local. A scalar `local.tee` can
  store a register into a frame slot and keep the register as its result.
  Integer operands use seven registers on AArch64 and three on x64.
  AArch64 arithmetic can read cached locals directly into a separate result.
  Constant shifts and rotates use masked immediate counts.
  Bitwise operations use immediate masks when the target can encode them.
  Both targets cache four floating-point results. Adjacent integer
  comparisons and branches share flags.
- The [assembler](../modules/wasmoon_compiler/nova/assembler.mbt) handles immediates, fixed registers, labels and fixups
  through the [AArch64](../modules/aarch64_target/README.mbt.md) and
  [x64](../modules/x64_target/README.mbt.md) encoders. Patch the prologue
  and forward branches once frame size and label positions are known.
- [SIMD](../modules/wasmoon_compiler/nova/vector.mbt) uses two words per
  vector and calls the target encoders with fixed physical registers.
  Only the first vector operation initializes the encoder.

### Control flow

Track stack height, arities, labels and destination slots on a control stack.
Choose fixed frame slots at joins and establish loop headers before emitting
their bodies. Each loop records which scalar locals live in fixed registers.
A taken backedge passes loop parameters and spills or reloads only locals
whose locations differ from the header. A cancellation poll requires all
locals in stack slots. Block exits pass results.

Resolve branch depth at compile time. At a branch, operands already have
canonical slots. Branch arguments move only towards lower slots, so copying
in increasing order preserves live inputs. A false `br_if` skips these moves.

### Runtime contracts

- Both tiers use the [Wasm calling convention](jit-abi.md).
  Nova spills live values across calls and forwards integer arguments
  directly to ABI registers, spilling sources that an earlier move would
  overwrite. A single integer result stays in a register. Calls that
  publish GC roots use frame slots across the runtime helpers. On x64,
  save R12 before using it as the hidden result pointer for a nested call.
  Host calls use the existing bridges.
- Check frame limits, preserve integer wrapping, shift masks and
  division traps, and record guest source locations.
  Baseline code stores each [source range](../modules/milkir/code_object/source_map.mbt)
  as four 32-bit integers covering native offset, length, Wasm byte offset
  and instruction ordinal. Each code version owns its symbol and prologue
  size. Trap lookup expands a single range. Artifact export expands the full
  table into the existing source format.
- [Scalar accesses](../modules/wasmoon_compiler/nova/memory.mbt) check the
  exclusive end. AArch64 caches one unshared memory's base and length in
  X16 and X17 until a call, control-flow join or scratch register clobber.
  Zero-offset memory32 operations can index the base directly with the
  zero-extended address register. For unshared memory32,
  a constant within a defined memory's minimum or a covering check on the
  same local can prove the access safe. Local writes, calls and control
  flow joins invalidate the proof. Memory64 checks both offset overflow
  and address carry. Atomics check alignment first. Wait and notify use
  the runtime queues.
- Cancellation polling is off by default. With `enable_cancellation=true`,
  both tiers poll at function entries and loop headers independently of heat.
- [GC root frames](../modules/wasmoon_compiler/nova/roots.mbt) identify
  live references in local and operand slots across collecting calls.
  The resolver saves full vector arguments. Exception handlers restore the
  root chain on unwind and read locals from canonical homes.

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

Single baseline, promoted, and OSR bodies are installed into a shared geometric
executable slab arena rather than creating a separate mapping per function. On
macOS `MAP_JIT`, bodies bump-allocate at 16-byte alignment inside `64 KiB`–`2 MiB`
slabs, toggling thread-local `pthread_jit_write_protect_np` and flushing the
body's instruction cache range without per-function `mmap` syscalls. On Linux
and Windows, the arena reserves `256 KiB`–`8 MiB` `PROT_NONE` / `MEM_RESERVE`
virtual slabs (leaving unused tail pages uncommitted) and commits page-aligned
bodies to `RX` individually so already-published code pages never revert to
`RW`. Multi-function `.cwasm.tiered` cache batches still verify and install as
standalone artifact images.

1. The resolver preserves arguments, return area and VMContext. Allow one
   compilation in flight per function.
2. Direct single-body installation links unlinked code objects against the
   instance's target table in `O(code_size + relocs)`, charges exact code bytes
   against the [code budget](resource-budgets.md), registers safepoints per
   ordinary body, and extends the active slab's coarse trap-ownership interval
   in place (`O(1)`). Multi-function cached images go through
   [verify](../modules/wasmoon_jit/artifact/loader/loader.mbt) and
   [install](../modules/wasmoon_jit/artifact/installer/install.mbt).
3. Switch the target before entering guest code so recursive calls see a
   complete entry. Retain published bodies and metadata until all active
   and suspended invocations have finished.

If compilation or installation fails, release staged resources, restore
the previous entry and report the error to the caller. The Store tracks
errors by invocation across module boundaries, including code quota failures.

## Validation and rollout

Use `compare_jit_interp(..., mode=Nova)` for baseline parity and `mode=Osr`
to require a loop transfer during the call. Rollout gates include the
following tests.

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

Run the tiered Core WAST gate locally after building the CLI in the repository root.
The test harness uses a budget of one and enables cooperative scheduling polls.
The first eligible backedge triggers OSR, and a return exhausts the budget
for the next call.

```sh
VCODE_REGALLOC_VALIDATION=1 moonx scripts/run_all_wast.mbtx --rec --engine tiered
```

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

Wasm hosts retain the [portable interpreter](portable-interpreter.md).
Component execution stays unchanged.
