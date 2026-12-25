# Compile-Time Metrics

This document defines the machine-readable compile-time metrics used by Wasmoon
performance work, and how to capture reproducible baselines.

## Goals

- Track compile-time behavior at module, function, and pass granularity.
- Provide a stable JSON schema that CI and local scripts can consume.
- Keep runtime overhead negligible unless metrics are explicitly enabled.

## Enabling Metrics

Metrics are opt-in via environment variables:

- `WASMOON_PERF_METRICS=1`
  - Enables metrics collection in the JIT compile pipeline.
  - Bypasses the run JIT cache so every report describes an actual compilation.
- `WASMOON_PERF_METRICS_DETAIL=1`
  - Adds per-pass optimization, compiler subphase, and register-allocation
    details.
- `WASMOON_PERF_METRICS_FILE=<path>`
  - Optional output file path.
  - Default: `wasmoon-perf-metrics.json`.

Example:

```bash
WASMOON_PERF_METRICS=1 WASMOON_PERF_METRICS_FILE="${TMPDIR:-/tmp}/wasmoon-perf-metrics.json" \
  ./wasmoon test --engine eager tests/upstream/core-spec/f32.wast
```

## Collected Data

The compiler collects metrics synchronously. The CLI writes the report from its
async command handler. Embedders using the synchronous compile API can retrieve
the JSON with `@perf.export_json()` from `Milky2018/wasmoon_compiler/perf`.

### Module-level fields

- `schema_version` (version 8 omits per-function optimization levels)
- `expected_functions`
- `module_compile_us`
- `compile_subphases[]` for module preparation when detailed metrics are
  enabled. Each entry names `parent: "module"`; the derived
  `module_orchestration` entry closes the difference between module time,
  preparation, and complete function jobs.
- `functions[]`

### Per-function fields

- Identity:
  - `func_idx`, `func_name`
- IR size:
  - `ir_insts_before`, `ir_insts_after`
- Detailed aggregate:
  - `function_compile_us`: complete serial function-job time, used to derive
    orchestration work outside the named compiler stages.
- Stage time:
  - `optimize_us`: MilkIR optimization.
  - `lower_us`: streaming MilkIR-to-native-target construction, including
    embedding ABI elaboration and instruction selection.
  - `target_lower_us`: selected-VCode verification and sealing after streaming
    construction completes.
  - `regalloc_us`: production VCode register allocation.
  - `frame_plan_us`: target frame planning.
  - `emit_us`: final code-object emission.
- Codegen pressure indicators:
  - `code_size`
  - `spill_slots`, `spills`, `reloads`, `reg_moves`, `spill_to_spill`
- Pass list:
  - `compile_subphases[]` when detailed metrics are enabled. This attributes
    frontend translation, semantic validation/construction/cleanup sealing,
    embedding ABI and target-context preparation, streamed target construction,
    selected-VCode validation or trusted sealing, flat allocation-input
    normalization, generic allocation input validation, and artifact packaging.
    Detailed external validation further splits into common and ISA phases
    under `target_vcode_validation`. The `parent` field identifies
    whether a subphase reconciles against `function_compile_us`, `lower_us`, or
    `target_lower_us`; derived `semantic_orchestration`,
    `target_orchestration`, and `function_orchestration` entries close observer
    and function-level remainders. `regalloc_orchestration` performs the same
    reconciliation for `regalloc_phases[]`.
  - `ir_passes[]`
  - `regalloc_phases[]` when detailed metrics are enabled.

All microsecond fields use JSON strings because their in-memory type is `Int64`.
For sequential compilation, the sum of per-function stage times is an attributed
lower bound on `module_compile_us`; frontend translation, manifest construction,
and orchestration account for the remainder and must not be double-counted into
one of the target stages.

Producers record these top-level fields through `FunctionCompileStage`, and the
`TargetCompileEvent` observer maps events to that enum with an exhaustive match.
String names exist only in the exported JSON schema and in the open-ended
`regalloc_phases` detail list; an unknown top-level stage cannot be silently
ignored.

Allocation counters describe the final VCode allocation. Edge transfers are
classified by their source and destination: register-to-stack is a spill,
stack-to-register is a reload, register-to-register is a register move, and
stack-to-stack is `spill_to_spill`.

### Per-pass fields (`ir_passes[]`)

- `name`
- `duration_us`
- `before_insts`, `after_insts`, `changed`
- Optional acyclic-rewrite stats:
  - `rewrite_attempts`: MilkIR instructions dispatched to the direct rewriter
  - `rewrite_apps`: successful local rewrites
  - `rewrite_created_insts`: new MilkIR instructions created by rewrites
- Optional bounded-work stats:
  - `work_done`, `budget_exhausted`
  - For `acyclic_optimize`, these describe the bounded precise-memory prefix;
    direct rewrites and cheap value numbering still visit the complete
    reachable dominator tree.

## Capturing compile metrics

Set `WASMOON_PERF_METRICS=1` and `WASMOON_PERF_METRICS_FILE=<path>` on the Wasmoon invocation to capture a workload.

## Notes

- Metrics collection is designed to be side-effect free when disabled.
- Pass-level counters are recorded in `modules/milkir/optimize/driver.mbt`.
- Acyclic rewrite/GVN aggregate stats are emitted through the optional metrics
  sink in `modules/milkir/optimize/metrics.mbt`; embeddings install the sink
  through `@optimize.install_optimization_metrics_sink(...)`.

## Algorithm Corpus Benchmark

Run `moonx scripts/benchmark_algorithms_parity.mbtx` to compare Wasmoon
(`--engine tiered`) with Wasmtime (serial compilation). Each engine runs
each workload once with its own empty cache. The JIT report covers complete
images only, so a cold Tiered run reports both `freshly_compiled` and
`cache_hit` as false even when it promotes hot functions.

## Cold CLI attribution

`WASMOON_RUN_METRICS_FILE=<path>` enables separate, lightweight command-phase
metrics for core `wasmoon run`. Unlike `WASMOON_PERF_METRICS`, it does **not**
bypass or otherwise alter cache policy. It records a disjoint partition from
entry into `run_with_options` to its return. Argument parsing, executable
startup, report serialization and some final destruction are outside this
interval. Schema version 2 moves preload validation into `read_and_parse`
and records host setup after main validation.
The `phases_us` values sum to `command_us` (both use integer microseconds encoded
as JSON strings). Failed and interpreter runs can have partial phase sets;
consumers must not accept those as complete cold JIT measurements.
The `native_gc_heap` and `wasip1` booleans report whether the shared Store
created a native heap and whether the command selected the Preview 1 host.

The `read_and_parse` phase includes argument preparation and loading and
validating preloads. The `validate` phase covers the main module.
`host_setup_and_preloads` runs next and includes binding the requested
host imports, instantiating preloads and compiling their exports.

Use `--engine eager` for full-module compilation measurements. The default
Tiered engine can compile functions during instantiation and invocation.
The `compile` phase contains fresh artifact construction, including final
compiler preparation/packaging. `artifact_verify` is separate. Cache hits omit
`compile`; cache deserialization/verification is included in
`jit_plan_and_cache_lookup`. `instantiate_including_start` includes any Wasm
start function, while `invoke_including_hostcalls` measures the requested export
including its host calls and invocation machinery. Thus neither field is a
claim of pure guest CPU time. A trapped invocation also closes its timing phase.
