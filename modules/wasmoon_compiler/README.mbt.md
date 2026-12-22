# wasmoon_compiler

Compile Core WebAssembly to x64 or AArch64 and inspect the result in memory.
The compiler works on MoonBit's `wasm` target. It uses the same Wasm frontend,
MilkIR optimizer, register allocator, emitters and disassemblers as Wasmoon's
native JIT. It needs no LLVM installation.

For on-demand compilation, `NovaCompiler` emits a function directly from
validated Wasm. Its code objects use symbolic relocations. See the
[Nova design](../../docs/nova.md) for instruction coverage and tiering.

## Migrating to the single MilkIR pipeline

Compiler and JIT calls use a single optimization pipeline. Use `optimize` in
`Milky2018/milkir/optimize` for generic MilkIR or pass a validation context to
`optimize` in `Milky2018/wasmoon_compiler/wasm_milkir/optimize` for Wasm.
Pass private table targets through `immutable_tables`, including table zero.
The MoonBit profile (`formbt`) and cancellation settings remain independent.
The [artifact format](artifact/README.mbt.md) is now version 16. The JIT uses
a new cache namespace. Regenerate standalone Cwasm files from Wasm.

## Compile a binary

Import `Milky2018/wasmoon_compiler` and `Milky2018/wasmoon_compiler/artifact`.
The example also uses `Milky2018/wasm_core/wat` and
`Milky2018/wasm_core/encoder` to construct the input.

```moonbit check
///|
test "encode a module and compile it to a portable code image" {
  let bytes = @encoder.encode_bytes(
    @wat.parse("(module (func (export \"run\")))"),
  )
  let image = @wasmoon_compiler.compile_module(bytes, target=X64)
  let restored = @artifact.decode(@artifact.encode(image))
  debug_inspect(restored.manifest.target.architecture, content="X64")
  inspect(restored.functions.length(), content="1")
  assert_false(restored.functions[0].code.is_empty())
}
```

Native builds default to the host architecture and ABI. On WebAssembly,
specify `target=X64` or `target=AArch64`. These builds target the Linux GNU
ABI with baseline CPU features. A target selects the code to generate.
The compiler never installs or executes that code. Native applications can
verify and install compatible artifacts through `Milky2018/wasmoon_jit`.

## Explore a module

Import `Milky2018/wasmoon_compiler/explore`. Supply `Wat(text)` or
`Wasm(bytes)`. Binary input preserves instruction offsets for linked source
and assembly highlighting. The caller handles file or browser I/O.

```moonbit check
///|
test "render an offline assembly report" {
  let report = @explore.explore(
    Wat("(module (func (export \"run\")))"),
    target=AArch64,
    stages=["source", "asm"],
  )
  debug_inspect(report.errors, content="[]")
  assert_true(report.contents.contains("ret"))
}
```

Set `html=true` to return a self-contained HTML report. By default HTML
shows the full pipeline and text gives a size summary. Use `entry="run"`
to limit compilation to reachable functions, or `function=Name("run")` to
filter the report while keeping the compilation plan. Invalid input or
selection raises `ExploreError`. Check `errors` for partial reports after
a compilation failure.
