# Wasmoon CLI

Command-line interface for the wasmoon WebAssembly runtime.

## Installation

```bash
./install.sh
```

Run this from the checkout root. All commands below use the two local binaries.
For [registry installation](../modules/wasmoon/README.mbt.md#installation) check
[release differences](support.md#source-and-release) before using main-only options.

## Feature controls

Use `-W` for WebAssembly proposals, `-S` for Preview 1 host settings and
`-D` for diagnostics. Ask the subcommand for its supported keys.
Use `--formbt` to tune the JIT for MoonBit-generated Wasm. On execution commands
(`run`, `test`, `component`, `component-test` and `serve`), this option works
with `--engine tiered` and `--engine eager`, and conflicts with `--engine interp`
(`--no-jit`) and `--engine nova` (exit code 2).

```sh
./wasmoon run -W help
./wasmoon run -S help
./wasmoon run -W gc=n,simd=n -S cli=n --invoke add --arg 2 --arg 3 examples/add.wat
./wasmoon run --engine eager -D debug-info,logging examples/hello_wasi.wat
./wasmoon-tools validate -W gc=n examples/add.wat
```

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
- `--engine tiered` (default) reuses cached JIT code when available.
  Otherwise it starts with [Nova](nova.md) and promotes hot functions and loops.
- `--engine eager` uses the optimizing compiler up front on a cache miss.
- `--engine nova` compiles functions on first call without promotion.
- `--engine interp` runs the interpreter.
- `--explore-output FILE` saves an [interactive JIT report](#capturing-a-run).
  This option and enabled `debug-info` and `dump-on-trap` switches
  require `--engine eager`. All engines accept `-D logging`.
- `--apply-priority` requests higher scheduling priority for this run on
  macOS, Linux and Windows. It is off by default. Use `-D logging` to check
  whether the OS accepted all, some or none of the requests. A denial does
  not stop execution.

### Run WAST Tests

```bash
./wasmoon test <file.wast>
```

Execute a WAST (WebAssembly Script Test) file. WAST files contain test assertions for WebAssembly modules.

Options:
- `--engine` selects `tiered` (default), `eager`, `nova` or `interp`.
  Tiered WAST tests use a budget of one to exercise OSR on the first backedge.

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

Core functions default to `--engine tiered` (also accepting `eager`, `nova` or
`interp`) when their component call graph can enter native code safely. Use
`--engine interp` (or `--no-jit`) to force interpreter execution:

```bash
./wasmoon component command.component.wasm --run --engine interp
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

HTTP types and client imports share the command's resource tables. The CLI
[installs the shared event loop](../modules/wasmoon/cmd/wasmoon/main.mbt)
for HTTP commands and servers. Embedders combining HTTP with native WASI waits
must [install it before async starts](../modules/wasmoon/async_native/README.mbt.md).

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

The component test harness defaults to `--engine tiered` (also accepting
`eager`, `nova` or `interp`). Pass `--engine interp` (or `--no-jit`) to run the
same script through the interpreter.

### Explore Compilation

```bash
./wasmoon explore examples/algorithms/onetimeauth.wasm
./wasmoon explore examples/algorithms/onetimeauth.wasm --func 50 -s milkir -s opt-milkir
./wasmoon explore examples/add.wat --entry add --func add --target x64 -s asm
./wasmoon explore examples/algorithms/onetimeauth.wasm --html -o report.html
./wasmoon run --engine eager examples/add.wat --invoke add --arg 5 --arg 3 --explore-output run.html
```

Use `explore` to compile offline without loading imports, linking, executing
guest code or using the JIT cache. By default it prints the target, required
CPU features, compilation options, function counts, total native bytes and
the ten largest bodies. Wasm size is the re-encoded binary body including
locals and the final `end`, excluding the size prefix. The ratio divides
native bytes by Wasm bytes. Use `-o FILE` to save text instead of printing it.

- `--entry EXPORT` compiles functions reachable from this export and
  initialization roots. Omit it to compile all definitions.
- `--func INDEX|NAME` filters the report only. Absolute decimal indices count
  imported functions, which have no body to display. A name can be a debug
  name, export alias or generated function label. Use the index to resolve
  an ambiguous name. A body outside the compilation is an error. If lowering
  fails elsewhere, the compiler still collects later diagnostics and the
  command exits with a nonzero status.
- `--target host` uses the host JIT feature policy. Select `x64` or
  `aarch64` to inspect a specific backend. Cross-compilation uses its
  baseline CPU.
- `--html` writes a self-contained report next to the input by default.
  Override the path with `-o FILE`. Search and sort functions, bookmark
  `#func-INDEX`, switch stages, compare MilkIR lines before and after
  optimization, or inspect object metadata. For binary input, hover over
  a mapped line to highlight matching Wasm byte offsets and click to align
  the panes. Text input has no binary offsets. Some instructions, such as
  prologues, have no source mapping.

#### Selecting stages

Repeat `-s STAGE` or `--stage STAGE` to request specific stages in text or
HTML. HTML includes all available stages by default. Use `--stage all` to
require the full set explicitly. Large reports can be narrowed with `--func`.

| Stage | Contents |
| --- | --- |
| `source` | WAT reconstructed from the module |
| `milkir`, `opt-milkir` | SSA before and after optimization |
| `vcode`, `allocated-vcode` | Selected target instructions before and after register allocation |
| `code-object` | Verified unlinked object, relocations, source sites, traps, safepoints and unwind information |
| `asm` | Native instructions with function-relative addresses and bytes |
| `mc` | Unlinked machine code in hexadecimal |

Assembly shows bytes before relocation. Call targets may still be placeholders.
Wasmoon decodes the emitted x64 and AArch64 instructions directly, including
when inspecting the other architecture. No external disassembler is required.
Inline x64 trap payloads, jump tables and constant pools appear as data
directives (`.short`, `.long` and `.quad`). The decoders cover the instructions
emitted by the backends. An unknown or truncated encoding reports its function
index and byte offset and causes a nonzero exit.

#### Capturing a run

`run --engine eager --explore-output FILE` records the main module's fresh JIT compilation
with the actual entry, preload bindings and memory limits. It bypasses cache
reads and writes and produces the HTML file before invoking the requested
export. Program output remains on stdout. A later trap leaves the report
available. The main module compiles before its start function runs. A preload
failure can prevent report creation. This command executes the program.

To model an embedding offline, use `--formbt` for the MoonBit profile.
In either profile, `--open-store` disables private table specialization
when other modules can access tables, as with `run --preload`.
`--memory-max PAGES` supplies the bound maximum of memory
0 in unsigned 32-bit pages (0 through 4294967295). `--enable-cancellation`
adds cancellation safepoints and `-W nan-canonicalization` enables arithmetic
NaN canonicalization.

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
./wasmoon run hello.wat --invoke add --arg 5 --arg 3
```

### Running WAST Tests

```bash
# Run a single test file
./wasmoon test tests/upstream/core-spec/i32.wast

# Include subdirectories of the checked-in Core suite
moonx scripts/run_all_wast.mbtx --rec

# Run without JIT (interpreter only)
./wasmoon test --engine interp tests/upstream/core-spec/i32.wast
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
| 125 | Component initialization or runtime failure, or a guest exit with this status |

Guest programs can return their own exit codes. Check the diagnostic before
interpreting a status as a CLI error.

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
