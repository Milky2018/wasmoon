# `Milky2018/objdump` CLI Tests

Executable CLI specification for `Milky2018/objdump` (see [library and overview](disasm/README.mbt.md)).
From `modules/objdump`, run:

```sh
mooncram test
mooncram test --target native
```

## Architecture aliases and hexadecimal input

All documented `--arch` / `-a` spellings decode raw bytes identically on Wasm and native targets:

```mooncram Milky2018/objdump
$ moonx Milky2018/objdump --arch x86_64 --hex c3
@STDOUT
0000  c3                       ret
@STDERR (empty)

$ moonx Milky2018/objdump -a amd64 --hex '55 5d c3'
0000  55                       push rbp
0001  5d                       pop rbp
0002  c3                       ret

$ moonx Milky2018/objdump -a arm64 --hex 'c0 03 5f d6'
0000  c0 03 5f d6              ret
```

## Binary file input and stdin

Read raw machine code from a binary file or pipe bytes over standard input (`-`):

```mooncram Milky2018/objdump
$ moonx Milky2018/objdump --arch aarch64 testdata/nop_ret_aarch64.bin
0000  1f 20 03 d5              nop
0004  c0 03 5f d6              ret

$ moonx Milky2018/objdump -a x64 -
@STDOUT (empty)
@STDERR (empty)
```

## Usage and argument diagnostics (exit code 2)

Missing required options, unknown architectures, and malformed hex inputs write diagnostics to `stderr` and exit with `2`:

```mooncram Milky2018/objdump
$ moonx Milky2018/objdump --hex c3
@STDOUT (empty)
@STDERR
objdump: error: the following required argument was not provided: 'arch'

Usage: objdump --arch <arch> [options] <input>

Disassemble raw x64 or AArch64 machine code

Arguments:
  input  Raw file, - for stdin, or hex bytes with --hex

Options:
  -h, --help         Show help information.
  --hex              Interpret the input argument as hexadecimal bytes
  -a, --arch <arch>  Instruction set (x64, x86_64, amd64, aarch64 or arm64)
"" (escaped)
[2]

$ moonx Milky2018/objdump --arch riscv64 --hex c3
@STDOUT (empty)
@STDERR
objdump: unknown architecture 'riscv64' (expected x64 or aarch64)
[2]

$ moonx Milky2018/objdump --arch x64 --hex '55 4'
@STDOUT (empty)
@STDERR
objdump: expected hexadecimal byte pairs
[2]

$ moonx Milky2018/objdump --arch x64 --hex zz
@STDOUT (empty)
@STDERR
objdump: expected hexadecimal byte pairs
[2]
```

## Input and decoding failures (exit code 1)

Unreadable files and truncated or unsupported instructions exit with `1` without polluting `stdout`:

```mooncram Milky2018/objdump
$ moonx Milky2018/objdump -a x64 --hex '55 48'
@STDOUT (empty)
@STDERR
objdump: unknown or incomplete X64 instruction at 0x1
[1]

$ moonx Milky2018/objdump -a aarch64 testdata/missing.bin
@STDOUT (empty)
@STDERR
objdump: reading 'testdata/missing.bin': * (glob)
[1]
```
