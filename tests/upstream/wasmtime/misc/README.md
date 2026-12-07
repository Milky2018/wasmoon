# Wasmtime misc_testsuite

Complete snapshot of `tests/misc_testsuite` at Wasmtime 49.0.1 commit
[`46c23a87dac1465986a8ad53ba6a7ae49372857b`](https://github.com/bytecodealliance/wasmtime/tree/46c23a87dac1465986a8ad53ba6a7ae49372857b/tests/misc_testsuite),
the same revision as the local P1 corpus. All 382 WAST scripts and four WAT
auxiliary inputs are retained byte-for-byte. Nine license/host-reference files
bring the hashed inventory to 395 files. The four WAT inputs are retained but
are not standalone WAST trials, matching upstream test discovery.

## Running

The component lane uses the [wasm-tools 1.254.0 release binary](https://github.com/bytecodealliance/wasm-tools/releases/tag/v1.254.0) on PATH. Run from the repository root.

```sh
./install.sh
moonx scripts/run_wasmtime_misc.mbtx --check
moonx scripts/run_wasmtime_misc.mbtx --list
moonx scripts/run_wasmtime_misc.mbtx
moonx scripts/run_wasmtime_misc.mbtx --lane core --mode jit
moonx scripts/run_wasmtime_misc.mbtx --filter 'gc/*' --mode interp
moonx scripts/run_wasmtime_misc.mbtx --filter add.wast --filter div-rem.wast
moonx scripts/run_wasmtime_misc.mbtx --output tmp/misc-results --timeout 60
```

The default selects every WAST script and both execution modes. Filters match
suite-relative paths and can be repeated. The refreshed 49.0.1 acceptance runs all scripts on both engines; see
`docs/upstream-wasmtime-49.md` for current evidence. The runner does not download or rewrite tests.

Each file/mode gets its own subprocess, logs and fresh JIT cache. A 30-second
file timeout kills the worker process group. Component tools remain in the
worker's process group so they cannot outlive its timeout. Partial reports are
saved after every trial. Output directories must be new or empty.

Reports include upstream and snapshot identity, source hashes, host-contract
manifest hash, engine hash/version, tool versions, original `;;!` configuration,
commands, exit codes, counts, logs and available JIT compilation traces.

## Execution contracts

Core scripts execute unchanged through `wasmoon test --wasmtime-validation`,
with `--no-jit` in the interpreter lane. This explicit profile mirrors Wasmtime's
`assert_invalid` build acceptance: after successful parsing and Core validation,
it also checks the typed GC/continuation storage build restriction and its
expected diagnostic. Ordinary WAST and the portable conformance runner retain
strict Core-invalidity semantics; parse errors, unrelated runtime errors and
successful builds cannot satisfy this compatibility check. Reports record the
`wasmtime-engine-build` validation profile. The pinned upstream
[WAST adapter](https://github.com/bytecodealliance/wasmtime/blob/46c23a87dac1465986a8ad53ba6a7ae49372857b/crates/wast/src/wast.rs#L707-L722)
checks module build failure for this directive; it does not restrict rejection
to the Core validation phase. The runner enables `WASMOON_WAST_REGISTER_NAMED_MODULES=1`
to reproduce Wasmtime's automatic registration of named modules for imports.
Ordinary WAST execution keeps explicit `register` semantics by default. Reports
record this compatibility setting. Bare `invoke` commands must complete without
trapping, and indexed `ref.func` expectations compare function identity.

Component scripts use the existing `run_component_wast.py`
adapter, including its WAST-to-JSON conversion, validation and runtime harness;
they require `wasmoon-tools` and exactly wasm-tools 1.254.0. Component results
therefore measure that adapter's coverage as well as Wasmoon's runtime.

Leading `;;!` TOML configuration is parsed with upstream's leading-lines rule
and retained in each trial. Wasmoon runs its available proposal set; this does
not reproduce Wasmtime's compiler, GC collector, pooling allocator or feature
configuration matrix. Explicit missing host contracts are listed per file in
[HOST_CONTRACTS.json](HOST_CONTRACTS.json):

- The `wasmtime.gc` import performs a real collection on the active guest heap,
  retaining Store roots, interpreter host-call leases, active native invocation
  chains and parked continuations. `wasmtime.set-max-table-capacity` limits the
  shared concurrent resource slot pool; cancellation and drop return slots,
  and growth beyond the configured capacity traps.
- `bulk_memory = false` is forwarded to `wasmoon test --no-bulk-memory` and
  enforced by core validation, including WAST assertion modules. Active table64
  elements and reference-types table operations remain enabled.
- `component_model_implements = false` is forwarded to the component validator
  and runtime through `--no-component-implements`.
- `nan_canonicalization = true` enables `--canonicalize-nans`. Scalar and SIMD
  arithmetic results are canonicalized before guest consumers observe their
  bits; constants, loads, and sign-only operations retain their payloads.
- Upstream `hogs_memory` tests are separately `deferred` by default. Use
  `--include-high-memory` on a suitable host to execute them. This is a resource
  policy, not a declaration that those tests pass or are unsupported.

Other parse, validation, instantiation, assertion and adapter failures remain
failures, including unsupported syntax encountered during execution. The host
contract manifest is not an expected-failure list; do not add failing filenames
without identifying an actual missing host contract.

Verdicts are explicit:

| Status | Meaning |
| --- | --- |
| `pass` | Successful exit, positive passing tally, no failed or skipped checks |
| `script_only` | Successful core module/register/invoke script with no assertion commands; counted separately |
| `fail` | Guest, parser, adapter, status/tally mismatch, skipped checks or missing result |
| `timeout` | Trial exceeded its wall-clock limit |
| `unsupported` | Explicit missing host configuration/import contract |
| `deferred` | High-memory trial not opted into |
| `harness_error` | Launcher/setup failure |

An empty or excluded-only selection never passes. Exit codes are 0 for successful
executed trials, 1 for failures/timeouts or no successful executions, and 2 for
harness errors. Command tallies are not file counts and may include checks from
partially failing files. `script_only` does not add any passing assertions.

## Initial results

The [historical result inventory](INITIAL_RESULTS.json) records macOS ARM64,
Wasmoon runtime `ebd11ae2`, wasm-tools 1.254.0 and the exact engine/source hashes.
The runner never reads this baseline or accepts its failures as expected.

| Mode | Files with passing checks | Script-only completed | Failed | Unsupported | Deferred | Timeout |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Interpreter | 181 | 27 | 130 | 36 | 8 | 0 |
| JIT | 181 | 27 | 130 | 36 | 8 | 0 |

Each mode runs 284 core and 98 component scripts. The core lane has 127 passing
scripts with passing checks, 27 script-only completions and 92 failures; the
component lane has 54 passes and 38 failures. Equal aggregate counts do not mean
identical failures: for example, `call_indirect.wast` passes in the interpreter
but fails JIT indirect-call type checks. These results identify gaps in both the
runtime and test adapters; they are not a claim of complete Wasm conformance or
an execution of Wasmtime's own compiler matrix. Linux has not been run locally.

The regular platform workflow checks the source inventory and runs six explicit
smoke scripts in both modes, covering arithmetic, function references, GC array
copy, a script-only element operation and component aliases. The separate
`Wasmtime misc testsuite` workflow runs the full selection on Linux and macOS
and uploads reports even when tests fail. Neither workflow masks failures.

## Updating

Copy the entire upstream directory and the nine reference/license files listed
in `SNAPSHOT.json` from one exact commit. Refresh the complete file inventory and
SHA-256 hashes, re-audit `;;!` options and `HOST_CONTRACTS.json`, then run the
snapshot tests and both execution lanes. Keep old observations explicitly
historical. Do not modify tests or hashes to make an assertion pass.

License: [Apache-2.0 WITH LLVM-exception](upstream/LICENSE).
