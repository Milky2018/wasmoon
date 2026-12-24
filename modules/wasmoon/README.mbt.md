# Wasmoon

A WebAssembly runtime written in MoonBit with JIT compilation support.

> **Warning**: This project is primarily developed with AI assistance and has not been thoroughly audited. **Do not use in production or security-sensitive environments.**

> **Note**: JIT optimization is actively improving. Performance depends on workload and platform; benchmark your target programs for an accurate comparison.

This README follows [main](https://github.com/Milky2018/wasmoon/blob/main/docs/support.md). Check the [published package](https://mooncakes.io/docs/Milky2018/wasmoon) for release APIs. A matching version string alone does not establish JIT cache compatibility.

## Features

- **JIT Compiler**: AArch64 and amd64 native code generation with SSA-based IR
- **Interpreter**: Core execution via `--engine interp`; `Milky2018/wasmoon` (`native+wasm`) also supports portable Core execution on the MoonBit `wasm` target under `moonrun`
- **Async host functions**: Suspend interpreter continuations or JIT native fibers without blocking the host thread
- **WAT/WASM Parser**: Parse both text and binary formats
- **WASI Preview 1 Support**: File I/O, environment variables, command-line arguments
- **GC Proposal Support**: i31/struct/array/ref operations in interpreter and JIT
- **Component Model**: Component parser, validator, runtime, and stable WIT-shaped facade
- **WASI HTTP 0.3**: Streaming HTTP/HTTPS client, service and middleware worlds; `wasmoon serve` with interpreter or JIT
- **WASI Components**: Preview 2 and WASI 0.3 hosts with native Component Async JIT on macOS AArch64, Linux AMD64 and Windows AMD64 (Clang/MSVC)

See the [portable interpreter guide](https://github.com/Milky2018/wasmoon/blob/main/docs/portable-interpreter.md) for wasm embedding and host requirements.

## Requirements

- Required:
  - `moon`
- Optional:
  - `wasmtime` (required for the [Algorithm Corpus Benchmark](https://github.com/Milky2018/wasmoon/blob/main/docs/compile-metrics.md#algorithm-corpus-benchmark))

## Installation

### Path A: Global install from Mooncakes

These commands select the latest published release. Append `@0.26.0` to each package path to install that specific version.

```bash
moon install Milky2018/wasmoon/cmd/wasmoon
moon install Milky2018/wasmoon/cmd/wasmoon-tools
```

Verify binaries are on `PATH`:

```bash
wasmoon --help
wasmoon-tools --help
```

By default these commands install binaries to `~/.moon/bin/` as:

- `wasmoon` (runtime CLI)
- `wasmoon-tools` (utility CLI)

### Path B: Repo-local build (development)

```bash
git clone https://github.com/Milky2018/wasmoon.git
cd wasmoon
./install.sh
```

Run the examples below from the checkout root. For the local build, use
`./wasmoon` and `./wasmoon-tools` in place of the global names.

`./install.sh` uses `moon install` to build and install `./wasmoon` and
`./wasmoon-tools` in the repository root.

After code changes, re-run `./install.sh` to refresh both executables.

### Standalone disassembler (main)

Explore uses [`Milky2018/objdump/disasm`](https://github.com/Milky2018/wasmoon/blob/main/modules/objdump/disasm/README.mbt.md)
to display x64 and AArch64 machine code. To disassemble raw bytes directly,
run the standalone CLI from the repository root on a native or Wasm host.

```bash
moon run modules/objdump --target native -- -a x64 --hex '55 48 89 e5 5d c3'
moon run modules/objdump --target wasm -- -a aarch64 --hex 'c0 03 5f d6'
```

### As Library

```bash
moon add Milky2018/wasmoon
moon add Milky2018/wasm_core  # WAT parser used below
```

### Async host functions

Register an async import with `Linker::add_async_host_func`, then enter Wasm
through an async call API. Wasm observes an ordinary blocking import call, while
the host future is awaited only after the interpreter continuation or JIT native
fiber has been parked.

Inside an async function, register the import before instantiating the guest.
This excerpt assumes a Core Linker and a parsed module exporting `run`.
Import `moonbitlang/core/async` for `@async.sleep`.

```moonbit nocheck
linker.add_async_host_func(
  "host",
  "double_later",
  async fn(args) {
    @async.sleep(10)
    match args[0] {
      I32(value) => [I32(value * 2)]
      _ => raise @runtime.TypeMismatch
    }
  },
  func_type={ params: [I32], results: [I32], },
)

let instance = @executor.instantiate_with_linker_async(linker, "guest", module_)
let values = @executor.call_exported_func_async(
  linker.get_store(), instance, "run", [I32(21)],
)
```

Use `JITModuleContext::call_core_func_async` for a prepared JIT module. Calling
an async import through a synchronous entry point fails explicitly instead of
blocking the host thread. Cancelling the surrounding MoonBit task cancels the
host future and releases the parked Wasm continuation or native fiber. Async
suspension and structured host errors also propagate when JIT-compiled Wasm
calls an interpreted imported-Wasm function before reaching the async host.
Reference arguments and completed host results remain Store GC roots across
every parked or not-yet-consumed boundary.

If a module's start function can reach an async import, instantiate it with
`instantiate_with_linker_async` or
`instantiate_module_with_imports_async`. The synchronous instantiation APIs
reject that path with `AsyncHostRequiresAsyncCall`.

MoonBit async functions do not expose a synchronously pollable Future to a
synchronous native callback. Wasmoon therefore starts the host operation as a
structured child task and parks Wasm once on the first encounter, even when the
host function completes without awaiting. Subsequent waiting and resumption do
not block the host thread.

## Quick Start

With installed binaries, invoke `wasmoon` (or `./wasmoon`) directly; the `mooncram` block below runs the local CLI package from the checkout root:

```mooncram Milky2018/wasmoon
#cwd(../..)
$ moonx Milky2018/wasmoon/cmd/wasmoon run examples/hello_wasi.wat
Hello, WASI!

$ moonx Milky2018/wasmoon/cmd/wasmoon run examples/add.wat --invoke add --arg 5 --arg 3
8

$ moonx Milky2018/wasmoon/cmd/wasmoon run examples/add.wat --invoke add --arg 5 --arg 3 --engine interp
8

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W gc=n,simd=n -S cli=n examples/add.wat --invoke add --arg 5 --arg 3
8

$ moonx Milky2018/wasmoon/cmd/wasmoon run examples/hello_wasi.wat --dir . --env FOO=bar -S inherit-env
Hello, WASI!
```

Native Core `run` defaults to `--engine tiered`. It reuses cached code or
starts with [Nova](https://github.com/Milky2018/wasmoon/blob/main/docs/nova.md)
and promotes hot functions and loops to the optimizing JIT. Use
`--engine eager` for the previous default, `--engine nova` for baseline
compilation alone, or `--engine interp` for the interpreter.
Experimental stack switching requires Tiered or Eager. Strict Nova reports
the first reachable stack-switching instruction on demand.

Use `wasmoon run --apply-priority program.wasm` to request higher scheduling
priority for this CLI run. On macOS this requests foreground and interactive
QoS, on Windows above-normal process and thread priority and HighQoS, and
on Linux a utilization hint up to the existing cap and a nice level of -5.
The OS can deny individual requests. Execution continues even if none are
available. Add `-D logging` to see the result. This option can increase power
use and affect other workloads. It is off by default and does not change the
embedding API.

Both JIT profiles remove redundant signed bounds checks in
zero-based, unit-step loops over a single unshared memory. A repeated length
load can reuse the loop header's value when the address matches and no
intervening operation can change it.

For standalone modules without preloads, `run` can also turn an indirect call
into a direct call when it proves the table is private and immutable, the
slot is constant and the local target has the exact expected type. Each
profile applies its usual inlining policy to the resulting direct calls.

For MoonBit modules built with `--target wasm` (linear memory) or
`--target wasm-gc`, try `wasmoon run --formbt program.wasm`. On linear-memory
modules, the profile inlines small range checks
in loops, preserving trap behavior. It doubles the
usual budget for those calls. Loops of up to eight basic blocks keep priority.
Any remaining budget can cover range checks in nine- or ten-block loops,
and the same priority applies to single-load accessors. The
remaining scalar inlining budget can cover straight-line header writers and
numeric getters outside loops or in loops of up to ten blocks. These leaves
perform at most two ordinary loads or stores in total. Getters take one to
three arguments and only read memory. Each inlined access retains its Wasm trap
frame, entry cancellation polls are preserved, balanced RC updates cancel across
dominating non-trapping reads or merge consecutive increments, and covered tag
loads, static RC headers, and constant word store pairs fold (bounds-covered
32-bit word pairing runs by default on unshared linear memory). On Wasm-GC modules, `--formbt`
also specializes non-escaping closure and trait-adapter calls, forwards same-block
struct writes, and eliminates unused non-escaping GC struct allocations. The default
and tuned modes use separate JIT cache entries.

On AArch64, a cancellation poll saves live caller-saved registers only when
it calls the runtime. This applies in either profile when the poll has no GC
roots or stack map.

The same flag applies to `test`, `component --run`, `component --invoke`,
`component-test`, and `serve` (including middleware). Use `explore --formbt`
to inspect the tuned code. Interpreter execution ignores the profile.

Use `--dir-ro HOST_DIR::GUEST_DIR` for a read-only WASIp1 preopen; it can be
repeated and combined with `--dir`. Descendant descriptors cannot acquire
filesystem mutation rights. See [the rights contract](https://github.com/Milky2018/wasmoon/blob/main/docs/wasip1-rights.md)
for the permission boundary and embedding APIs.

The CLI binds Preview 1 only when the main module or a preload imports it.
Use `-S cli=n` to disable that host. A numeric module without managed object
types runs without a native GC heap. See the [feature controls and migration
guide](https://github.com/Milky2018/wasmoon/blob/main/docs/feature-control.md).

For detailed flags, run:

```bash
wasmoon run --help
wasmoon run -W help
wasmoon run -S help
```

## CLI Commands (concise)

```bash
# run
wasmoon run examples/add.wat --invoke add --arg 1 --arg 2
wasmoon run --help

# test
wasmoon test tests/upstream/core-spec/i32.wast
wasmoon test --help

# Inspect a module, focus on one function, or capture an actual invocation
wasmoon explore examples/add.wat
wasmoon explore examples/add.wat --func add -s milkir -s opt-milkir
wasmoon explore examples/add.wat --html -o report.html
wasmoon run --engine eager examples/add.wat --invoke add --arg 5 --arg 3 --explore-output run.html
wasmoon explore --help

# component
wasmoon component path/to/component.wasm --validate
wasmoon component path/to/component.wasm \
  --invoke 'math#increment' \
  --arg 41
wasmoon component path/to/command.component.wasm --run \
  --dir /srv/data::/data \
  --network loopback
wasmoon component path/to/command.component.wasm --run --no-jit
wasmoon component --help

# component-test
wasmoon component-test path/to/component-tests.wast
wasmoon-tools json-from-wast path/to/component-tests.wast -o path/to/component-tests.json
wasmoon component-test path/to/component-tests.json
wasmoon component-test path/to/component-tests.json --no-jit
wasmoon component-test --help

# disasm
wasmoon disasm examples/stream.wasm
wasmoon disasm examples/add.wat
wasmoon disasm --help
```

## JIT Trap Debugging

Use `-D logging` with any engine. The remaining diagnostics require `--engine eager`.

- `-D logging` enables diagnostic output.
- `-D dump-on-trap` dumps MilkIR, Target VCode and machine code on a trap.
- `-D debug-info` registers DWARF information for LLDB.
- `--explore-output FILE` records a fresh main-module JIT compilation in HTML and bypasses the cache.

Example:

```bash
wasmoon run --engine eager -D debug-info,logging,dump-on-trap examples/add.wat --invoke add --arg 5 --arg 3
```

LLDB quick recipe:

```bash
lldb -- ./wasmoon run --engine eager -D debug-info examples/add.wat --invoke add --arg 5 --arg 3
(lldb) run
(lldb) bt
```

## wasmoon-tools Usage

`wasmoon-tools` provides common validation/conversion/WIT workflows (see the executable [`wasmoon` CLI suite](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon/cmd/wasmoon/README.md) and [`wasmoon-tools` CLI suite](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon/cmd/wasmoon-tools/README.md) for full `mooncram` coverage):

```mooncram Milky2018/wasmoon
#cwd(../..)
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate examples/add.wat
examples/add.wat: valid
```

```bash
# Convert between WASM and WAT
wasmoon-tools wasm2wat examples/stream.wasm -o examples/stream.wat
wasmoon-tools wat2wasm examples/add.wat -o examples/add.wasm

# Parse WIT and print normalized text / JSON
wasmoon-tools wit path/to/foo.wit
wasmoon-tools wit path/to/foo.wit --json

# Resolve a directory package (with deps/) and emit graph
wasmoon-tools wit path/to/pkgdir
wasmoon-tools wit path/to/pkgdir --out-dir out

# Encode WIT package as component binary / text
wasmoon-tools wit path/to/foo.wit --wasm -o foo.wasm
wasmoon-tools wit path/to/foo.wit --wat > foo.wat

# Importize world flow
wasmoon-tools wit foo.wasm --importize --wat
wasmoon-tools wit path/to/pkgdir --importize-world my-world --wat

```

`wasmoon-tools wit` supports parsing and dependency resolution through `deps/`,
JSON output, component encoding and decoding, importize workflows, and tested
non-scalar and resource-related cases. Unsupported specification cases return a
diagnostic.

## License

Wasmoon is licensed under Apache-2.0. Some test suites, benchmark workloads,
and generated diagnostic artifacts are imported from third-party projects under
their own compatible licenses. See `THIRD_PARTY_NOTICES.md`.

## Selected checks from the repository root

```bash
moon check
moon test
./install.sh
moonx scripts/run_all_wast.mbtx --dir tests/upstream/core-spec --rec
```

With [`mooncram`](https://mooncakes.io/docs/moonbit-community/mooncram) installed, run the module-scoped CLI cram suites:

```bash
(cd modules/wasmoon && mooncram test --target native)
(cd modules/objdump && mooncram test)
```

The [WASI Preview 1 suite](https://github.com/Milky2018/wasmoon/blob/main/tests/wasi-p1/README.md)
contains 58 local MoonBit ports of Wasmtime 49.0.1 guests. The CI profile
uses Wasmoon-specific rights expectations and excludes Wasmtime-only hostcall
fuel from the pass count. The following command runs both engines.

```bash
moonx scripts/run_wasmtime_p1.mbtx --profile capabilities
```

The pinned [Wasmtime misc_testsuite](https://github.com/Milky2018/wasmoon/blob/main/tests/upstream/wasmtime/misc/README.md)
provides the Core Wasm regression scripts run by Wasmoon:

```bash
moonx scripts/run_wasmtime_misc.mbtx --check
moonx scripts/run_wasmtime_misc.mbtx
```

Local runs defer high-memory cases by default. CI adds `--include-high-memory`. Assertion-bearing
passes and successfully executed scripts without assertions are reported separately.
The suite is pinned to Wasmtime 49.0.1.

## Library Usage

The examples below use numeric values. Import `Milky2018/wasm_core/wat`,
`Milky2018/wasmoon/runtime` and `Milky2018/wasmoon/executor`. For reference-bearing
calls, use the [checked embedding example](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon/examples/embedding/main.mbt)
and follow the [ownership and validation rules](https://github.com/Milky2018/wasmoon/blob/main/docs/core-embedding.md).

### Calling compiled functions

Use `jit/execution.JITModuleContext::call_core_func` with `Array[Value]` for the
Store-aware entry point, or `jit.JITModule::call_with_context` with explicit
raw argument slots for low-level calls. Numeric bit-conversion traits remain
available in `wasm_core/types`.

For compilation on main, see the [portable compiler example](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon_compiler/README.mbt.md)
and the [native installer and cache contract](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon_jit/README.mbt.md#persisted-artifacts).
Only execute artifacts from a trusted producer and storage location.

### Basic Example

```moonbit check
///|
test "basic add" {
  let wat =
    #|(module
    #|  (func (export "add") (param i32 i32) (result i32)
    #|    local.get 0
    #|    local.get 1
    #|    i32.add))
  let mod = @wat.parse(wat)
  let (store, instance) = @executor.instantiate_module(mod)
  defer store.close()
  let result = @executor.call_exported_func(store, instance, "add", [
    I32(5),
    I32(3),
  ])
  debug_inspect(result, content="[I32(8)]")
}
```

### Memory Operations

```moonbit check
///|
test "memory" {
  let wat =
    #|(module
    #|  (memory (export "mem") 1)
    #|  (func (export "store") (param i32 i32)
    #|    local.get 0 local.get 1 i32.store)
    #|  (func (export "load") (param i32) (result i32)
    #|    local.get 0 i32.load))
  let mod = @wat.parse(wat)
  let (store, instance) = @executor.instantiate_module(mod)
  defer store.close()
  @executor.call_exported_func(store, instance, "store", [I32(0), I32(42)])
  |> ignore
  let result = @executor.call_exported_func(store, instance, "load", [I32(0)])
  debug_inspect(result, content="[I32(42)]")
}
```

### Cross-module Imports

```moonbit check
///|
test "cross-module" {
  let linker = @runtime.Linker()
  defer linker.close()
  let mod_a =
    #|(module (func (export "add") (param i32 i32) (result i32)
    #|  local.get 0 local.get 1 i32.add))
  let mod_a = @wat.parse(mod_a)
  let inst_a = @executor.instantiate_with_linker(linker, "math", mod_a)
  linker.register("math", inst_a)
  let mod_b =
    #|(module
    #|  (import "math" "add" (func $add (param i32 i32) (result i32)))
    #|  (func (export "use_add") (param i32 i32) (result i32)
    #|    local.get 0 local.get 1 call $add))
  let mod_b = @wat.parse(mod_b)
  let inst_b = @executor.instantiate_with_linker(linker, "main", mod_b)
  let result = @executor.call_exported_func(
    linker.get_store(),
    inst_b,
    "use_add",
    [I32(3), I32(5)],
  )
  debug_inspect(result, content="[I32(8)]")
}
```

### Host Functions

```moonbit check
///|
test "host function" {
  let linker = @runtime.Linker()
  defer linker.close()
  // Register a host function that doubles an i32
  linker.add_host_func(
    "env",
    "double",
    fn(args) {
      guard args[0] is I32(x) else { return [] }
      [I32(x * 2)]
    },
    func_type={ params: [I32], results: [I32], },
  )
  let wat =
    #|(module
    #|  (import "env" "double" (func $double (param i32) (result i32)))
    #|  (func (export "quadruple") (param i32) (result i32)
    #|    local.get 0 call $double call $double))
  let mod = @wat.parse(wat)
  let instance = @executor.instantiate_with_linker(linker, "main", mod)
  let result = @executor.call_exported_func(
    linker.get_store(),
    instance,
    "quadruple",
    [I32(5)],
  )
  debug_inspect(result, content="[I32(20)]")
}
```

### Earlier releases

For upgrades from older versions see the [0.17.0 API removals](https://github.com/Milky2018/wasmoon/blob/8f99719a69d32e79325edf06785039f4d3fbf071/modules/wasmoon/README.mbt.md#api-changes-in-0170)
and [0.18.0 migration notes](https://github.com/Milky2018/wasmoon/blob/main/docs/releases/0.18.0.md).

## Contributor Note

- Report bugs and track work in [GitHub Issues](https://github.com/Milky2018/wasmoon/issues).
- Edit `modules/wasmoon/README.mbt.md`. The root `README.md` is a symlink.
- Follow the [documentation review checklist](https://github.com/Milky2018/wasmoon/blob/main/docs/support.md#review-with-the-change).
