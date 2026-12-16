# Nova

Nova is Wasmoon's proposed single-pass baseline compiler for AArch64 and x64.
The goal is a fast first result, even when most work happens in one call.

## Native execution

Both tiers compile the same validated Wasm body. Each instance tracks its
own function entries and heat counters. Compilation is synchronous.

| When | Action |
| --- | --- |
| Before start | Install the entry table inside the [instantiation transaction](../modules/wasmoon/executor/instantiate.mbt). |
| First call | Resolve the function, compile only its body with Nova, publish Tier 0 code and enter it. |
| Baseline execution | Debit the function's heat budget at entry and on taken loop backedges. |
| First call after exhaustion | Compile through MilkIR and publish Tier 1 code. Active frames finish in their original tier. |

<!-- TODO(OSR): Define live-value and frame transfer at loop headers. -->

## Compiler interface

Add `wasmoon_compiler/nova` as a portable MoonBit package. The compiler root
calls Nova through two operations.

```text
prepare(validated_module, target, instance_facts, policy) -> context
compile_function(context, absolute_function_index) -> FunctionCode | CompileError
```

`prepare` records CPU features, the [internal ABI](../modules/wasmoon_compiler/native_call_abi.mbt),
[VMContext layout](../modules/wasmoon_compiler/native/layout/layout.mbt),
memory limits, aliases, cancellation and NaN policy once per context.

`compile_function` rejects imports. Subtract the number of function imports
only for [local body lookup](../modules/wasm_core/validator/validated_module.mbt).
Keep absolute indices in calls, symbols and diagnostics. Avoid whole-module
rescans and re-encoding. Unsupported instructions produce a compile error
with the function index and instruction location.

## Code generation

Walk the decoded body once in source order. Emit directly into a private
buffer, bypassing MilkIR, Target VCode and global register allocation.

- **CacheState** tracks each local and operand as a typed constant, register
  or frame slot. `local.get` aliases a value. A later write must preserve
  any live copy of the old value.
- **RegisterAllocator** excludes reserved registers and pins current inputs.
  Reuse a dead input when legal, then prefer a free register. Otherwise spill
  an unpinned value to its frame slot and update every alias.
- **MacroAssembler** handles immediates, fixed registers, labels and fixups
  through the [AArch64](../modules/aarch64_target/README.mbt.md) and
  [x64](../modules/x64_target/README.mbt.md) encoders. Patch the prologue
  and forward branches once frame size and label positions are known.

For example, `local.get 0 i32.const 10 i32.add local.set 1` can emit just
`add w2, w1, #10` on AArch64 when local 0 occupies `w1` and `w2` is free.

### Control flow

Track stack height, types, labels and destination slots on a control stack.
Choose fixed frame slots at joins and establish loop headers before emitting
their bodies. Backedges pass loop parameters. Block exits pass results.

Resolve branch depth at compile time. On each taken edge, move values in
parallel into the destination layout, preserving live locals and the stack
prefix. Break cycles with scratch storage. Preserve fallthrough operands
for `br_if`, restore entry state for `else` and skip unreachable operations
while tracking structural ends.

### Runtime contracts

- Both tiers use the [Wasm calling convention](jit-abi.md).
  Preserve live caller-saved values, pass the callee's VMContext and move
  arguments in parallel. Host calls use the existing bridges.
- Check frame limits, preserve integer wrapping, shift masks and
  division traps, and record guest source locations. For memory32, zero-extend
  addresses and check offset plus access width before touching memory.
  Reload memory state after calls that can grow it.
- Poll cancellation independently of heat at entry and
  backedges. Report all live references across collecting calls and lazy
  resolution, including saved arguments. Restore relocated values on return.

## Linking and lifetime

`wasmoon/jit/execution` binds one stable entry to each function and owning
instance. Imports keep the exporter's binding. Track allocation lifetime
because rollback can reuse Store addresses.

The [current trampolines](../modules/wasmoon_jit/native_callable.mbt) embed
fixed addresses. For tiered calls, use a stub that loads a mutable target
and tail-jumps. Route direct calls, exports, tables and `ref.func` through
that entry. The [linker](../modules/wasmoon_compiler/module_link.mbt) must
preserve this indirection even for nearby functions.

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
the previous entry and report the error to the caller.

## Validation and rollout

Extend `compare_jit_interp` to run Nova explicitly and verify the selected
compiler. Deliver in four stages.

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

Keep the current native Core `run` default until correctness and startup
results have been reviewed on both targets. The proposed default is
`--engine tiered`, with explicit `baseline`, `jit` and `interp` modes.
Wasm hosts retain the [portable interpreter](portable-interpreter.md).
Component execution stays unchanged.
