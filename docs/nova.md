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
| Exhausted budget on a backedge without OSR | Finish the loop in Nova. The next ordinary entry must promote or use a cached body. |
| First ordinary call after exhaustion | Reuse a cached promotion if available. After a return or tail call, the default Tiered policy may extend the baseline budget once. Otherwise compile and publish the complete MilkIR body. |

Nova estimates work from emitted machine code. A backedge costs the byte
distance from its loop header plus 20. A return or tail call costs the byte
offset in the body, capped at 4 KiB, plus 1,020 including a 1,000-unit call
allowance. This bounds the contribution of untaken branches in large bodies
without discounting loop backedges. The compiler caps each debit at
`max(1, initial_budget / 4)`. An exhausted counter retains the cause of
exhaustion until the next entry, even if the function returns after the loop.

### Adaptive promotion

Core and component Tiered execution use the same policy. Omitting
`tier_budget` selects an adaptive initial window of 32,000,000 units.
Supplying a positive value, even 32,000,000, requests a fixed window.
The low-level `bind_nova` and `JITModule::load_nova` APIs retain their
baseline-only or fixed-budget behavior.

Nova counts live `if`, `br_if`, `br_on_null`, `br_on_non_null`, `br_on_cast`
and `br_on_cast_fail` instructions and each explicit `br_table` target.
The estimated compilation cost is the smaller of the linked code size and
1 KiB per counted path. This limits delays for large straight-line functions.
For a cost W above K = 12 KiB, the extra budget is
`2 × initial_budget × (W − K) / (W + K)`, rounded down to even units.
The extension stays below two additional windows. It preserves the completed
call mark, so a subsequent eligible backedge can promote the ordinary entry.
A backedge expiry or a failed promotion consumes the opportunity to extend.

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
buffer, bypassing MilkIR, Target VCode and global register allocation, while
reusing per-context scratch buffers across functions.

- [CacheState](../modules/wasmoon_compiler/nova/cache.mbt) tracks constants,
  frame slots, and refcounted integer (`12` GPRs on AArch64, `5`–`7` on x64)
  and floating-point (`12` FPRs on AArch64, `10` on x64) register pools that
  cache arbitrary scalar local slots (`1..32766`) alongside in-flight operands.
  Register-passed parameters seed the cache directly at entry without eager
  frame spills; `local.get` populates a register on read and shares it by
  reference count; `local.set` and `local.tee` rebind or update the local's
  register without spilling live stack aliases of the previous value; and
  lookahead for `local.set` and `local.tee` targets the destination local's
  register in place when no other operand needs its old value.
  Small frames skip zeroing scalar locals initialized by leading constant
  assignments when there is no entry poll. Local reads and scalar call results
  prefer the loop header's register if it is free. A direct call still runs when
  its scalar result is dropped or assigned to a proven unread local, but
  Nova omits the result copy.
  Functions that touch `VMContext` or guarded `memory 0` repeatedly pin
  `VMContext` (`X19` on AArch64, `RBX` on x64) and `memory0_base` (`X20` on
  AArch64, `R13` on x64) in callee-saved registers saved at `[FP - 8 * (k + 1)]`
  and restored on returns, tail-call frame preparation, and OSR transfers.
  For loops containing direct calls, AArch64 can use `X22`–`X24` for integer
  locals and pin the target array in `X25`. Each call still reads the current
  entry so it can see a callee promotion. Direct calls preserve locals in
  callee-saved registers (including `R14` and `R15` in the extended x64 pool)
  unless a handler or GC root frame requires canonical stack slots.
  AArch64 arithmetic and x64 `LEA` displacements read cached locals
  non-destructively into separate destination registers; constant shifts,
  rotates, and target-encodable bitwise masks use immediate forms;
  `i32.wrap_i64` and `i64.extend_i32_u` use zero-extending 32-bit moves;
  scalar `select` uses branchless `csel`/`fcsel` on AArch64 and `cmov`/XMM
  selection on x64; inline globals load and store directly from `VMContext`;
  and scalar `f32`/`f64` memory accesses, globals, sign/bit operations
  (`neg`/`abs`/`copysign`), conversions, truncations, and rounding operations
  stay in floating-point registers. Integer comparisons and floating-point
  comparisons (except x64 floating equality and inequality) can feed flags
  directly to conditional branches and selects. Multiplication, unsigned
  division and unsigned remainder by a constant power of two use shifts or masks.
- Conditional branches jump directly to compatible register and stack layouts
  when no budget debit or handler cleanup is needed. For `br_table` with at
  least 12 entries, an unsigned bounds check guards an indexed table of branch
  instructions. Repeated destinations share any required moves and OSR checks.
- The [assembler](../modules/wasmoon_compiler/nova/assembler.mbt) handles immediates, fixed registers, labels and fixups
  through the [AArch64](../modules/aarch64_target/README.mbt.md) and
  [x64](../modules/x64_target/README.mbt.md) encoders. AArch64 conditional
  branches start as single instructions. If any target exceeds the signed
  19-bit displacement, Nova reserves a second word for each conditional
  branch in that function and adjusts labels and code metadata together.
- [SIMD](../modules/wasmoon_compiler/nova/vector.mbt) uses two words per
  vector and calls the target encoders with fixed physical registers.
  Only the first vector operation initializes the encoder.

### Control flow

Track stack height, arities, labels, and unboxed local-residency snapshots
(`LocalCacheSnapshot`) on a control stack. Outside active `try_table` handlers,
`block` and `if`/`else` edges preserve cached locals across control-flow
splits and joins, adopting a block's join snapshot lazily from its first
incoming edge and eliding empty `else` branches. A `br_table` spills operands
once and reconciles cached locals per distinct target. Before binding a `loop`
header (when cancellation polling and exception handlers are inactive), a bounded
64-instruction scan looks past leading `block` and `if` wrappers to pre-load
hot integer and floating-point locals into registers while keeping free
operand registers available. Taken backedges and joins emit cycle-safe,
flag-preserving register and stack reconciliations only for slots whose
residency or dirty bits differ from the target snapshot. Cancellation polls and
`try_table` regions materialize canonical frame slots. Block exits pass results.

Resolve branch depth at compile time. At a branch, operands already have
canonical slots. Branch arguments move only towards lower slots, so copying
in increasing order preserves live inputs. A false `br_if` skips these moves.

### Runtime contracts

- Both tiers use the [Wasm calling convention](jit-abi.md).
  Nova flushes dirty cached locals and live stack temporaries across calls and
  forwards integer, scalar floating-point, and `v128` arguments
  directly to ABI registers, spilling sources that an earlier move would
  overwrite. A single integer or floating-point result stays in a register.
  Calls that publish GC roots use frame slots across the runtime helpers. On
  x64, save R12 before using it as the hidden result pointer for a nested call.
  Host calls use the existing bridges.
- Check frame limits, preserve integer wrapping, shift masks and
  division traps, and record guest source locations.
  Baseline code stores each [source range](../modules/milkir/code_object/source_map.mbt)
  as four 32-bit integers covering native offset, length, Wasm byte offset
  and instruction ordinal. Each code version owns its symbol and prologue
  size. Trap lookup expands a single range. Artifact export expands the full
  table into the existing source format.
- [Scalar and vector accesses](../modules/wasmoon_compiler/nova/memory.mbt) on
  32-bit unshared `memory 0` with standard 64 KiB pages and virtual-memory
  guard regions elide software bounds checks, zero-extending the 32-bit index
  to 64 bits before adding the static offset against `memory0_base` so
  `addr + offset` cannot wrap in 32 bits and out-of-bounds accesses trap in the
  guard region. Secondary, 64-bit, shared, and custom-page-size memories check
  the exclusive end in software: AArch64 caches one unshared memory's base and
  length in X16 and X17 across internal non-join labels until a call,
  control-flow join, or scratch register clobber, and unshared memory32
  accesses skip redundant traps when a constant fits within the memory's
  minimum size or a prior check on the same unmodified local already covers the
  range. Memory64 checks both offset overflow and address carry. Atomics check
  alignment first. Wait and notify use the runtime queues.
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
