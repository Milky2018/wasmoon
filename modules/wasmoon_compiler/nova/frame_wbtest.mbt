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
