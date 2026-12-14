///|
test "hostcall import trampoline AArch64 helpers handle large immediates" {
  let code = @aarch64_target.MachineCodeBuffer::new()
  try! a64_emit_adjust_imm(code, 31, 31, 8192, subtract=true)
  inspect(code.position(), content="12")
  try! a64_emit_adjust_imm(code, 31, 31, 8192)
  inspect(code.position(), content="24")
}

///|
test "AArch64 split offsets accumulate across distinct registers" {
  for rd in [0, 1, 16, 17, 31] {
    for rn in [0, 1, 16, 17, 31] {
      for immediate in [0, 1, 4095, 4096, 8192, 65536] {
        for subtract in [false, true] {
          let code = @aarch64_target.MachineCodeBuffer::new()
          a64_emit_adjust_imm(code, rd, rn, immediate, subtract~)
          let registers = Array::makei(32, i => 0x123456789000L + i.to_int64())
          let initial = registers[rn]
          for index in 0..<(code.position() / 4) {
            let offset = index * 4
            let word = code.code()[offset].to_int() |
              (code.code()[offset + 1].to_int() << 8) |
              (code.code()[offset + 2].to_int() << 16) |
              (code.code()[offset + 3].to_int() << 24)
            assert_eq(word & 0x9f000000, 0x91000000)
            let destination = word & 31
            let source = (word >> 5) & 31
            let amount = ((word >> 10) & 4095).to_int64()
            registers[destination] = if (word & 0x40000000) != 0 {
              registers[source] - amount
            } else {
              registers[source] + amount
            }
          }
          assert_eq(
            registers[rd],
            if subtract {
              initial - immediate.to_int64()
            } else {
              initial + immediate.to_int64()
            },
          )
        }
      }
    }
  }
}

///|
test "hostcall import trampoline AArch64 helpers handle general offsets" {
  let unaligned_load = @aarch64_target.MachineCodeBuffer::new()
  try! a64_emit_load_slot(unaligned_load, I64, 0, 3)
  inspect(unaligned_load.position(), content="8")
  let out_of_range_vector_store = @aarch64_target.MachineCodeBuffer::new()
  try! a64_emit_store_slot(out_of_range_vector_store, V128, 0, 65536)
  inspect(out_of_range_vector_store.position() > 4, content="true")
  inspect(
    out_of_range_vector_store.code()[out_of_range_vector_store.position() - 1].to_int(),
    content="61",
  )
}

///|
test "x64 hostcall trampolines align the stack before C bridge calls" {
  inspect(x64_hostcall_stack_adjust(0), content="8")
  inspect(x64_hostcall_stack_adjust(8), content="24")
  inspect(x64_hostcall_stack_adjust(16), content="24")
  inspect(x64_hostcall_stack_adjust(17), content="40")
}

///|
test "large AArch64 import slots have bounded dispatch code" {
  let short = import_dispatch_code(AArch64, 8, 0)
  let long = import_dispatch_code(AArch64, 8, 8192)
  assert_eq(short.length(), 12)
  assert_eq(long.length(), 28)
}

///|
test "move-wide halfword selection respects the register width" {
  assert_eq(
    @aarch64_target.encode_move_wide(W32, Movk, 0, 3, 17U),
    @aarch64_target.encode_move_wide(W32, Movk, 0, 1, 17U),
  )
  assert_not_eq(
    @aarch64_target.encode_move_wide(W64, Movk, 0, 3, 17U),
    @aarch64_target.encode_move_wide(W64, Movk, 0, 1, 17U),
  )
}

///|
test "static integer entries charge the same logical bytes as generated code" {
  for target in [NativeTarget::AArch64, X64] {
    for params in 0..<3 {
      for results in 0..<2 {
        let code = build_entry_trampoline_for_target(
          Array::make(params, I64),
          Array::make(results, I32),
          target,
        )
        assert_eq(integer_entry_charge(target, params + results), code.length())
      }
    }
  }
}
