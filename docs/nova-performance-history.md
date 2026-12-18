# Nova performance history

In December 2026, a Nova optimization removed about 111 million instructions
from a Tiered run of `randombytes`. The first comparison showed a 4.12% slowdown.
Repeating the full program changed the sign of the result. Extracting the
hot loops reproduced a smaller, CPU-dependent slowdown even without Wasmoon.
This is how we separated those effects and what we learned about generating
code for short loops.

The measurements below come from one Apple M6 running macOS on arm64.
They describe specific builds and experiments. See [Nova](nova.md) for
the execution policy and supported targets.

## Why we added a baseline compiler

The interpreter started quickly but spent too much time executing Wasm.
The optimizing JIT paid for MilkIR translation, optimization and register
allocation up front, even when a program called few functions. We considered
fusing interpreter operations and introducing another bytecode. On native
hosts we chose a Liftoff-style, single-pass compiler that could reuse the
existing assemblers, runtime and calling convention.

[PR #716](https://github.com/Milky2018/wasmoon/pull/716) introduced Nova
for AArch64 and x64. On a cache miss, Tiered compiled each function on
its first call. Returns, tail calls and taken loop backedges debited a
per-function budget based on emitted code size. We chose an initial budget
of 32 million units. The next call after exhaustion compiled the function
synchronously through MilkIR. A compatible JIT cache hit skipped this work.
Wasm hosts retained the portable interpreter.

### The first 70 workloads

An early cold run at `11df8d34` took 917.00 s in Tiered and 676.76 s in
JIT. Three workloads accounted for 68% of the gap. In shortened runs of
`box8`, `core_ed25519` and `core_ristretto255`, optimized callers still
reached small helpers through a shared entry that checked the budget and
target hundreds of millions of times. Entry and dispatch code accounted
for 42–44% of samples in the profiling windows.

We separated stable external entries from internal call targets, linked
optimized callers directly to published code where possible, and made
cancellation polling opt-in. A second source of variation was run order.
For example, a 22.86 s Tiered loss on `pwhash_scrypt` became a 5.27 s win
when we reversed the order. In the reversed run instruction counts differed
by less than 0.005%.

At `a63f1fe9` we ran four rounds of the 70 original workloads, each in a
fresh release process with a private empty cache. We rotated workload
order and used ABBA or BAAB engine order per workload. All 560 runs
succeeded. The first engine in a pair took 2.96% longer in aggregate.

| End-to-end measure | Tiered | JIT |
| --- | ---: | ---: |
| Total across four rounds | 2,445.36 s | 2,447.57 s |
| Sum of 70 workload medians | 600.25 s | 599.72 s |
| Sum for 33 workloads with JIT median below 100 ms | 0.732 s | 1.392 s |

Tiered won 56 of 70 workload medians. The short group saved 47.42% while
the 20 longest workloads dominated total time. The suite totals were
effectively tied. In a separate five-run comparison on the short set, cold
Tiered took 733.8 ms and V8 d8 took 736.1 ms. The difference was within
run variation. With primed caches, Tiered and JIT took 473.0 and 468.7 ms.

### The limit of promotion on entry

In both `codecs` and `randombytes`, function 9 was the exported `_start`.
Its budget reached zero while it was executing, and it never reentered.
Reducing the budget to one could not replace the active frame.

| Seven-run wall median | Tiered | Budget of one | Optimize only `_start` on entry | JIT |
| --- | ---: | ---: | ---: | ---: |
| `codecs` | 226.6 ms | 243.5 ms | 159.7 ms | 174.2 ms |
| `randombytes` | 383.9 ms | 420.5 ms | 317.0 ms | 316.6 ms |

Compiling just that function through MilkIR on first entry was a diagnostic
control. It showed where on-stack replacement (OSR) could help. Transferring
a running loop would require reconstructing live locals, the operand stack
and control state at an optimized entry. We deferred OSR and worked on the
baseline code itself.

## Why the local register cache added work to randombytes

[PR #721](https://github.com/Milky2018/wasmoon/pull/721) extended Nova to
502 of the 509 decoded instruction variants at the time. The seven remaining
variants were experimental stack switching. The work also reduced generated
code size and installation cost. In a separate profile of the 33 short
workloads, baseline code fell from 6.18 to 5.40 MB and verification plus
installation fell from 30.32 to 14.35 ms.

The new local register cache initially added about **63 million retired
instructions** to Tiered `randombytes` versus main. The increase appeared in
all 48 paired trials. The branches back to the loop headers synchronized
dirty locals to the stack, discarding state that the next iteration needed.
Two histogram loops and two random number loops ran 32,768,000
iterations in total. Two extra instructions per iteration predicted
65,536,000 additional instructions. Disabling the cache just in those loops
removed the excess without changing which functions promoted.

The [backedge fix](https://github.com/Milky2018/wasmoon/commit/1955f04e40614c6aae6d089e1f5bbdb6f75dfb95)
reconciled registers with the loop header on the taken edge, preserved the
fallthrough state and reused arithmetic flags. Two hot loops that called
function 27 now updated their counters as follows.

```asm
// Before
ldr  x8, [sp, #8]
sub  w8, w8, #1
mov  x3, x8
mov  x0, x3
cmp  w0, #0

// After
ldr  x3, [sp, #8]
subs w3, w3, #1
```

Across 96 repeat trials, the fix saved **111.4 million instructions**
relative to the pre-fix PR build. This comparison includes savings beyond
the original regression.

| Tiered process median | Before fix | After fix |
| --- | ---: | ---: |
| Retired instructions | 9.9961 billion | 9.8847 billion |
| Cycles | 1.7299 billion | 1.7221 billion |
| Wall time | 412.79 ms | 409.18 ms |

The initial wall-time loss did not persist. Core placement could overwhelm
the small overall change. Yet restoring only the old counter sequences
improved cycles per instruction in one CPU group in 45 of 48 pairs.
Shortening the two call loops also removed that group's regression.

## From the application to five instructions

We extracted the AArch64 caller, precompiled its callees and checked all
256 histogram bins against a deterministic reference. This removed
compilation and tier changes. The short form retired 286.9 instructions
per iteration versus 289.9. It cost 1.37% more cycles on logical CPUs 6–7
and 0.07% more on CPUs 8–11. Bypassing the counter reload through a saved
register left a 1.20% gap on CPUs 6–7. The reload alone could not explain
the caller.

We then reduced the dependency to a five-instruction loop on CPUs 6–7.
The letters identify operations in the order tests below.

```asm
loop:
    str  x3, [sp, #8]     // S
    add  x12, x12, #1     // A, independent of the counter
    ldr  x3, [sp, #8]     // L
    subs w3, w3, #1       // T
    b.ne loop
```

| Order before the branch | Cycles per iteration |
| --- | ---: |
| S A L T | 6.009 |
| S L A T | 2.674 |
| A S L T | 2.653 |

Moving the ADD to the front left the load immediately before its consumer.
The speedup survived. Using different base registers holding the same
address or loading only the low 32 bits of a 64-bit store lost the speedup.
These results are consistent with zero-cycle load bypass (ZCL), where an
early match can let the consumer use the stored value before the reload
finishes. Timing cannot establish how the processor implements that match.

## Predicting the timing levels

Independent NOP and MOV streams suggested effective group widths of 7 on
CPUs 8–11 and 10 on CPUs 6–7. Modeling a paired load (`LDP`) as requiring
two consecutive slots predicted held-out spacing sweeps with mean absolute
percentage errors of 0.111% and 0.087% respectively. CPUs 0–5 favored a
different model. These effective widths describe timing in the test
streams. They do not identify a particular pipeline stage.

For the stack loops on CPUs 6–7, the useful model had three steps.

1. Count effective slots per iteration, K. In the 9–15 instruction family,
   an adjacent `SUBS` and `B.NE` counted as one unless the branch started
   a 64-byte block.
2. Walk starting positions `0, K, 2K, ...` modulo 10. Count a penalty when
   S and L share a group and either an instruction separates them or the
   previous iteration's counter update lies outside that group.
3. Let p be the fraction of positions charged and D the arithmetic recurrence
   length in cycles. Estimate cycles per iteration as `max(K / 10, D + 5p)`.

With adjacent S and L at the head and D = 1, a ten-instruction loop with
K = 9 paid once in ten phases. With K = 10 it paid every time.

| Instructions | Branch inside block | Branch at block start |
| --- | ---: | ---: |
| 10 | 1.515 | 6.013 |
| 11 | 6.013 | 2.014 |

The frozen model predicted all 420 layout medians within 0.10 cycles in
each of two 9–15 instruction runs. It missed the same 34 of 300 longer
layouts twice. Those failures led us to vary execution history.

## When the same loop ran at two speeds

Calling the five-instruction loop four times for two iterations just before
measurement changed its median from 2.679 to 1.014 cycles. Warming an
identical neighbor in the same 64-byte block left it at 2.679. For a
six-instruction loop, warming itself instead raised the median from 1.768
to 3.513. For untrained loops of six to eight instructions, counting two
iterations as a repeating unit of `2L - 1` slots explained several timing
levels. Explicitly doubling an eight-instruction loop matched all 15
predicted layout medians. This leaves hardware unrolling an open question.

Longer loops showed a different effect. An 18-instruction loop with S and L
at positions 9 and 10, counting from zero, took 2.017 cycles with three
independent ADDs. Changing only the registers to serialize those ADDs
raised the cost to 5.525. Moving the pair to positions 8 and 9 gave 5.531
in both cases. A three-cycle recurrence precludes sustained two-cycle
throughput, but two short chains did not guarantee the fast state.

### Changing a load address twice in a long run

In a 20-instruction loop with K = 19 and D = 2, the phase model predicted
6.5 cycles. The same loop could also sustain 2. We added an independent
`ldr xzr, [x10]` whose result was discarded. Conditional selects changed
its address for just two iterations without changing the branch path.
One address was a neighboring pre-touched word (H). The other was a random
word in a 256 MiB region without an immediate pre-touch (C). All words
contained zero. We did not measure individual cache misses.

The first change came after 512 iterations and the second at fraction t
of the run. If H favored the fast state and C the slow state, their order
would predict two opposite slopes in average cycles per iteration.

| Order | Prediction | Measured slope at 81,920 iterations | At 229,376 |
| --- | --- | ---: | ---: |
| H then C | `6.5 - 4.5t` | −4.507 | −4.507 |
| C then H | `2 + 4.5t` | 4.506 | 4.507 |

Across seven positions, both orders and both lengths, all 28 medians and
6,549 of 7,013 trials fell within 0.15 cycles of the predictions. Moving
S and L one position earlier gave zero hits in 6,718 control trials. A
fixed cost per address change cannot explain the slopes. Whole-loop timing
supports a lasting change in execution rate but cannot show the exact
sequence of transitions within a call.

## What the load remembered

We kept the first change to C and varied the base, index and contents for
the second change. We counted a hit when the mean came within 0.15 cycles
of the slow-to-fast prediction `2 + 4.5t`. With XZR, moving the
base by eight bytes gave 650 of 708 timings consistent with a slow-to-fast
transition. Moving the index by minus eight at the same time left the
effective address unchanged and gave 13 of 713. Switching between two
mappings of the same file offset gave only 3 of 680 hits in one alias test.

### A boundary in the data

With an unused X14 destination, two hot words containing the same
single-bit value gave a surprising split. Bits 0–35 gave 77 hits in 3,948
trials. Bits 36–63 gave 2,881 in 3,071. Random integers and neighbors of
2³⁶ reproduced the split. A separate load for the first address change
reduced the high-value hit rate from about 98% to 46–48%. The initial
state mattered.

To check the effect outside the stack loop, we made the low bit of a load
feed the next counter update. Both words were even, so the update always
added zero. With one multiply in the address calculation, alternating
between equal words containing 2³⁶−2 took 2.133 cycles. Flipping bit 1 in
one word took 11.487. Keeping both words equal at 2³⁶ took 11.486.
This behavior is consistent with early availability of repeated small
values. It does not establish the width or design of a value predictor.

### Why five multiplies looked faster than one

For a fixed address containing 2³⁶, replacing four NOPs with four more
serial address multiplies made the loop faster. Could address latency
alone account for this? We kept one multiply and added five ADDs whose
final result was unused. Changing the first ADD's source changed when the
chain could start. Each loop still executed 20 instructions. The table
shows cycles per iteration from a separate set of runs.

| Loop body | Fixed address, cycles | Alternating addresses, cycles |
| --- | ---: | ---: |
| One address MUL | 6.47 | 11.50 |
| One MUL, five ADDs starting from a loop invariant | 5.72 | 11.52 |
| One MUL, five ADDs starting from the counter | 2.33 | 11.73 |
| Five address MULs | 2.23 | 24.02 |

An unrelated chain reproduced most of the fixed-address speedup without
changing the address calculation. The resource responsible remains unknown.

### A boundary in the number of visits

We next visited the second hot word for one iteration twice per 2,048
iterations. Spacing counts from the start of one visit to the start of
the next. Both words held 2³⁶. The two loops below differed only in the
last source of `ADD`. X10 held the low bit of the load and X13 held a
preinitialized zero.

| Counter update | Spacing 65 | 66 | 112 | 113 |
| --- | ---: | ---: | ---: | ---: |
| `add x3, x3, x10` | 2,407 | 1,586 | 1,782 | 3,246 |
| `add x3, x3, x13` | 45 | 47 | 44 | 44 |

Each cell is the excess over the fixed-address median, in cycles per
2,048-iteration period. The 821-cycle drop measures accumulated work over
the period. It cannot be read as the latency of a pipeline flush. Changing
both words to 2³⁶−2 made the drop disappear. The rise at 113 also depended
on layout and counter depth.

Spacing 66 leaves 65 visits to the original address between visits to the
second word. Holding the second address for 1, 2, 4, 8 or 16 iterations
on the first visit kept the drop between 64 and 65 intervening visits to
the original address. If history followed each static load, unrolling
should scale the spacing. We tested this prediction in a compact two-MUL
loop with just one pair of address changes per call.

| Copies | Spacing in original iterations | Same load, cycles saved | Neighboring load, cycles saved |
| ---: | --- | ---: | ---: |
| 1 | 65 → 66 | 798 / 828 | — |
| 2 | 130 → 132 | 1,272 / 1,765 | 191 / 13 |
| 3 | 195 → 198 | 477 / 927 | 160 / −33 |

Each pair of numbers gives the drop in median total cycles in runs of
6,000 and 3,072 original iterations. The control shifted the second visit
one iteration later in both measurements to use a neighboring load.
The two- and three-copy same-site comparisons improved in 31 of 32
placements across the two runs. Padded three-copy and compact four-copy
tests were inconclusive. The results favor history associated with a load
or its recurring context. Unrolling also changed the branch stream.

## What carries back to Wasmoon

The native experiments used process counters, shuffled placements and
execution order, and checked results. We excluded samples with different
endpoint CPU IDs or a reported involuntary switch. Most detailed loop
studies used logical CPUs 6–7. Endpoint checks cannot rule out all
interruptions. The final spacing and dependency series retained 1,066,136
of 1,566,016 calls across 23 runs.

The application evidence ends at the CPU-sensitive caller slowdown.
The smaller loops show several ways instruction order and history can
matter. They cannot assign the original slowdown to a particular bypass,
predictor or feedback path.

For Nova, passing arguments and consuming results directly in registers
is a stronger candidate than padding loops. Combining both changes in the
extracted caller saved 2.88% of cycles on CPUs 6–7 and 1.13% on CPUs 8–11.
Merely placing the store and load together cost 0.63% on the first group
and saved 0.21% on the second. For MilkIR, the same evidence motivates
testing paired loads and scheduling against real callers. We kept the
backedge fix and left the M6-specific timing rules out of the compiler.
