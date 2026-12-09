# Upstream test corpora

Imported corpora are grouped by source. Wasmoon's own regressions live in
`tests/core`, `tests/wasi` and [the MoonBit WASI Preview 1 suite](../wasi-p1/README.md).

| Directory | Former location | Entry point from the repository root |
| --- | --- | --- |
| `core-spec/` | `spec/` | `moonx scripts/run_all_wast.mbtx --rec` |
| `wasmtime/misc/` | `wasm-tests/wasmtime/` | `moonx scripts/run_wasmtime_misc.mbtx --check`, then the same command without `--check` |

Each bundle retains its internal directory structure, licenses, source pins and
hash manifests. Relocating a
bundle does not change its test selection, assertions or execution profile.

Use each bundle's README and upstream notes for synchronization and execution
requirements. The portable
Core runner, `scripts/run_portable_core_wast.mbtx`, defaults to `core-spec/` for
both native and actual wasm execution.

Historical issue notes and evidence retain their original commands, file paths
and source revisions; the table above maps those paths to their current
locations.
