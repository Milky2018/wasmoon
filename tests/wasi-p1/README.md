# WASI Preview 1 guest programs

These 58 MoonBit programs exercise the WASI Preview 1 ABI through Wasmoon's
interpreter and JIT. They are ported from the [Wasmtime 49.0.1 guest tests](https://github.com/bytecodealliance/wasmtime/tree/46c23a87dac1465986a8ad53ba6a7ae49372857b/crates/test-programs/src/bin).

Each directory in `programs/` builds one executable. The shared `guest/`
package declares the WASI imports, encodes guest-memory structures and provides
helpers for preopened directories, file descriptors, polling and I/O.
The module's preferred target is linear-memory Wasm.

## Running

From the repository root:

```sh
./install.sh
moonx scripts/run_wasmtime_p1.mbtx --profile capabilities
moonx scripts/run_wasmtime_p1.mbtx --list
moonx scripts/run_wasmtime_p1.mbtx --check
moonx scripts/run_wasmtime_p1.mbtx --filter 'p1_poll*' --mode interp
```

The runner discovers program packages by name and builds the selected guests
with MoonBit before running them. The default `--mode both` runs the same
build output with `interp` and `tiered`. Use `--mode eager` to test eager compilation.
`--check` builds every guest. `--list` lists the selection without building.
To run the same guest with an independent Wasmtime CLI, use
`--mode wasmtime --wasmtime /path/to/wasmtime`.

## Profiles

The runner passes the selected profile in the guest's `P1_PROFILE` environment
variable. All profiles use the same MoonBit sources.

- `upstream` (default) uses Wasmtime's original requested rights and errno
  expectations. Its filesystem tests expose differences from Wasmoon's legacy
  Preview 1 rights semantics.
- `explicit-rights` requests the rights needed by each operation and checks for
  `NOTCAPABLE` on denied I/O, including its effects on file data and cursors.
  See the [rights contract](../../docs/wasip1-rights.md).
- `capabilities` is the CI profile. It also checks that allocation extends a file
  and that a descriptor opened with `SYNC` reports that flag.

## Host fixtures and results

Each run gets a fresh scratch directory. Read-only tests get a second preopen
with a known file and the runner checks the resulting directory contents.
The independent Wasmtime CLI cannot configure these per-preopen permissions.
Terminal tests use a PTY or Windows console. The stdin polling guest runs once
with EOF and once with an open pipe. The stdout stress test checks all 130,000
output bytes. The reference CLI runs the hostcall-fuel guest with a 1,000-unit
budget. Wasmoon reports it as inapplicable because the limit is specific to
Wasmtime.

Use `--output DIR` for failed cases’ stdout and stderr and a JSON report with the
selected profile, engine and guest hashes, outcomes and exit codes.
Compatibility failures remain visible in the report and fail the command.

[Upstream license](LICENSE)
