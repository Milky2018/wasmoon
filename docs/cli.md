# Wasmoon CLI

Command-line interface for the wasmoon WebAssembly runtime.

## Installation

```bash
./install.sh
```

This installs `./wasmoon` and `./wasmoon-tools` in the repository root.

## Feature controls

Use `-W` for WebAssembly proposals, `-S` for Preview 1 host settings,
`-D` for diagnostics, `-O` for optimization profiles and `-C` for code
generation in `explore`. Ask the subcommand for its supported keys.

```sh
./wasmoon run -W help
./wasmoon run -S help
./wasmoon run -W gc=n,simd=n -S cli=n --invoke add --arg 2 --arg 3 examples/add.wat
./wasmoon run -D debug-info,logging examples/hello_wasi.wat
./wasmoon-tools validate -W gc=n examples/add.wat
```

Replace standalone `-W` with `-D debug-info` and standalone `-D` or `--debug`
with `-D logging`. See the [migration table](feature-control.md#migration)
for retained aliases.

Explicit settings override the Core baseline. For example,
`-W all-proposals=n,gc=y` also enables function references and reference types.
Explicitly disabling either prerequisite conflicts with that request. See the
[dependency table](feature-control.md#core-feature-policy) and
[diagnostic examples](feature-control.md#reading-a-diagnostic).

## Commands

### Run WebAssembly

```bash
./wasmoon run <file.wasm|file.wat> [args...]
```

Execute a WebAssembly module. Supports both binary (.wasm) and text (.wat) formats.

Options:
- `--no-jit`: Run in interpreter-only mode (disable JIT)

### Run WAST Tests

```bash
./wasmoon test <file.wast>
```

Execute a WAST (WebAssembly Script Test) file. WAST files contain test assertions for WebAssembly modules.

Options:
- `--no-jit`: Run tests in interpreter-only mode

Example:
```bash
./wasmoon test tests/upstream/core-spec/i32.wast
```

### Run a WASI Component Command

```bash
./wasmoon component command.component.wasm --run
```

The command must export the pinned `wasi:cli/run` interface from either
Preview 2 `0.2.11` or Preview 3 `0.3.0`. Components are
validated before instantiation.

Core functions use JIT compilation by default when their component call graph
can enter native code safely. Use `--no-jit` to force interpreter execution:

```bash
./wasmoon component command.component.wasm --run --no-jit
```

For HTTP commands, `--run --http -D logging` writes client completion and
transport-failure diagnostics to stderr, including the exchange phase and
the original host error before conversion to the WASI HTTP error code.

Filesystem and network authority are denied by default. Grant only the
capabilities the command requires:

```bash
./wasmoon component command.component.wasm --run \
  --arg input.txt \
  --env LANG=C \
  --dir /srv/data::/data \
  --network loopback
```

`--network` accepts `deny`, `loopback`, or `all`. Standard input, output, and
error are inherited by command execution.

Commands that also import WASI HTTP can opt in with `--http`:

```bash
./wasmoon component command.component.wasm --run --http --network loopback
```

HTTP types and client imports share the command's resource tables. This path
is experimental: concurrent HTTP and native WASI socket/stdin waits need the
reactor integration tracked in [ISS-572](https://github.com/Milky2018/wasmoon/blob/35b1d7930daa268d17d7438604fdde44829f2e37/issues/ISS-572.md). The HTTP service
world uses its own integrated async driver.

Stable import versions use semver-compatible tracks with structural validation;
exact registrations win. Prerelease and build-metadata names require exact
registration. This allows Preview 2 `0.2.4` dependencies to use the pinned
`0.2.11` host without duplicating resource types.

Guest exit codes are preserved. Component initialization and runtime errors use
status 125 and a diagnostic (stderr for text, stdout for JSON), so a startup
failure cannot masquerade as a guest's expected status 1. A guest may itself
exit 125; the diagnostic distinguishes that case.

`serve --env NAME=VALUE` supplies guest environment variables, including those
used by external HTTP service tests. The listening address is reported on stderr.

### Run Component Model Tests

```bash
./wasmoon component-test examples/component-model/01-hello-component.wast
./wasmoon-tools json-from-wast examples/component-model/01-hello-component.wast -o component-tests.json
./wasmoon component-test component-tests.json
```

The exported JSON contains the component inputs and commands in script order. It can be moved or replayed without the WAST source or companion files. Omit `-o` to write it to stdout.

The component test harness enables JIT execution by default. Pass
`--no-jit` to run the same script through the interpreter.

### Explore Compilation

```bash
./wasmoon explore <file.wasm|file.wat> [--invoke <export>] [--func <index>] [--stage <stage>] [--target <target>]
```

`explore` compiles a fresh module without consulting the JIT cache, loading
imports, linking, or executing code. The default target is `host` and uses the
same optional CPU features as the JIT. Select `x64` or `aarch64` to inspect a
specific backend. Cross-compilation uses the baseline CPU for that architecture.

- `--invoke NAME` uses the same reachable functions as `run --invoke NAME`,
  including initialization roots. Omit it to compile all defined functions.
- `--func INDEX` limits the report to one absolute function index, counting
  imports. It leaves compilation order and reachability unchanged. If native
  lowering fails for another function, `explore` continues collecting the
  requested diagnostics and exits with a nonzero status.
- `--formbt` applies the MoonBit profile.
- `--open-store` disables private table specialization in either profile,
  matching a main module with preloads or an embedder that can modify tables.
- `--enable-cancellation` inserts cancellation safepoints.
- `--canonicalize-nans` enables arithmetic NaN canonicalization.
- `--memory-max PAGES` supplies the bound maximum for memory 0 when its
  imported limit differs from the declaration. It accepts unsigned 32-bit page
  counts (0 through 4294967295).

Stages:
- `source`: Function source text
- `milkir`: MilkIR SSA before optimization (`ir` is retained as a CLI alias)
- `opt-milkir`: Optimized MilkIR (`opt-ir` is retained as a CLI alias)
- `vcode`: Selected target VCode before register allocation
- `allocated-vcode`: Target VCode after allocation materialization
- `code-object`: Verified unlinked code object and metadata
- `mc`: Unlinked machine code in hexadecimal, before relocation

Example:
```bash
./wasmoon explore test.wat \
  --stage milkir --stage opt-milkir --stage vcode \
  --stage allocated-vcode --stage code-object --stage mc
```

Cross-inspect the AMD64 backend from an AArch64 host:
```bash
./wasmoon explore test.wat --target x64 --stage allocated-vcode --stage mc
```

### Disassemble

```bash
./wasmoon disasm <file.wasm>
```

Disassemble a binary WebAssembly file to text format.

## Examples

### Running a Simple Module

```wat
;; hello.wat
(module
  (func (export "add") (param i32 i32) (result i32)
    local.get 0
    local.get 1
    i32.add))
```

```bash
./wasmoon run hello.wat
```

### Running WAST Tests

```bash
# Run a single test file
./wasmoon test tests/upstream/core-spec/i32.wast

# Run all tests
moonx scripts/run_all_wast.mbtx

# Run without JIT (interpreter only)
./wasmoon test --no-jit tests/upstream/core-spec/i32.wast
```

### Debugging JIT Output

```bash
# View IR for a function
./wasmoon explore mymodule.wat --stage milkir

# View generated machine code
./wasmoon explore mymodule.wat --stage mc

# View full pipeline
./wasmoon explore mymodule.wat \
  --stage milkir --stage opt-milkir --stage vcode \
  --stage allocated-vcode --stage code-object --stage mc
```

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | General error |
| 2 | Invalid CLI option, value or combination |
| 134 | Crash (use lldb to debug) |

## Debugging Crashes

If wasmoon crashes with an unusual exit code (e.g., 134):

```bash
lldb -- ./wasmoon test path/to/test.wast
(lldb) run
# After crash:
(lldb) bt    # Show stack trace
(lldb) frame select 0
(lldb) register read
```

See [compile-time metrics](compile-metrics.md) for compiler timing and allocation counters.
