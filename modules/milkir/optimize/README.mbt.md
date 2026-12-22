# MilkIR optimization

This package owns the target-independent optimization pipeline. It consumes
`@milkir.Function` and mutates its authoritative DFG without copying it into
another expression graph. It is part of the `Milky2018/milkir` module.

Import both packages in the caller's `moon.pkg`:

```moonbit nocheck
///|
import {
  "Milky2018/milkir",
  "Milky2018/milkir/optimize",
}
```

Call `@optimize.optimize(func)` to run the pipeline. Use `@optimize.cleanup(func)`
for local folding, copy propagation and dead-code removal after a rewrite.
Use `@optimize.optimize_acyclic(func)` when inlining or lowering exposes new
expressions and loads to GVN without unrolling loops a second time.
The returned `OptResult.changed` reports whether a transformation changed the
function. Input must already satisfy MilkIR's SSA and block-parameter contracts.

See the [module guide](../README.mbt.md#optimization) for an executable example,
checked loop-unrolling limits, and the
[optimizer design](../../../docs/milkir-optimizer.md) for implementation details.

The public surface consists of pipeline entry points, result types,
instruction counting and an optional embedder-owned metrics sink. Rules, value
numbering tables, analysis caches and candidate transactions remain private.
