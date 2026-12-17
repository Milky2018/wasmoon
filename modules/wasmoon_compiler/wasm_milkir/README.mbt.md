# wasm_milkir

WebAssembly dialect adapter for MilkIR extension operations.

`wasm_milkir` provides the Wasm-specific opcode set, extension descriptors, and
builder helpers used with MilkIR. Frontends encode Wasm operations through
typed `WasmOpcode` constructors, then a lowering adapter checks and decodes
those extensions before machine lowering.

Typed Wasm builders only emit IR data; they do not attach validator closures to the MilkIR function. Generic MilkIR finalization checks the extension envelope and its explicit signature, while `verify_function` applies context-free schema contracts. Operations whose contracts depend on module or linker metadata must use an explicit `WasmValidationContext` and `verify_function_with_context`. Wasm lowering requires the same context and validates it immediately before instruction selection.

Typed constructors, serialized opcode names, and immediate layouts are defined once in `wasm_opcodes.schema`. During development, `dev_build` runs the deterministic `tools/generate_wasm_opcodes.mbtx` generator to refresh the committed `dialect_generated.mbt` source. Published packages include that generated MoonBit source, so downstream builds neither load the schema at runtime nor execute development build rules.

## Packages

- `Milky2018/wasmoon_compiler/wasm_milkir`: Wasm opcode encoding/decoding and builder helpers
  for `Milky2018/milkir`.
- `Milky2018/wasmoon_compiler/wasm_milkir/frontend`: portable Wasm-to-MilkIR translation with
  an explicit embedding environment.
- `Milky2018/wasmoon_compiler/wasm_milkir/optimize`: Wasm-aware inlining and GC struct/reference specialization passes.
- `Milky2018/wasmoon_compiler/wasm_milkir/native`: contextual Wasm dialect validation and
  streaming lowering into a native target sink.

## How it fits

MilkIR represents common SSA operations directly. This package represents
WebAssembly operations that need additional immediates or lowering semantics as
typed MilkIR extensions. The extension descriptor lets a lowering pipeline
validate the encoded operation before decoding it.

Common arithmetic, calls, references, and SIMD operations use MilkIR's semantic
opcode families directly. In particular, the Wasm frontend consumes SIMD
`memidx`, alignment, and offset fields while constructing the effective address;
the resulting MilkIR `VectorOp` carries only vector load/store semantics.

Linear-memory base pointers and inline module global cells use MilkIR
`GlobalValue` declarations (`WasmContextField` / `decode_context_field`) rather
than Wasm extension opcodes. `memory_base_context_field` identifies the memory
index with `Heap(memidx)` provenance, choosing `Stable` only when the embedding
guarantees that the base cannot move during the function invocation. When
`EmbeddingEnvironment.inline_globals` is enabled for a shaped `VMContext`,
`global_cell_context_field` / `load_global_cell` load the stable global-cell
pointer with `Context` provenance so global reads/writes stay disambiguated from
linear memory. Contextual validation checks that the referenced memory or global
index exists; `wasm_milkir/native` resolves the opaque field through its
embedding environment.

The `frontend` package translates decoded `wasm_core` modules into MilkIR. Its
`EmbeddingEnvironment` requires an explicit runtime symbol prefix and optional
runtime-layout descriptions; product-specific defaults belong to the runtime
adapter that invokes the frontend. This keeps generated symbols and VM-context
layouts configurable without making the reusable translator depend on Wasmoon.

## Ownership of cancellation polls

`SafepointPoll` is a compiler-inserted operation. It belongs in the Wasm
dialect because the frontend, Wasm optimizer and native adapter share it.
When an embedding enables cancellation, the frontend inserts a poll at
function entry and at each reachable loop header. Keeping it as one effectful
instruction lets the leaf inliner copy the callee's poll at the call site,
even when the caller discards the result.
Expanding the countdown branches in the frontend would prevent the scalar
inliner from recognizing a single-block leaf. A poll can call back into the
runtime and trigger collection, so a physical GC address must be obtained
again before use after the poll.

The poll has no operands, results or immediates. At lowering time, the
[native adapter](native/safepoint.mbt) reads the embedding's countdown layout.
[Wasmoon](../native_wasm_lower.mbt) supplies the VM-context offset
of a pointer to the active budget. Embeddings that use a chain of pointers
supply four signed byte offsets. They locate the execution pointer relative to
the VM context, the controls pointer within the execution state, and the
callback and budget fields within the controls. An embedding that omits both
layouts gets a direct call to its `CancelPoll` helper. All three paths consume
the same MilkIR, including polls copied by inlining.

## Example: map Wasm reference types to MilkIR

```moonbit check
///|
test "map Wasm reference spelling to generic MilkIR references" {
  inspect(@wasm_milkir.wasm_funcref_type().to_string(), content="callable_ref")
  inspect(@wasm_milkir.wasm_externref_type().to_string(), content="opaque_ref")
}
```

## Example: encode a Wasm memory operation

```moonbit check
///|
test "build a Wasm memory.size extension instruction" {
  let builder = @milkir.FunctionBuilder("memory_size")
  let symbols = @wasm_milkir.RuntimeSymbols("example.runtime")
  let vmctx = builder.add_param(I64)
  builder.add_result(I32)
  let size = @wasm_milkir.memory_size(builder, symbols, vmctx, 0)
  builder.return_([size])
  let func = builder.get_function()
  inspect(func.blocks.length(), content="1")
  @wasm_milkir.verify_function(func)
  match func.block_instruction_at(func.blocks[0], 1).unwrap().opcode {
    Call(Direct(symbol, _)) =>
      inspect(symbol.name, content="example.runtime.memory_size")
    _ => inspect(false, content="true")
  }
}
```

## Example: validate and decode a Wasm extension

```moonbit check
///|
test "validate and decode a typed Wasm extension operation" {
  let opcode = @wasm_milkir.WasmOpcode::RefTest(3, true)
  let ext = @wasm_milkir.encode(opcode)
  let desc = @wasm_milkir.descriptor(opcode)
  inspect(ext.matches_descriptor(desc), content="true")
  inspect(@wasm_milkir.decode(ext) == Some(opcode), content="true")
  let malformed = @milkir.ExtOp(
    "wasm",
    "ref_test",
    FixedArray::makei(2, fn(i) { if i == 0 { 3 } else { 2 } }),
  )
  debug_inspect(
    @wasm_milkir.decode_error(malformed),
    content=(
      #|Some("malformed Wasm MilkIR extension 'ref_test': immediate 1 is a bool flag encoded as 0 or 1, got 2")
    ),
  )
}
```
