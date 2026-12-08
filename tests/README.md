# Owned regression inputs

This directory contains Wasmoon's own regression inputs. Module-local MoonBit
tests remain with their owning packages. Imported test corpora live under
[`upstream/`](upstream/README.md), with their existing manifests, licenses and
runners.

| Directory | Contents | Runner |
| --- | --- | --- |
| `core/` | Core execution WAST regressions and standalone arithmetic fixtures | `moonx scripts/run_all_wast.mbtx --dir tests/core --rec` |
| `wasi/p1/` | Preview 1 WAST regressions, CLI smoke suite and auxiliary fixtures | See [`wasi/p1/README.md`](wasi/p1/README.md) |

Run these commands from the repository root with current Wasmoon binaries.
The Core runner executes both interpreter and JIT modes.
