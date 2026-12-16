# objdump

Disassemble raw x64 and little-endian AArch64 machine code in MoonBit.
The library depends on `Milky2018/x64_target` and `Milky2018/aarch64_target`.
It runs on the Wasm target without LLVM, an external disassembler or a JIT.

## Library

Add the module with `moon add Milky2018/objdump` and import
`Milky2018/objdump/disasm` in `moon.pkg`. Use `disassemble` for byte offsets
and assembly strings, or `dump` for a listing with machine code bytes.
Pass a byte array or slice. For an input of type `Bytes`, use `bytes.to_array()`.

```moonbit check
///|
test "disassemble a function" {
  let code : Array[Byte] = [0x55, 0x48, 0x89, 0xe5, 0x5d, 0xc3]
  assert_eq(@disasm.disassemble(X64, code), [
    (0, "push rbp"),
    (1, "mov rbp, rsp"),
    (4, "pop rbp"),
    (5, "ret"),
  ])
  inspect(
    @disasm.dump(AArch64, [0xc0, 0x03, 0x5f, 0xd6]),
    content="0000  c0 03 5f d6              ret\n",
  )
}
```

Offsets start at zero for the supplied slice. For embedded tables or trap
payloads, pass sorted, non-overlapping `inline_data` regions with byte
offsets, lengths and element widths of 2, 4 or 8. These render as `.short`,
`.long` and `.quad`. The decoder covers the instruction families used by
the two target emitters. Unsupported or truncated instructions raise
`UnknownInstruction` at the first undecodable offset.

## CLI

Install the CLI from Mooncakes with `moon install Milky2018/objdump`.

`--arch` accepts `x64`, `x86_64` and `amd64` for x86-64, and `aarch64` and
`arm64` for AArch64.

From the workspace root, install into a local directory to keep the
executable separate from your system's `objdump`.

```sh
moon install ./modules/objdump --bin ./_build/bin
./_build/bin/objdump --arch x64 --hex '55 48 89 e5 5d c3'
./_build/bin/objdump --arch aarch64 code.bin
./_build/bin/objdump -a x64 - < code.bin
```

Run the CLI directly through `moonx` (verified on both Wasm and native targets with `mooncram`):

```mooncram Milky2018/objdump
$ moonx Milky2018/objdump --arch x64 --hex '55 48 89 e5 5d c3'
0000  55                       push rbp
0001  48 89 e5                 mov rbp, rsp
0004  5d                       pop rbp
0005  c3                       ret

$ moonx Milky2018/objdump --arch aarch64 --hex '1f2003d5 c0035fd6'
0000  1f 20 03 d5              nop
0004  c0 03 5f d6              ret
```

The CLI treats the entire input as raw instructions. Extract the code
section first for object files or executables. The Wasm target selects
where the tool runs. The `--arch` option selects which instructions it
decodes. The CLI exits with 2 for invalid arguments and 1 for input,
output or decoding failures. Diagnostics go to standard error.
