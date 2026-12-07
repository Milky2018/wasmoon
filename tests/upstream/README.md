# Upstream test corpora

Imported corpora are grouped by source. Wasmoon's own regressions live in
`tests/core`, `tests/component`, `tests/wasi` and [the MoonBit WASI Preview 1 suite](../wasi-p1/README.md).

| Directory | Former location | Entry point from the repository root |
| --- | --- | --- |
| `core-spec/` | `spec/` | `moonx scripts/run_all_wast.mbtx --rec` |
| `component-model/` | `component-spec/` | `moonx scripts/check_component_snapshot.mbtx`, then `moonx scripts/run_component_wast.mbtx --suite stable-0.2` (also `async-0.3` and `future-gated`) |
| `wasmtime/misc/` | `wasm-tests/wasmtime/` | `moonx scripts/run_wasmtime_misc.mbtx --check`, then the same command without `--check` |

Each bundle retains its internal directory structure, licenses, source pins and
hash manifests. The Component Model bundle keeps imported `upstream/` files separate
from local `corrections/` and suite classifications in `suites/`. Relocating a
bundle does not change its test selection, assertions or execution profile.

Use each bundle's README and upstream notes for synchronization and execution
requirements. Component execution requires wasm-tools 1.254.0. The portable
Core runner, `scripts/run_portable_core_wast.mbtx`, defaults to `core-spec/` for
both native and actual wasm execution.

Historical issue notes and evidence retain their original commands, file paths
and source revisions; the table above maps those paths to their current
locations.
