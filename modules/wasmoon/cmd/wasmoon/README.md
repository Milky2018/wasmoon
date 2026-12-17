# `wasmoon` CLI Options and Diagnostics Cram Tests

Executable CLI specification for `Milky2018/wasmoon/cmd/wasmoon`.
Companion suites cover [Core execution, WAST, and disassembly](cram_run_and_test.md) and [offline `explore` and Component Model commands](cram_explore_and_component.md).

From `modules/wasmoon`, run:

```sh
mooncram test cmd/wasmoon --target native
```

## Version and command help

`--version` and `-V` print the module version on `stdout`; `help <subcommand>` prints usage to `stdout` without diagnostics on `stderr`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon --version
@STDOUT
0.24.0
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon -V
@STDOUT
0.24.0
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon help run
@STDOUT
Usage: wasmoon run [options] <file> [args...]

Run a WebAssembly module

Arguments:
  file     Path to WASM or WAT file
  args...  Arguments passed through to the module

Options:
  -h, --help                         Show help information.
  --formbt                           Tune JIT code generation for MoonBit linear-memory Wasm
  --dump-on-trap                     On JIT trap, dump MilkIR/VCode/MC for the failing function
  --dwarf                            Generate DWARF debug info for JIT code (enables LLDB stack traces)
  --no-jit                           Disable JIT compilation (use interpreter)
  -O, --optimize <optimize>          Optimization options (-O help)
  -W, --wasm <wasm>                  Core Wasm features (-W help)
  -D, --debug <debug>                Debug options (-D help)
  --engine <engine>                  Core execution engine: jit (default), interp, baseline or tiered
  --invoke <invoke>                  Function to invoke
  --explore-output <explore-output>  Write a fresh JIT report for the main module to this HTML file (bypasses cache)
  --arg <arg>                        Arguments to pass to the function (can be repeated)
  --preload <preload>                Preload module as NAME=PATH (can be repeated)
  --dir <dir>                        Grant access to directory (HOST_DIR or HOST_DIR::GUEST_DIR)
  --dir-ro <dir-ro>                  Grant read-only access (HOST_DIR or HOST_DIR::GUEST_DIR)
  --env <env>                        Pass environment variable to WASM module (NAME=VALUE)
  -S, --wasi <wasi>                  WASI option (e.g., inherit-env, inherit-stdin)
@STDERR (empty)
```

## Required subcommands and positional arguments

Missing subcommands, unknown subcommands, or omitted `<file>` inputs write usage diagnostics to `stderr` and exit with `2`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon
@STDOUT (empty)
@STDERR
error: the following required argument was not provided: 'subcommand'

Usage: wasmoon <command>

WebAssembly Runtime in MoonBit

Commands:
  serve           Serve a WASI HTTP 0.3 component
  run             Run a WebAssembly module
  test            Run WebAssembly test script (.wast format)
  disasm          Disassemble a WASM or WAT file to text format
  component       Parse a WebAssembly component and print a summary
  component-test  Run a component WAST or JSON test script
  explore         Inspect fresh JIT compilation without executing the module
  settings        Display available compiler settings
  config          Manage configuration
  help            Print help for the subcommand(s).

Options:
  -h, --help     Show help information.
  -V, --version  Show version information.
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon validate -W help
@STDOUT (empty)
@STDERR
error: unexpected argument '-W' found

Usage: wasmoon <command>

WebAssembly Runtime in MoonBit

Commands:
  serve           Serve a WASI HTTP 0.3 component
  run             Run a WebAssembly module
  test            Run WebAssembly test script (.wast format)
  disasm          Disassemble a WASM or WAT file to text format
  component       Parse a WebAssembly component and print a summary
  component-test  Run a component WAST or JSON test script
  explore         Inspect fresh JIT compilation without executing the module
  settings        Display available compiler settings
  config          Manage configuration
  help            Print help for the subcommand(s).

Options:
  -h, --help     Show help information.
  -V, --version  Show version information.
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon run [options] <file> [args...]

Run a WebAssembly module

Arguments:
  file     Path to WASM or WAT file
  args...  Arguments passed through to the module

Options:
  -h, --help                         Show help information.
  --formbt                           Tune JIT code generation for MoonBit linear-memory Wasm
  --dump-on-trap                     On JIT trap, dump MilkIR/VCode/MC for the failing function
  --dwarf                            Generate DWARF debug info for JIT code (enables LLDB stack traces)
  --no-jit                           Disable JIT compilation (use interpreter)
  -O, --optimize <optimize>          Optimization options (-O help)
  -W, --wasm <wasm>                  Core Wasm features (-W help)
  -D, --debug <debug>                Debug options (-D help)
  --engine <engine>                  Core execution engine: jit (default), interp, baseline or tiered
  --invoke <invoke>                  Function to invoke
  --explore-output <explore-output>  Write a fresh JIT report for the main module to this HTML file (bypasses cache)
  --arg <arg>                        Arguments to pass to the function (can be repeated)
  --preload <preload>                Preload module as NAME=PATH (can be repeated)
  --dir <dir>                        Grant access to directory (HOST_DIR or HOST_DIR::GUEST_DIR)
  --dir-ro <dir-ro>                  Grant read-only access (HOST_DIR or HOST_DIR::GUEST_DIR)
  --env <env>                        Pass environment variable to WASM module (NAME=VALUE)
  -S, --wasi <wasi>                  WASI option (e.g., inherit-env, inherit-stdin)
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon test
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon test [options] <file>

Run WebAssembly test script (.wast format)

Arguments:
  file  Path to WAST file

Options:
  -h, --help                 Show help information.
  --formbt                   Tune JIT code generation for MoonBit linear-memory Wasm
  --no-jit                   Disable JIT compilation (use interpreter)
  --canonicalize-nans        Canonicalize arithmetic NaNs
  --stack-switching          Enable typed continuations
  --wasmtime-validation      Include Wasmtime engine build restrictions in assert_invalid
  --no-bulk-memory           Disable bulk-memory instructions and passive segments
  --show-success             Print successful assertions (default: only print failures)
  -O, --optimize <optimize>  Optimization options (-O help)
  -W, --wasm <wasm>          Core Wasm features (-W help)
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon disasm
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon disasm <file>

Disassemble a WASM or WAT file to text format

Arguments:
  file  Path to WASM or WAT file

Options:
  -h, --help  Show help information.
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon component
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon component [options] <file>

Parse a WebAssembly component and print a summary

Arguments:
  file  Path to component file

Options:
  -h, --help                     Show help information.
  --no-component-implements      Disable the component implements proposal
  --formbt                       Tune JIT code generation for MoonBit linear-memory Wasm
  --dump                         Print the parsed component structure
  --validate                     Validate the component after parsing
  --http                         Enable WASI HTTP interfaces for the command
  --run                          Run a pinned WASI Preview 2 or Preview 3 command component
  --no-jit                       Disable JIT compilation for synchronous component core functions
  --no-wit-names                 Disable WIT name validation (kebab-case/package-name checks)
  -O, --optimize <optimize>      Optimization options (-O help)
  -W, --wasm <wasm>              Core Wasm features (-W help)
  -D, --debug <debug>            HTTP diagnostics (-D logging)
  --invoke <invoke>              Invoke export or interface#function with typed JSON arguments
  --arg <arg>                    Command strings for --run or typed JSON values for --invoke
  --env <env>                    Command environment entry in NAME=VALUE form
  --dir <dir>                    Preopen HOST_DIR or HOST_DIR::GUEST_DIR
  --network <network>            Network capability: deny (default), loopback, or all
  --error-format <error-format>  Component command output format: text (default) or json [default: text]

Groups:
  jit-profile            --formbt, -O, --optimize <optimize>
  execution [exclusive]  --run, --invoke <invoke>
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon component-test
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon component-test [options] <file>

Run a component WAST or JSON test script

Arguments:
  file  Path to component test script

Options:
  -h, --help                     Show help information.
  --formbt                       Tune JIT code generation for MoonBit linear-memory Wasm
  --no-jit                       Use the core interpreter for all component test calls
  --no-component-implements      Disable the component implements proposal
  -O, --optimize <optimize>      Optimization options (-O help)
  -W, --wasm <wasm>              Core Wasm features (-W help)
  --error-format <error-format>  component-test output format: text (default) or json [default: text]
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore
@STDOUT (empty)
@STDERR
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon explore [options] <file>

Inspect fresh JIT compilation without executing the module

Arguments:
  file  Path to WASM or WAT file

Options:
  -h, --help                 Show help information.
  --formbt                   Tune JIT code generation for MoonBit linear-memory Wasm
  --open-store               Advanced: disable private table specialization as with run --preload
  --enable-cancellation      Advanced: compile with cancellation safepoints
  --canonicalize-nans        Advanced: canonicalize arithmetic NaNs
  --html                     Write an interactive report (default: <module>.html)
  -O, --optimize <optimize>  Optimization options (-O help)
  -W, --wasm <wasm>          Core Wasm features (-W help)
  -D, --debug <debug>        Debug options (-D help)
  -C, --codegen <codegen>    Code generation options (-C help)
  --entry <entry>            Compile from this export and initialization roots without running
  -o, --output <output>      Write text or HTML to this file
  --func <func>              Show one function by absolute index, debug name or export
  --memory-max <memory-max>  Advanced: maximum pages of memory 0 (0 to 4294967295)
  -s, --stage <stage>        Repeat for source, milkir, opt-milkir, vcode, allocated-vcode, code-object, asm, mc or all (default summary in text, all in HTML)
  --target <target>          Native target to inspect: host, x64, aarch64 [default: host]
"" (escaped)
[2]
```

## Component option-group conflicts

Mutually exclusive `component` execution/inspection flags and `--run`-only host grants exit with `2`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon component missing.wasm --run --invoke f
@STDOUT (empty)
@STDERR
error: group conflict execution

Usage: wasmoon component [options] <file>

Parse a WebAssembly component and print a summary

Arguments:
  file  Path to component file

Options:
  -h, --help                     Show help information.
  --no-component-implements      Disable the component implements proposal
  --formbt                       Tune JIT code generation for MoonBit linear-memory Wasm
  --dump                         Print the parsed component structure
  --validate                     Validate the component after parsing
  --http                         Enable WASI HTTP interfaces for the command
  --run                          Run a pinned WASI Preview 2 or Preview 3 command component
  --no-jit                       Disable JIT compilation for synchronous component core functions
  --no-wit-names                 Disable WIT name validation (kebab-case/package-name checks)
  -O, --optimize <optimize>      Optimization options (-O help)
  -W, --wasm <wasm>              Core Wasm features (-W help)
  -D, --debug <debug>            HTTP diagnostics (-D logging)
  --invoke <invoke>              Invoke export or interface#function with typed JSON arguments
  --arg <arg>                    Command strings for --run or typed JSON values for --invoke
  --env <env>                    Command environment entry in NAME=VALUE form
  --dir <dir>                    Preopen HOST_DIR or HOST_DIR::GUEST_DIR
  --network <network>            Network capability: deny (default), loopback, or all
  --error-format <error-format>  Component command output format: text (default) or json [default: text]

Groups:
  jit-profile            --formbt, -O, --optimize <optimize>
  execution [exclusive]  --run, --invoke <invoke>
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon component missing.wasm --network all
@STDOUT (empty)
@STDERR
error: the following required argument was not provided: 'run' (required by 'network')

Usage: wasmoon component [options] <file>

Parse a WebAssembly component and print a summary

Arguments:
  file  Path to component file

Options:
  -h, --help                     Show help information.
  --no-component-implements      Disable the component implements proposal
  --formbt                       Tune JIT code generation for MoonBit linear-memory Wasm
  --dump                         Print the parsed component structure
  --validate                     Validate the component after parsing
  --http                         Enable WASI HTTP interfaces for the command
  --run                          Run a pinned WASI Preview 2 or Preview 3 command component
  --no-jit                       Disable JIT compilation for synchronous component core functions
  --no-wit-names                 Disable WIT name validation (kebab-case/package-name checks)
  -O, --optimize <optimize>      Optimization options (-O help)
  -W, --wasm <wasm>              Core Wasm features (-W help)
  -D, --debug <debug>            HTTP diagnostics (-D logging)
  --invoke <invoke>              Invoke export or interface#function with typed JSON arguments
  --arg <arg>                    Command strings for --run or typed JSON values for --invoke
  --env <env>                    Command environment entry in NAME=VALUE form
  --dir <dir>                    Preopen HOST_DIR or HOST_DIR::GUEST_DIR
  --network <network>            Network capability: deny (default), loopback, or all
  --error-format <error-format>  Component command output format: text (default) or json [default: text]

Groups:
  jit-profile            --formbt, -O, --optimize <optimize>
  execution [exclusive]  --run, --invoke <invoke>
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon component missing.wasm --run --dump
@STDOUT (empty)
@STDERR
error: group conflict execution conflicts with dump

Usage: wasmoon component [options] <file>

Parse a WebAssembly component and print a summary

Arguments:
  file  Path to component file

Options:
  -h, --help                     Show help information.
  --no-component-implements      Disable the component implements proposal
  --formbt                       Tune JIT code generation for MoonBit linear-memory Wasm
  --dump                         Print the parsed component structure
  --validate                     Validate the component after parsing
  --http                         Enable WASI HTTP interfaces for the command
  --run                          Run a pinned WASI Preview 2 or Preview 3 command component
  --no-jit                       Disable JIT compilation for synchronous component core functions
  --no-wit-names                 Disable WIT name validation (kebab-case/package-name checks)
  -O, --optimize <optimize>      Optimization options (-O help)
  -W, --wasm <wasm>              Core Wasm features (-W help)
  -D, --debug <debug>            HTTP diagnostics (-D logging)
  --invoke <invoke>              Invoke export or interface#function with typed JSON arguments
  --arg <arg>                    Command strings for --run or typed JSON values for --invoke
  --env <env>                    Command environment entry in NAME=VALUE form
  --dir <dir>                    Preopen HOST_DIR or HOST_DIR::GUEST_DIR
  --network <network>            Network capability: deny (default), loopback, or all
  --error-format <error-format>  Component command output format: text (default) or json [default: text]

Groups:
  jit-profile            --formbt, -O, --optimize <optimize>
  execution [exclusive]  --run, --invoke <invoke>
"" (escaped)
[2]
```

## Option-group help and compiler settings

`-W help`, `-S help`, and `settings` document supported proposal, WASI Preview 1, and compiler switches:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run -W help
run --wasm options (defaults shown)
Repeat -W or use commas. A bare key means y. Values: y, n, true, false.
  all-proposals=per proposal   Set the Core baseline before individual overrides
  bulk-memory=y                Bulk operations and passive segments
  reference-types=y            Reference values and table operations
  function-references=y        Typed function references and call_ref
                               Requires reference-types
  gc=y                         Structs, arrays, casts and GC reference types
                               Requires function-references, gc-support
  simd=y                       128-bit vector types and operations
  relaxed-simd=y               Relaxed SIMD operations
                               Requires simd
  multi-memory=y               Multiple linear memories
  memory64=y                   64-bit memory and table indices
  custom-page-sizes=y          Nonstandard memory page sizes
  threads=y                    Atomic instructions
  shared-memory=y              Shared memory declarations
  exceptions=y                 Exception tags, references and handlers
  tail-call=y                  Tail calls
  multi-value=y                Multiple results and block parameters
  extended-const=y             Extended constant expressions
  mutable-globals=y            Mutable global imports and exports
  sign-extension=y             Integer sign-extension instructions
  saturating-float-to-int=y    Saturating float-to-integer conversions
  stack-switching=n            Continuations and stack switching
  nan-canonicalization=n       Canonicalize arithmetic NaNs
  gc-support=y                 Permit a native object heap. Disabling also turns off gc
Explicit requests enable implicit prerequisites. Disabling a prerequisite
turns off implicit dependents. Conflicting explicit settings are errors.

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S help
run --wasi options (defaults shown)
Repeat -S or use commas. A bare key means y. Values: y, n, true, false.
  cli=y                        Bind Preview 1 when a module imports it
  inherit-stdin=y              Read host stdin. Disabled reads return EOF
  inherit-stdout=y             Forward guest stdout. Disabled writes are discarded
  inherit-stderr=y             Forward guest stderr. Disabled writes are discarded
  inherit-env=n                Inherit host variables. Explicit --env wins
  common=n                     Shorthand for enabling all three standard streams
Inheritance, --env, --dir and --dir-ro require cli=y.

$ moonx Milky2018/wasmoon/cmd/wasmoon settings
Wasmoon Compiler Settings
============================================================

== Optimization Levels ==
  0  No optimization
     - Fastest compilation, easiest debugging
     - IR is not modified after translation

  1  Basic optimizations
     - Constant folding
     - Copy propagation
     - Common subexpression elimination (CSE)
     - Dead code elimination (DCE)

  2  Default optimizations
     - All O1 optimizations, plus:
     - Branch simplification
     - Unreachable code elimination
     - Basic block merging
     - Jump threading
     - Hoist invariant arithmetic from short single-block loops

  3  Aggressive optimizations
     - All O2 optimizations, plus:
     - General loop invariant code motion (LICM)
     - Loop unrolling (factor 2)
     - Strength reduction (mul/div by power of 2)

  optimization_level = 2 (run, explore), 0 (Core WAST)
  target = "host"
run --wasm options (defaults shown)
Repeat -W or use commas. A bare key means y. Values: y, n, true, false.
  all-proposals=per proposal   Set the Core baseline before individual overrides
  bulk-memory=y                Bulk operations and passive segments
  reference-types=y            Reference values and table operations
  function-references=y        Typed function references and call_ref
                               Requires reference-types
  gc=y                         Structs, arrays, casts and GC reference types
                               Requires function-references, gc-support
  simd=y                       128-bit vector types and operations
  relaxed-simd=y               Relaxed SIMD operations
                               Requires simd
  multi-memory=y               Multiple linear memories
  memory64=y                   64-bit memory and table indices
  custom-page-sizes=y          Nonstandard memory page sizes
  threads=y                    Atomic instructions
  shared-memory=y              Shared memory declarations
  exceptions=y                 Exception tags, references and handlers
  tail-call=y                  Tail calls
  multi-value=y                Multiple results and block parameters
  extended-const=y             Extended constant expressions
  mutable-globals=y            Mutable global imports and exports
  sign-extension=y             Integer sign-extension instructions
  saturating-float-to-int=y    Saturating float-to-integer conversions
  stack-switching=n            Continuations and stack switching
  nan-canonicalization=n       Canonicalize arithmetic NaNs
  gc-support=y                 Permit a native object heap. Disabling also turns off gc
Explicit requests enable implicit prerequisites. Disabling a prerequisite
turns off implicit dependents. Conflicting explicit settings are errors.
run --wasi options (defaults shown)
Repeat -S or use commas. A bare key means y. Values: y, n, true, false.
  cli=y                        Bind Preview 1 when a module imports it
  inherit-stdin=y              Read host stdin. Disabled reads return EOF
  inherit-stdout=y             Forward guest stdout. Disabled writes are discarded
  inherit-stderr=y             Forward guest stderr. Disabled writes are discarded
  inherit-env=n                Inherit host variables. Explicit --env wins
  common=n                     Shorthand for enabling all three standard streams
Inheritance, --env, --dir and --dir-ro require cli=y.
run --debug options (defaults shown)
Repeat -D or use commas. A bare key means y. Values: y, n, true, false.
  logging=n                    Print runtime diagnostics
  debug-info=n                 Register DWARF information (--dwarf). Requires JIT
  dump-on-trap=n               Dump IR and machine code on traps. Requires JIT
run --optimize options (defaults shown)
Repeat -O or use commas. A bare key means y. Values: y, n, true, false.
  formbt=n                     Tune JIT code for MoonBit linear memory (--formbt)

== Target Architectures ==
  host     Current machine (default)
  aarch64  ARM 64-bit
  x64      Intel/AMD 64-bit

== File Formats ==
  .wasm   WebAssembly binary format
  .wat    WebAssembly text format
  .wast   WebAssembly test script format

============================================================
```

## Feature dependencies, migration hints, and preload syntax errors

Invalid switch names, conflicting proposal chains, incompatible host/JIT combinations, removed legacy flags, and malformed `--preload` pairs all exit with `2` before opening files:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n --dir . missing.wasm
@STDOUT (empty)
@STDERR
Error: --dir, --dir-ro and --env require -S cli=y
help: remove cli=n or omit the host grants
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S inherit-env=typo missing.wasm
@STDOUT (empty)
@STDERR
Error: invalid value for inherit-env: 'typo' (expected y, n, true or false)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S unknown missing.wasm
@STDOUT (empty)
@STDERR
Error: unknown --wasi option 'unknown'
help: use --wasi help to list available options
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -D logging=n,logging=y missing.wasm
@STDOUT (empty)
@STDERR
Error: conflicting values for 'logging'
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W gcs=n missing.wasm
@STDOUT (empty)
@STDERR
Error: unknown --wasm option 'gcs'
help: did you mean 'gc'?
help: use --wasm help to list available options
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W simd=y, missing.wasm
@STDOUT (empty)
@STDERR
Error: empty --wasm option
help: remove the extra comma or supply a key
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W reference-types=n,gc=y missing.wasm
@STDOUT (empty)
@STDERR
Error: conflicting WebAssembly features
  gc=y requires function-references=y
  function-references=y requires reference-types=y
  reference-types=n was explicitly specified
help: remove reference-types=n or disable gc
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W simd=n,relaxed-simd=y missing.wasm
@STDOUT (empty)
@STDERR
Error: conflicting WebAssembly features
  relaxed-simd=y requires simd=y
  simd=n was explicitly specified
help: remove simd=n or disable relaxed-simd
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W gc-support=n,gc=y missing.wasm
@STDOUT (empty)
@STDERR
Error: gc=y requires gc-support=y
help: remove gc-support=n or disable gc
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n,inherit-stdin=y missing.wasm
@STDOUT (empty)
@STDERR
Error: inherit-stdin=y requires -S cli=y
help: remove cli=n or disable inherit-stdin
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --no-jit -D debug-info missing.wasm
@STDOUT (empty)
@STDERR
Error: debug-info=y requires JIT execution
help: remove --no-jit or disable debug-info
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -W missing.wasm
@STDOUT (empty)
@STDERR
help: -W now takes Wasm options. Use -D debug-info for DWARF.
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon run [options] <file> [args...]

Run a WebAssembly module

Arguments:
  file     Path to WASM or WAT file
  args...  Arguments passed through to the module

Options:
  -h, --help                         Show help information.
  --formbt                           Tune JIT code generation for MoonBit linear-memory Wasm
  --dump-on-trap                     On JIT trap, dump MilkIR/VCode/MC for the failing function
  --dwarf                            Generate DWARF debug info for JIT code (enables LLDB stack traces)
  --no-jit                           Disable JIT compilation (use interpreter)
  -O, --optimize <optimize>          Optimization options (-O help)
  -W, --wasm <wasm>                  Core Wasm features (-W help)
  -D, --debug <debug>                Debug options (-D help)
  --engine <engine>                  Core execution engine: jit (default), interp, baseline or tiered
  --invoke <invoke>                  Function to invoke
  --explore-output <explore-output>  Write a fresh JIT report for the main module to this HTML file (bypasses cache)
  --arg <arg>                        Arguments to pass to the function (can be repeated)
  --preload <preload>                Preload module as NAME=PATH (can be repeated)
  --dir <dir>                        Grant access to directory (HOST_DIR or HOST_DIR::GUEST_DIR)
  --dir-ro <dir-ro>                  Grant read-only access (HOST_DIR or HOST_DIR::GUEST_DIR)
  --env <env>                        Pass environment variable to WASM module (NAME=VALUE)
  -S, --wasi <wasi>                  WASI option (e.g., inherit-env, inherit-stdin)
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --debug missing.wasm
@STDOUT (empty)
@STDERR
help: -D and --debug now take options. Use -D logging for debug output.
error: 'file' requires at least 1 values but only 0 were provided

Usage: wasmoon run [options] <file> [args...]

Run a WebAssembly module

Arguments:
  file     Path to WASM or WAT file
  args...  Arguments passed through to the module

Options:
  -h, --help                         Show help information.
  --formbt                           Tune JIT code generation for MoonBit linear-memory Wasm
  --dump-on-trap                     On JIT trap, dump MilkIR/VCode/MC for the failing function
  --dwarf                            Generate DWARF debug info for JIT code (enables LLDB stack traces)
  --no-jit                           Disable JIT compilation (use interpreter)
  -O, --optimize <optimize>          Optimization options (-O help)
  -W, --wasm <wasm>                  Core Wasm features (-W help)
  -D, --debug <debug>                Debug options (-D help)
  --engine <engine>                  Core execution engine: jit (default), interp, baseline or tiered
  --invoke <invoke>                  Function to invoke
  --explore-output <explore-output>  Write a fresh JIT report for the main module to this HTML file (bypasses cache)
  --arg <arg>                        Arguments to pass to the function (can be repeated)
  --preload <preload>                Preload module as NAME=PATH (can be repeated)
  --dir <dir>                        Grant access to directory (HOST_DIR or HOST_DIR::GUEST_DIR)
  --dir-ro <dir-ro>                  Grant read-only access (HOST_DIR or HOST_DIR::GUEST_DIR)
  --env <env>                        Pass environment variable to WASM module (NAME=VALUE)
  -S, --wasi <wasi>                  WASI option (e.g., inherit-env, inherit-stdin)
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload first=missing.wat --preload malformed missing.wasm
@STDOUT (empty)
@STDERR
Error: invalid preload format 'malformed', expected NAME=PATH
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload first=missing.wat --preload lib= missing.wasm
@STDOUT (empty)
@STDERR
Error: invalid preload format 'lib=', expected NAME=PATH
[2]
```
