# Nova

Nova is the proposed single-pass baseline compiler for Wasmoon. Its goal is
to minimize **time to the first result** while letting even a single long
call execute native code. The first milestone covers AArch64 and x64.
This design leaves the [current execution paths](architecture.md) and CLI
defaults in place until the new paths pass the checks below.

## Execution model

```text
                  Validated Core Wasm
                           |
             +-------------+-------------+
             |                           |
       native, tiered               wasm host
             |                           |
    first call to a function       existing interpreter
             |
      Nova machine code  <--- Tier 0
             |
    next call after budget exhaustion
             |
    compile the same Wasm function
    through MilkIR and publish it
             |
    optimized machine code <- Tier 1 (subsequent calls)
```

Both compilers consume the same validated function and instance-specific
compilation facts. Nova emits machine code directly. The optimizing compiler
builds MilkIR from the original Wasm when the function becomes hot. This
duplicates translation for hot functions and avoids building SSA for cold
ones. Both tiers use the same internal calling convention and live instance.

Module decoding, validation and instantiation still process the whole module.
Lazy compilation saves work on function bodies that are never called. A start
function counts as a call. The portable interpreter remains available on
native for explicit interpretation and differential tests. On a wasm host it
remains the execution engine.

## Ownership and compiler interface

Add a MoonBit package `wasmoon_compiler/nova` inside the existing compiler
module. Keep the compiler portable so tests can emit both instruction sets
on any host. Only the native runtime installs and executes the output.

| Owner | Responsibility |
| --- | --- |
| `wasm_core` | Decode and validate Core Wasm. Supply the accepted module snapshot, signatures and function bodies. |
| `wasmoon_compiler` | Prepare target, CPU features, ABI, VMContext layout, memory limits, aliases, cancellation and NaN policy once per compatible compilation context. Package emitted functions and symbolic relocations. |
| `wasmoon_compiler/nova` | Walk a function, manage value locations, emit instructions and report frame and code metadata. |
| `wasmoon_jit` | Verify and install code, resolve symbols, own native entry stubs and executable allocations. |
| `wasmoon/jit/execution` | Bind the Store and instance, manage per-function compilation state and publish entries. |

The proposed interface has two operations. Names below are illustrative.

```text
prepare(validated_module, target, instance_facts, policy) -> context
compile_function(context, absolute_function_index) -> FunctionCode | CompileError
```

Use the absolute Wasm function index in symbols, calls, diagnostics and
metadata. Reject imported indices at the compiler entry. Subtract the number
of **function** imports once when looking up a local body through
[`ValidatedModule::function`](../modules/wasm_core/validator/validated_module.mbt).
Preparing the context must leave uncalled bodies untranslated. A compilation
request must avoid rescanning unrelated bodies or encoding the whole module.

The compiler root supplies shared facts to Nova, including the
[internal ABI](../modules/wasmoon_compiler/native_call_abi.mbt) and
[VMContext layout](../modules/wasmoon_compiler/native/layout/layout.mbt).
Keep the import direction from the root to Nova. Pass ABI data down or
extract shared definitions into a leaf package to avoid an import cycle.
Reusing ABI and code-object types does not require building Target VCode.

Return the existing [artifact function record](../modules/wasmoon_compiler/artifact/pkg.generated.mbti)
with identity, entry offset, frame size, bytes, relocations, source ranges,
traps, safepoints and unwind directives. Keep process addresses out of the
compiler. Use transient images initially. Persistent caching would require
an explicit compiler identity and compatibility policy.

## One pass over a validated body

Traverse decoded instructions in source order with an explicit control stack.
Emit into a private buffer as each instruction is visited. Reserve space for
the prologue and forward branches. Resolve fixups, frame size and metadata
after the walk. These steps operate on recorded sites and labels. Nova skips
MilkIR construction, global optimization, Target VCode and the backtracking
register allocator.

### Values and registers

`CacheState` holds the locals and virtual operand stack. Each entry has a
Wasm type and a location. The compiler can keep a value as a constant, in a
physical register or in a frame slot. Several entries may denote the same
value. Each spillable value has a stable home while live.

- `local.get` copies a location in the compiler. Overwriting a local must
  preserve any older value still referenced on the operand stack. For example,
  `local.get 0 i32.const 7 local.set 0` leaves the original value on top.
- `RegisterAllocator` tracks live aliases by physical register, pins current
  operands and excludes ABI-reserved registers. Reuse a dead input if legal.
  Otherwise choose a free register or spill an unpinned value and update all
  its aliases. Keep allocation decisions local to the current instruction.
- `MacroAssembler` selects immediate forms, materializes other constants,
  handles fixed-register constraints and emits labels and fixups. Use the
  existing [AArch64](../modules/aarch64_target/README.mbt.md) and
  [x64](../modules/x64_target/README.mbt.md) encoders. Declare direct target
  dependencies in `wasmoon_compiler/moon.mod` when importing these packages.

For `local.get 0 i32.const 10 i32.add local.set 1`, suppose the parameter
is in `w1` and `w2` is free. The first two instructions update the virtual
stack. An AArch64 emitter can produce `add w2, w1, #10` and bind local 1 to
`w2`. If the input is still live, its location must remain valid.

### Control flow

Record the entry stack height, parameter and result types, labels and expected
locations for each structured construct. Start with canonical frame homes at
joins. This costs extra moves but bounds the work needed at a forward edge.

1. Establish loop header locations before emitting the body. Backedges supply
   loop parameters. Branches to block exits supply results. Both carry live
   locals and preserve the stack prefix below the construct.
2. Resolve branch depth while compiling. Emit a parallel assignment on each
   taken edge to match the destination layout. Break move cycles with reserved
   scratch storage. For `br_if`, preserve the fallthrough state and operands.
3. Restore the saved entry state for an `else` arm. At a join, resume from
   its agreed layout. Track unreachable regions through their structural ends
   without emitting operations on fictitious operands.

### Calls, memory and traps

Follow the [Wasm ABI](jit-abi.md) for the hidden VMContext, argument and
result registers, stack arguments, return area and stack alignment. Before
a call, preserve live caller-saved values and move arguments in parallel.
Host calls retain the existing platform bridges. A native call between tiers
must pass guest values directly, including when the target changes tier.

Emit a stack-limit check for the finalized frame. Preserve Wasm wrapping
arithmetic, shift masks and integer division traps. For memory32, zero-extend
the address and check the full effective range including offset and width
before accessing memory. Reload memory state after calls that can grow it.
Associate trap sites with their guest instructions.

Keep cancellation polls at function entry and loop backedges independent of
hotness. At a collecting call or lazy resolver, describe every live reference,
including saved arguments, for the collector. Restore relocated references
on return. Generate unwind metadata consistent with the actual prologue.
Reference types and exceptions require dedicated tests before admission.

## Lazy entry and promotion

Use one stable callable entry per defined function and owning instance.
Keep its mutable target in data owned by the native execution session.
Imports retain the exporting instance's binding. Track allocation lifetime
as well as Store address because a rolled-back instantiation can reuse an
address.

| State | Target visible to callers | Transition |
| --- | --- | --- |
| Cold | Lazy resolver | The first caller requests Nova compilation of this function only. |
| Compiling | Resolver with one compilation in progress | Publish the baseline entry after verification, installation and binding succeed. |
| Baseline | Nova code | Function entries and taken loop backedges spend a per-function heat budget. |
| Optimizing | Existing Nova code | A single request compiles the original validated body through MilkIR. |
| Optimized | Optimized code | Subsequent calls use the published target. |

Start with synchronous compilation on the calling thread. Count heat at
baseline function entries and loop backedges. A backedge can mark a function
hot. Only a subsequent entry can trigger optimizing compilation. Keep the
counter in instance data so a shared code image carries no invocation state.

Install the entry table before running the start function, within the same
[instantiation transaction](../modules/wasmoon/executor/instantiate.mbt).
The resolver preserves incoming arguments, return area and VMContext across
compilation, then transfers control to the published body. Recursive calls
see a complete entry because publication precedes execution. Avoid running
guest code while the function is in the compiling state.

The [existing bound trampolines](../modules/wasmoon_jit/native_callable.mbt)
embed fixed target addresses. A stable entry for replaceable code needs a
level of indirection. Have the stub load its target from the entry table and
tail-jump. Bind direct calls from **both** compilers to that stable entry,
and use the same identity for exports, tables and `ref.func`. The
[module linker](../modules/wasmoon_compiler/module_link.mbt) must preserve
this indirection for tiered calls, including calls within branch range.
An immutable direct branch to the old body would bypass promotion. Keep
the eager JIT's existing linking policy for fixed targets.

For example, suppose `A` calls `B` and the table also holds `ref.func B`.
Compiling `A` emits a call to the stable entry for `B` and leaves its body
cold. The first call installs Nova code for `B`. Once `B` has been promoted,
the same call instruction in `A` and the original table element must both
reach optimized code without rewriting `A` or changing reference identity.

Verify each image through the [native loader](../modules/wasmoon_jit/artifact/loader/loader.mbt)
and [installer](../modules/wasmoon_jit/artifact/installer/install.mbt).
Register trap ranges, roots and unwind data before publishing a target.
Charge code and stubs under the existing [code budget](resource-budgets.md).
On failure, release staged resources, restore the previous entry state and
report the error to the initiating call. Roll back unpublished instance state
if start fails.
An unsupported opcode in the prototype produces a compile error identifying
the function and instruction. There is no implicit engine switch.

Retain installed bodies and their metadata until the session has drained
active and suspended invocations. Publishing a new entry changes future
calls only. A single long-running loop stays in Nova for that invocation.

<!-- TODO(OSR): Define live-value and frame transfer at loop headers before
supporting on-stack replacement. -->

## Delivery and validation

The first milestone proves code generation and interoperability. Lazy
compilation and automatic promotion follow as separate steps so their
overheads can be measured independently.

| Milestone | Scope | Evidence required |
| --- | --- | --- |
| 1. Native execution | Emit i32/i64 locals, arithmetic, comparisons, shifts, structured control flow, direct calls, recursion and basic memory32 loads/stores on AArch64 and x64. Compile a fixed set of functions in a test harness. | Run integer loops, GCD, Fibonacci and memory tests on both architectures. Compare results, traps and mutations with the interpreter and optimizing JIT. Exercise a native caller and callee in every tier combination. |
| 2. Lazy entry | Bind stable entries and resolve the first call, including start and preloads. | A module with 2,000 unused definitions compiles only the called bodies. Call twice, count compilations, test mutual recursion, failed installation, rollback and reuse of a Store address. |
| 3. Feature coverage | Extend to floating point, SIMD, imports, tables, indirect and reference calls, multi-value returns, tail calls, GC, exceptions, atomics and the remaining supported Core proposals. | Check register pressure, move cycles, ABI overflow arguments, stack exhaustion, GC across calls, cancellation, suspension and trap locations. Run the full Core WAST suite explicitly through Nova on both architectures. |
| 4. Tiering | Accept an optimization request at a subsequent function entry. Keep active frames intact. | Force promotion in tests. Verify existing callers and table entries reach the new target, function identity and shared state survive, and compilation happens once per tier. |

Use the existing `compare_jit_interp` tests as a reference and extend the
comparison to invoke Nova explicitly. Verify which compiler produced the
executed body. Continue running the portable Core suite on the wasm host.

### Performance and rollout

Collect [compile metrics](compile-metrics.md) and wall time separately.
Measure parsing and validation, instance setup, per-function emission,
verification, linking and installation, first invocation and repeated calls.
Record compiled body counts, emitted bytes, total executable allocation
including stubs and page padding, and peak frame size. Report cold runs
separately from optimizing JIT cache hits.

Compare a tiny export, the same export with many unused functions, one long
loop, repeated short calls, mixed-tier recursion and representative algorithm
modules. Use release builds, identical inputs, serial runs and fresh cache
directories for cold samples. Compare compilation throughput on the same
function set so lazy selection cannot inflate the result. Measure startup
with normal lazy selection and account for the cost of unused entry stubs.
Publish medians and variability per architecture.
The initial hypotheses are a tenfold improvement in compilation throughput
over the optimizing JIT, 30–70% of its execution throughput and first-result
latency close to the interpreter. These are measurement goals. Decide the
heat policy and any installation batching from the results.

The proposed native Core `run` modes are `--engine baseline` (Nova only),
`--engine jit` (eager optimizing JIT), `--engine interp` (interpreter) and
`--engine tiered` (Nova followed by optimizing JIT). Keep the current
default during development. Make tiered the default only after reviewing
correctness and cold-start results on both architectures. Component execution
and the portable interpreter retain their existing policies.
