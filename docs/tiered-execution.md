# Two-tier Core execution

Native [Core run](cli.md#run-webassembly) selects an execution policy with
`--engine`. The [wasm target](portable-interpreter.md) runs the interpreter
alone. Components, WAST and resumable embedding calls retain their own engine
selection.

| Mode | Execution policy |
| --- | --- |
| `tiered` (default) | Interpret first and compile hot functions on subsequent calls. |
| `interp` | Run the portable interpreter for every call. |
| `jit` | Use the existing eager JIT and its artifact cache. |

## First entry

Parsing, validation and instantiation still process the complete module.
Each stored Wasm function owns a lazy [instruction stream](../modules/wasmoon/runtime/interpreter_code.mbt).
The first call decodes the top-level body in one pass. Each control arm is
decoded only on entry. Subsequent calls reuse these streams. Reusing a Store
address after rollback creates a new function with an empty cache.

The [MoonBit dispatch loop](../modules/wasmoon/executor/dispatch.mbt) uses
local slots, literals, branch depths and an i32 accumulator. It fuses
non-trapping chains of local reads and immediates through the final optional
write. Operands that outlive a write remain on the value stack. Loop branches
with an aligned stack restart the frame directly. Other branches use the
existing label and value transfer rules, including multi-value blocks.

The program counter counts source instructions. If a cooperative quantum
ends inside a chain or its logical stack peak may exceed a limit, the same
dispatcher executes the individual instructions. Complex operations share
the Core instruction handlers. See [interpreter limits](interpreter-execution.md).
Native 32-bit memory accesses use a checked little-endian C primitive.
The wasm implementation uses checked MoonBit byte operations.

## Promotion

A synchronous [tiering session](../modules/wasmoon/executor/tiering.mbt)
tracks each function by Store address and owning instance, including preloads
and calls during initialization. Each taken loop backedge spends one unit
of a 1,024-unit budget. Entry also spends one unit for functions with at
least 64 top-level instructions. This keeps tiny straight-line helpers
interpreted when the native call transition would dominate their work.
These thresholds are heuristics.

The next entry after exhaustion synchronously compiles, verifies and binds
[one function](../modules/wasmoon_compiler/tiering.mbt) in the live instance.
The transient image keeps the original function indices. Cold callees and
declared reference targets use the existing import bridge. A compiled caller
can reach the interpreter and trigger a later promotion. Already bound
native targets can use direct imports. Interprocedural inlining is disabled
for these images. The CLI releases them in reverse installation order.

An active frame stays in its original tier. On-stack replacement is deferred,
so a loop executed only once runs entirely in the interpreter. Repeated
transitions and synchronous compilation can cost more than eager compilation.
Use `--engine jit` for long single calls, cached native throughput, DWARF,
trap dumps and compilation reports. Use `-D logging` to see promotions.
