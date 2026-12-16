# `wasmoon` Offline Explorer and Component Model Cram Tests

End-to-end cram coverage for offline JIT inspection (`wasmoon explore`) and Component Model validation, testing, and middleware checks.

## Offline compilation (`wasmoon explore`)

Inspect function compilation summaries, stage filtering (`ir`/`milkir`, `mc`, `asm`), `--entry` / `--invoke` reachability, and built-in cross-target x64 and AArch64 disassembly:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · all definitions
2 compiled / 2 defined · 0 imported · 19 native bytes

 Index      Wasm    Native    Ratio  Function
     1         4        11    2.75x  one
     0         4         8    2.00x  zero

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --func one -s ir -s mc
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · all definitions
2 compiled / 2 defined · 0 imported · 19 native bytes

[1] one () -> (I32)

── MilkIR ──
function one(v0:i64) -> i32 {
block0:
    v1:i32 = iconst 1
    return v1
}


── Unlinked Machine Code ──
55 48 89 e5 b8 01 00 00 00 5d c3

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --func 1 -s milkir -s mc
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · all definitions
2 compiled / 2 defined · 0 imported · 19 native bytes

[1] one () -> (I32)

── MilkIR ──
function one(v0:i64) -> i32 {
block0:
    v1:i32 = iconst 1
    return v1
}


── Unlinked Machine Code ──
55 48 89 e5 b8 01 00 00 00 5d c3

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --entry one
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · entry one
1 compiled / 2 defined · 0 imported · 11 native bytes

 Index      Wasm    Native    Ratio  Function
     1         4        11    2.75x  one

one () -> (I32)
0 relocations · 0 traps · 0 safepoints

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --invoke one
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · entry one
1 compiled / 2 defined · 0 imported · 11 native bytes

 Index      Wasm    Native    Ratio  Function
     1         4        11    2.75x  one

one () -> (I32)
0 relocations · 0 traps · 0 safepoints

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --invoke one --stage mc
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · entry one
1 compiled / 2 defined · 0 imported · 11 native bytes

[1] one () -> (I32)

── Unlinked Machine Code ──
55 48 89 e5 b8 01 00 00 00 5d c3

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target x64 --stage asm
Wasmoon · testdata/explorable.wat
x64 · baseline · Offline · O2 · all definitions
2 compiled / 2 defined · 0 imported · 19 native bytes

[0] zero () -> (I32)

── Assembly ──
0000  55                       push rbp
0001  48 89 e5                 mov rbp, rsp
0004  31 c0                    xor eax, eax
0006  5d                       pop rbp
0007  c3                       ret


[1] one () -> (I32)

── Assembly ──
0000  55                       push rbp
0001  48 89 e5                 mov rbp, rsp
0004  b8 01 00 00 00           mov eax, 1
0009  5d                       pop rbp
000a  c3                       ret

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --target aarch64 --stage asm
Wasmoon · testdata/explorable.wat
aarch64 · baseline · Offline · O2 · all definitions
2 compiled / 2 defined · 0 imported · 40 native bytes

[0] zero () -> (I32)

── Assembly ──
0000  fd 7b bf a9              stp x29, x30, [sp, #-16]!
0004  fd 03 00 91              mov x29, sp
0008  00 00 a0 52              movz w0, #0, lsl #16
000c  fd 7b c1 a8              ldp x29, x30, [sp], #16
0010  c0 03 5f d6              ret


[1] one () -> (I32)

── Assembly ──
0000  fd 7b bf a9              stp x29, x30, [sp, #-16]!
0004  fd 03 00 91              mov x29, sp
0008  20 00 80 52              movz w0, #1
000c  fd 7b c1 a8              ldp x29, x30, [sp], #16
0010  c0 03 5f d6              ret
```

`--memory-max` models bounded 64-bit memory growth in `opt-ir`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/memory64.wat --target x64 --stage opt-ir
Wasmoon · testdata/memory64.wat
x64 · baseline · Offline · O2 · all definitions
1 compiled / 1 defined · 0 imported · 23 native bytes

[0] func_0 (I64) -> (I64)

── Optimized MilkIR ──
function func_0(v0:i64, v1:i64) -> i64 {
block0:
    v2:i32 = iconst 0
    v3:i32 = iconst -2147483648
    v4:i64 = call wasmoon.runtime.memory_grow(v0, v2, v1, v3)
    return v4
}

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/memory64.wat --target x64 --stage opt-ir --memory-max 2147483648
Wasmoon · testdata/memory64.wat
x64 · baseline · Offline · O2 · all definitions · memory 0 max 2147483648 pages
1 compiled / 1 defined · 0 imported · 23 native bytes

[0] func_0 (I64) -> (I64)

── Optimized MilkIR ──
function func_0(v0:i64, v1:i64) -> i64 {
block0:
    v2:i32 = iconst 0
    v3:i32 = iconst -2147483648
    v4:i64 = call wasmoon.runtime.memory_grow(v0, v2, v1, v3)
    return v4
}

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/memory64.wat --target x64 --stage opt-ir --memory-max 4294967294
Wasmoon · testdata/memory64.wat
x64 · baseline · Offline · O2 · all definitions · memory 0 max 4294967294 pages
1 compiled / 1 defined · 0 imported · 23 native bytes

[0] func_0 (I64) -> (I64)

── Optimized MilkIR ──
function func_0(v0:i64, v1:i64) -> i64 {
block0:
    v2:i32 = iconst 0
    v3:i32 = iconst -2
    v4:i64 = call wasmoon.runtime.memory_grow(v0, v2, v1, v3)
    return v4
}

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/memory64.wat --target x64 --stage opt-ir --memory-max 4294967295
Wasmoon · testdata/memory64.wat
x64 · baseline · Offline · O2 · all definitions · memory 0 max 4294967295 pages
1 compiled / 1 defined · 0 imported · 23 native bytes

[0] func_0 (I64) -> (I64)

── Optimized MilkIR ──
function func_0(v0:i64, v1:i64) -> i64 {
block0:
    v2:i32 = iconst 0
    v3:i32 = iconst -1
    v4:i64 = call wasmoon.runtime.memory_grow(v0, v2, v1, v3)
    return v4
}
```

`explore` option conflicts, out-of-range selectors, and invalid modules fail with clean diagnostics:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --entry one --invoke zero
@STDOUT (empty)
@STDERR
error: conflicting arguments: entry and invoke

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

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --func nope
@STDOUT (empty)
@STDERR
Error: --func 'nope' not found
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --func -1
@STDOUT (empty)
@STDERR
Error: function index -1 out of range (0..1)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --stage bogus
@STDOUT (empty)
@STDERR
Error: invalid value for --stage: 'bogus' (expected one of: asm, all, source, ir, opt-ir, vcode, allocated-vcode, regalloc, code-object, mc, milkir, opt-milkir)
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

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --memory-max -1
@STDOUT (empty)
@STDERR
Error: invalid value for --memory-max: '-1' (expected 0 to 4294967295)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --memory-max 4294967296
@STDOUT (empty)
@STDERR
Error: invalid value for --memory-max: '4294967296' (expected 0 to 4294967295)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/explorable.wat --invoke zero --func 1
@STDOUT (empty)
@STDERR
Error: function 1 is outside the selected compilation
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/struct.get-on-a-func-type.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/struct.get-on-a-func-type.wat': validation error: type mismatch: type at index 0 is not a struct type
  in function: func[0]
  at instruction offset: 1
  instruction: StructGet(0, 0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/array.get-on-a-func-type.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/array.get-on-a-func-type.wat': validation error: type mismatch: type at index 0 is not an array type
  in function: func[0]
  at instruction offset: 2
  instruction: ArrayGet(0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/type-index-out-of-range.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/type-index-out-of-range.wat': validation error: unknown type: 99
  in function: func[0]
  at instruction offset: 1
  instruction: StructGet(99, 0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon explore testdata/wrong-type.wat
@STDOUT (empty)
@STDERR
Error: loading module: parse wat file error: at 3:32: type 0 is not a function type
[1]
```

## Component validation, `component-test`, and middleware checks

Encode the nested component, HTTP service stub, and component test JSON bundle, then verify text/JSON validation diagnostics, `125` startup-error status conventions, `serve --middleware` validation, and `component-test` execution:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm testdata/nested_component.wat -o testdata/nested_component.wasm
Wrote 50 bytes to testdata/nested_component.wasm

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm testdata/service_component.wat -o testdata/service_component.wasm
Wrote 44 bytes to testdata/service_component.wasm

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools json-from-wast testdata/inc_component.wast -o testdata/inc_component.json
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --validate
component validated ok
component version=13 layer=1 sections=1
core_modules=0 core_instances=0 core_types=0 nested_components=1
types=0 imports=0 exports=0 instances=0 aliases=0 canons=0 start=false

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --validate -W gc=n
validate component error: testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'gc'
  --> type[0]: struct
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --validate --error-format json -W sign-extension=n
{"ok":false,"code":"COMP_VALIDATE_ERROR","phase":"validate","detail":"testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'sign-extension'\n  --> func[0] instruction[1]: I32Extend8S"}
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --run -W sign-extension=n
@STDOUT (empty)
@STDERR
component validate error: testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'sign-extension'
  --> func[0] instruction[1]: I32Extend8S
[125]

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --run --http -W sign-extension=n
@STDOUT (empty)
@STDERR
component run error: testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'sign-extension'
  --> func[0] instruction[1]: I32Extend8S
[125]

$ moonx Milky2018/wasmoon/cmd/wasmoon component testdata/nested_component.wasm --invoke entry -W sign-extension=n
@STDOUT (empty)
@STDERR
component instantiate error: testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'sign-extension'
  --> func[0] instruction[1]: I32Extend8S
[125]

$ moonx Milky2018/wasmoon/cmd/wasmoon serve testdata/service_component.wasm --middleware testdata/nested_component.wasm -W sign-extension=n
@STDOUT (empty)
@STDERR
Error: HTTP server failed: testdata/nested_component.wasm: component[0] / core module[0]: requires disabled feature 'sign-extension'
  --> func[0] instruction[1]: I32Extend8S
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon component-test testdata/inc_component.wast
RESULT passed=2 failed=0 skipped=0

$ moonx Milky2018/wasmoon/cmd/wasmoon component-test testdata/inc_component.json --no-jit
RESULT passed=2 failed=0 skipped=0
```
