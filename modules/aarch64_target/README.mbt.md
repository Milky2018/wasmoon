# Milky2018/aarch64_target

`Milky2018/aarch64_target` is Wasmoon's zero-dependency AArch64 platform
library.

It provides pure hardware primitives without depending on any compiler IR,
register allocator, or WebAssembly runtime:

- `CodeBuffer`: mechanical 32-bit word assembler with local labels and
  two-word `imm19` conditional branch relaxation (`b.cond` / `cbz` / `cbnz`
  inverted over `imm26` `b`).
- `decode_instruction` renders an A64 instruction word and resolves branch
  targets relative to a byte offset. It covers the compiler instruction subset.
- Hardware immediate legality, bitmask immediate encoding, and unsigned-offset
  load/store encoding (`logical_immediate_bits`, `add_sub_immediate_shift`,
  `valid_imm_binary`, `encode_imm_binary`, `UnsignedOffsetClass`,
  `unsigned_offset_scale`, `encode_unsigned_offset_mem`) plus AAPCS64 ABI
  register constants.
- `prepare_aarch64_link` and `AArch64LinkPlan`: generic branch, page, and
  absolute relocation patching with automatic 16-byte indirect branch veneers.

## Example

```mbt check
///|
test "assemble and link an AArch64 return sequence" {
  let buf = @aarch64_target.CodeBuffer::new()
  buf.emit_word(@aarch64_target.encode_imm_binary(W32, Add, 1UL, 0, 0))
  buf.emit_word(@aarch64_target.AARCH64_RET)
  assert_eq(
    @aarch64_target.decode_instruction(@aarch64_target.AARCH64_RET),
    Some("ret"),
  )
  let linked = @aarch64_target.prepare_aarch64_link(buf.code(), []).link(
    0x1000L,
    (_ : String) => None,
  )
  inspect(linked.length(), content="8")
}
```
