///|
test "Nova accounts for alignment and saved registers at the Int32 frame limit" {
  let slots_at_2gib = 1 << 28
  for
    (arm, max_slots) in [(true, slots_at_2gib - 4), (false, slots_at_2gib - 2)] {
    let (bytes, total) = frame_sizes(max_slots, arm~)
    assert_eq(bytes, max_slots * 8)
    assert_eq(total, if arm { 0x7ffffff0 } else { 0x7ffffff8 })
    for slots in [max_slots + 1, slots_at_2gib] {
      try frame_sizes(slots, arm~) catch {
        CompileError("frame too large") => ()
        e => fail("unexpected error \{e}")
      } noraise {
        _ => fail("accepted an overflowing frame of \{slots} slots")
      }
    }
  }
}

///|
test "Nova checks shifted argument and result slots before emitting a call" {
  for arm in [true, false] {
    // Force vectors onto the stack so both halves are addressed separately.
    let abi = if arm {
      @abi.InternalAbi::new(0, 8, [], [], [], [])
    } else {
      @abi.InternalAbi::new(7, 12, [], [], [], [])
    }
    let saved = if arm { 0 } else { 2 } // R12 and padding, in slots
    // Each vector takes two slots. Arguments see both outgoing areas,
    // results see only the result area, and tail calls reuse that area.
    for
      (args, results, tail, slots) in [
        (3, 1, None, 6 + 6 + 2 + saved),
        (1, 3, None, 6 + 6 + saved),
        (3, 1, Some(0), 6 + 6),
      ] {
      let sig = @native.Signature(
        Array::make(args, V128),
        Array::make(results, V128),
      )
      let plan = abi.call_plan(Signature([Ptr64, ..sig.params], sig.results))
      for extra in [0, 1] {
        let cache = CacheState::new(Asm::new(arm), [], [], tail is Some(_))
        // Model a high operand prefix without allocating a 2 GiB frame.
        cache.homes[0] = (1 << 28) - slots + extra
        for ty in sig.params {
          cache.push_home(ty)
        }
        if extra == 0 {
          cache.invoke(Some(0), (plan, sig), tail~)
        } else {
          try cache.invoke(Some(0), (plan, sig), tail~) catch {
            CompileError("outgoing frame too large") =>
              assert_eq(cache.out.pc(), 0)
            e => fail("unexpected error \{e}")
          } noraise {
            _ =>
              fail(
                "accepted overflowing call (arm=\{arm}, args=\{args}, tail=\{tail is Some(_)})",
              )
          }
        }
      }
    }
  }
}

///|
test "Nova x64 frame saves and restores pinned callee-saved GPRs before asymmetric tail-frame overwrite" {
  let out = Asm::new(
    false,
    vmctx_reg=OptPhysReg(3),
    mem0_reg=OptPhysReg(13),
    mem0_base_offset=8,
    saved_regs=x64_saved_3_13_14_15,
  )
  out.tail_call(Some(1), 0, 32)
  out.ret(0)
  let (obj, total) = out.finish(18)
  let code = obj.code()
  let decoded : Array[String] = []
  let mut off = 0
  while off < code.length() {
    let (len, text) = @x64.decode_instruction(code[off:], offset=off).unwrap()
    decoded.push(text)
    off += len
  }
  inspect(total, content="184")
  inspect(
    decoded.join("\n"),
    content=(
      #|push rbp
      #|mov rbp, rsp
      #|sub rsp, 176
      #|mov qword ptr [rbp - 8], rbx
      #|mov qword ptr [rbp - 16], r13
      #|mov qword ptr [rbp - 24], r14
      #|mov qword ptr [rbp - 32], r15
      #|mov r13, qword ptr [rdi + 8]
      #|mov rbx, rdi
      #|mov rbx, qword ptr [rbp - 8]
      #|mov r13, qword ptr [rbp - 16]
      #|mov r14, qword ptr [rbp - 24]
      #|mov r15, qword ptr [rbp - 32]
      #|mov r10, qword ptr [rbp]
      #|mov r11, qword ptr [rbp + 8]
      #|lea rbp, [rbp - 24]
      #|mov qword ptr [rbp], r11
      #|mov r11, qword ptr [rsp]
      #|mov qword ptr [rbp + 8], r11
      #|mov r11, qword ptr [rsp + 8]
      #|mov qword ptr [rbp + 16], r11
      #|mov r11, qword ptr [rsp + 16]
      #|mov qword ptr [rbp + 24], r11
      #|mov r11, qword ptr [rsp + 24]
      #|mov qword ptr [rbp + 32], r11
      #|mov rsp, rbp
      #|mov rbp, r10
      #|jmp 0x70
      #|mov rbx, qword ptr [rbp - 8]
      #|mov r13, qword ptr [rbp - 16]
      #|mov r14, qword ptr [rbp - 24]
      #|mov r15, qword ptr [rbp - 32]
      #|mov rsp, rbp
      #|pop rbp
      #|ret
    ),
  )
}

///|
test "Nova preserves scalar and vector order across AArch64 buffer flushes" {
  let out = Asm::new(true)
  let expected : Array[Byte] = []
  let words = @a64.CodeBuffer(code=expected)
  let vector = @arm_encoding.vector_encoder(expected)
  for i in 0..<3 {
    for j in 0..<(8 + i) {
      let word = (i * 16 + j).reinterpret_as_uint() | 0x12345600U
      out.a.emit_word(word)
      words.emit_word(word)
    }
    assert_eq(out.pc(), expected.length())
    out.vector_op(Bitwise(Not))
    vector(Bitwise(Not))
    assert_eq(out.pc(), expected.length())
  }
  out.a.emit_word(@a64.AARCH64_NOP)
  words.emit_word(@a64.AARCH64_NOP)
  assert_eq(out.code(), expected)
  assert_eq(out.code(), expected)
  out.a.emit_word(1U)
  out.a.reset()
  assert_eq(out.pc(), 0)
  assert_true(out.code().is_empty())
}

///|
test "Nova encodes AArch64 logical immediates once and falls back for invalid masks" {
  for wide in [false, true] {
    let width : @a64.GprWidth = if wide { W64 } else { W32 }
    for
      (op, kind) in [
        (Binary::And, @a64.AArch64ImmOp::And),
        (Or, Orr),
        (Xor, Eor),
      ] {
      let out = Asm::new(true)
      let expected = @a64.CodeBuffer::new()
      for k in [0xffL, 0x5555555555555555L, -16L] {
        assert_true(out.binary_immediate(op, wide, 23, 12, k))
        expected.emit_word(
          @a64.encode_imm_binary(width, kind, k.reinterpret_as_uint64(), 23, 12),
        )
      }
      for k in [0L, -1L, 0x12345678L] {
        assert_false(out.binary_immediate(op, wide, 23, 12, k))
      }
      assert_eq(out.code(), expected.code())
    }
  }
}

///|
test "Nova widens distant AArch64 branches and shifts dependent sites" {
  let out = Asm::new(true)
  let first = out.label()
  let last = out.label()
  out.bind(first)
  out.jump(last, cond=RawEq)
  out.sources.push({ offset: 0, length: 4, line: 1, byte_offset: 7, })
  out.jump(last)
  while out.pc() < 1 << 20 {
    out.a.emit_word(@a64.AARCH64_NOP)
  }
  out.bind(last)
  out.jump(first, cond=RawNe)
  out.polls.push(out.pc())
  out.call(External(ExternalSymbol("poll")))
  out.trap(Unreachable)
  out.sources.push({
    offset: (1 << 20) + 4,
    length: 8,
    line: 2,
    byte_offset: 9,
  })
  out.resolve()
  let a = @a64.CodeBuffer(code=out.code())
  let end = (1 << 20) + 4
  assert_eq(a.read_word(0), 0x54000041U) // b.ne +8
  assert_eq(
    a.read_word(4),
    @a64.encode_relative_branch_word(@a64.AARCH64_BRANCH, 4, end, 26),
  )
  assert_eq(
    a.read_word(8),
    @a64.encode_relative_branch_word(@a64.AARCH64_BRANCH, 8, end, 26),
  )
  assert_eq(a.read_word(end), 0x54000040U) // b.eq +8
  assert_eq(
    a.read_word(end + 4),
    @a64.encode_relative_branch_word(@a64.AARCH64_BRANCH, end + 4, 0, 26),
  )
  assert_eq(out.polls[0], end + 8)
  assert_eq(out.relocations[0].offset, end + 8)
  assert_eq(out.traps[0].offset, end + 12)
  assert_eq(out.sources[0].length, 8)
  assert_eq(out.sources[1].offset, end + 8)
  assert_eq(out.sources[1].length, 8)
}

///|
test "Nova loads the AArch64 local call table at the signed displacement boundary" {
  let out = Asm::new(true)
  out.load_table(16, 19, NovaTargets)
  assert_eq(out.pc(), 4)
  let a = @a64.CodeBuffer(code=out.code())
  assert_eq(a.read_word(0), 0xf8500270U) // ldur x16, [x19, #-256]
  out.load_table(11, 19, NovaCells)
  assert_eq(out.pc(), 12)
}
