# Milky2018/x64_target

`Milky2018/x64_target` is Wasmoon's zero-dependency x86-64 platform library.

It provides pure hardware primitives without depending on any compiler IR,
register allocator, or WebAssembly runtime:

- `CodeBuffer`: mechanical x86-64 GPR, SSE/AVX-128, and atomic instruction
  encoding plus local `rel32` displacement patching.
- `decode_instruction` returns the first instruction length and Intel syntax
  for the compiler instruction subset, or `None` on unsupported or short input.
- Hardware immediate legality predicates (`fits_signed_imm32`,
  `fits_signed_imm8`) and System V AMD64 / Windows x64 ABI register constants.
- `prepare_x64_link` and `X64LinkPlan`: generic PC-relative/absolute relocation
  patching and automatic RIP-indirect veneer generation for out-of-range calls.

## Example

```mbt check
///|
test "assemble and link an x64 call" {
  let buf = @x64_target.CodeBuffer::new()
  buf.x86_emit_gpr(Add, R32, 7, 6)
  buf.x86_emit_gpr(Mov, R32, 0, 7)
  buf.x86_emit_ret()
  assert_eq(
    @x64_target.decode_instruction(buf.code()),
    Some((2, "add edi, esi")),
  )
  let linked = @x64_target.prepare_x64_link(buf.code(), []).link(0x1000L, (
    _ : String,
  ) => None)
  inspect(linked.length() > 0, content="true")
}
```
