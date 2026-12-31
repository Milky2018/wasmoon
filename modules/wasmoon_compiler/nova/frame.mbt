///|
/// Parameters are already in their homes. Preserve the hidden result
/// pointer (x8 or R12) until the caller's result area is saved.
fn Asm::zero_locals(
  self : Asm,
  first : Int32,
  end : Int32,
  initialized~ : Int32 = 0,
) -> Unit {
  let count = end - first
  if count <= 8 {
    if !self.arm && initialized != (1 << count) - 1 {
      self.imm(0, 0L)
    }
    for i in first..<end {
      if (initialized & (1 << (i - first))) == 0 {
        self.store(if self.arm { 31 } else { 0 }, i * 8)
      }
    }
  } else if self.arm {
    self.stack_address(0, first * 8)
    self.imm(1, count.to_int64())
    let again = self.label()
    self.bind_preserving_cache(again)
    self.a.emit_word(0xf800841fU) // str xzr, [x0], #8
    self.add_immediate(-1, true, dst=1, flags=true)
    self.jump(again, cond=RawNe)
  } else {
    self.stack_address(7, first * 8)
    self.imm(1, count.to_int64())
    self.imm(0, 0L)
    self.x.emit_byte(0xf3) // rep stosq
    self.x.emit_byte(0x48)
    self.x.emit_byte(0xab)
  }
}

///|
/// Saved callee-saved GPRs occupy fixed slots `[fp - 8 * (k + 1)]` at the top
/// of `[sp .. fp)`, keeping `slots 0 .. cache.peak` invariant for GC roots and OSR.
fn Asm::emit_callee_saves(
  self : Asm,
  store : Bool,
  unwind? : Array[@obj.UnwindDirective],
) -> Unit {
  let n = self.saved_regs.length()
  if n == 0 {
    return
  }
  if self.arm {
    let mut i = 0
    while i + 1 < n {
      let r1 = self.saved_regs[i]
      let r2 = self.saved_regs[i + 1]
      let pair_off = -(i + 2) // in 8-byte units from fp: -2, -4, ...
      let imm7 = (pair_off & 0x7f).reinterpret_as_uint()
      let op = if store { 0xa9000000U } else { 0xa9400000U }
      self.a.emit_word(
        op |
        (imm7 << 15) |
        (r2.reinterpret_as_uint() << 10) |
        (29U << 5) |
        r1.reinterpret_as_uint(),
      )
      if unwind is Some(u) {
        let pc = self.pc()
        u.push(
          UnwindDirective(
            pc,
            SaveRegister(Int, r2, cfa_offset=-16 - 8 * (i + 1)),
          ),
        )
        u.push(
          UnwindDirective(
            pc,
            SaveRegister(Int, r1, cfa_offset=-16 - 8 * (i + 2)),
          ),
        )
      }
      i += 2
    }
    if i < n {
      let r = self.saved_regs[i]
      let byte_off = -8 * (i + 1)
      let imm9 = (byte_off & 0x1ff).reinterpret_as_uint()
      let op = if store { 0xf8000000U } else { 0xf8400000U }
      self.a.emit_word(op | (imm9 << 12) | (29U << 5) | r.reinterpret_as_uint())
      if unwind is Some(u) {
        u.push(
          UnwindDirective(
            self.pc(),
            SaveRegister(Int, r, cfa_offset=-16 - 8 * (i + 1)),
          ),
        )
      }
    }
  } else {
    for i, r in self.saved_regs {
      let disp = -8 * (i + 1)
      if store {
        self.x.x86_emit_mov_m64_r64(5, disp, r)
        if unwind is Some(u) {
          u.push(
            UnwindDirective(
              self.pc(),
              SaveRegister(Int, r, cfa_offset=-16 - 8 * (i + 1)),
            ),
          )
        }
      } else {
        self.x.x86_emit_mov_r64_m64(r, 5, disp)
      }
    }
  }
}

///|
/// Slot 0 holds VMContext. The callee removes its aligned stack arguments.
fn Asm::ret(self : Asm, pop : Int32) -> Unit {
  self.emit_callee_saves(false)
  if self.arm {
    self.a.emit_word(0x910003bfU) // mov sp, fp
    self.a.emit_word(0xa8c17bfdU) // ldp fp, lr, [sp], #16
    self.adjust(pop, false)
    self.a.emit_word(@a64.AARCH64_RET)
  } else {
    self.x.x86_emit_gpr(Mov, R64, 4, 5)
    self.x.x86_emit_pop_r64(5)
    if pop == 0 {
      self.x.x86_emit_ret()
    } else {
      self.x.x86_emit_ret_pop(pop)
    }
  }
}

///|
fn Asm::adjust(self : Asm, bytes : Int32, subtract : Bool) -> Unit {
  if bytes == 0 {
    return
  }
  if self.arm {
    let op = if subtract { 0xd10003ffU } else { 0x910003ffU }
    if bytes >= 4096 {
      self.a.emit_word(
        op | 0x400000U | ((bytes / 4096).reinterpret_as_uint() << 10),
      )
    }
    if bytes % 4096 != 0 {
      self.a.emit_word(op | ((bytes % 4096).reinterpret_as_uint() << 10))
    }
  } else if subtract {
    self.x.x86_emit_sub_rsp_imm32(bytes)
  } else {
    self.x.x86_emit_add_rsp_imm32(bytes)
  }
}

///|
/// Return the aligned allocation and the total including saved registers.
fn frame_sizes(slots : Int32, arm~ : Bool) -> (Int32, Int32) raise CompileError {
  let bytes = (slots.to_int64() * 8L + 15L) / 16L * 16L
  let total = bytes + (if arm { 16L } else { 8L })
  guard total <= @types.I32_MAX.to_int64() else {
    raise CompileError("frame too large")
  }
  (bytes.to_int(), total.to_int())
}

///|
/// The frame high water mark is known only after emission. Prepend the
/// prologue and translate metadata offsets once. Local branches stay relative.
fn Asm::finish(
  self : Asm,
  slots : Int32,
) -> (@obj.UnlinkedCodeObject, Int32) raise Error {
  let (bytes, total) = frame_sizes(
    slots + self.saved_regs.length(),
    arm=self.arm,
  )
  let head = Asm::new(self.arm, saved_regs=self.saved_regs)
  let unwind : Array[@obj.UnwindDirective] = []
  if self.arm {
    head.a.emit_word(0xa9bf7bfdU)
    unwind.push(UnwindDirective(4, StackAlloc(size=16)))
    unwind.push(UnwindDirective(4, SaveRegister(Int, 29, cfa_offset=-16)))
    unwind.push(UnwindDirective(4, SaveRegister(Int, 30, cfa_offset=-8)))
    head.a.emit_word(0x910003fdU)
    unwind.push(UnwindDirective(8, SetFramePointer(Int, 29, cfa_offset=16)))
  } else {
    head.x.x86_emit_push_r64(5)
    unwind.push(UnwindDirective(1, StackAlloc(size=8)))
    unwind.push(UnwindDirective(1, SaveRegister(Int, 5, cfa_offset=-16)))
    head.x.x86_emit_gpr(Mov, R64, 5, 4)
    unwind.push(
      UnwindDirective(head.pc(), SetFramePointer(Int, 5, cfa_offset=16)),
    )
  }
  self.resolve()
  // Probe every page so even a large frame hits the native stack guard.
  let mut left = bytes
  while left > 0 {
    let step = if left >= 4096 { 4096 } else { left }
    head.adjust(step, true)
    unwind.push(UnwindDirective(head.pc(), StackAlloc(size=step)))
    if step == 4096 {
      head.store(if self.arm { 31 } else { 0 }, 0)
    }
    left -= step
  }
  head.emit_callee_saves(true, unwind~)
  let incoming_vmctx = if self.arm { 0 } else { 7 }
  if self.targets_reg.is_some() {
    // The instance binds the array once. Promotion changes individual slots.
    head.load_table(self.targets_reg.id(), incoming_vmctx, NovaTargets)
  }
  if self.mem0_reg.is_some() {
    head.load(self.mem0_reg.id(), incoming_vmctx, self.mem0_base_offset)
  }
  if self.vmctx_reg.is_some() {
    head.mov(self.vmctx_reg.id(), incoming_vmctx)
  }
  let delta = head.pc()
  let code = head.code()
  code.append(self.code())
  let relocations : Array[@obj.Relocation] = self.relocations.map(r => {
    Relocation(delta + r.offset, r.kind, r.target, addend=r.addend)
  })
  let traps : Array[@obj.TrapSite] = self.traps.map(t => {
    TrapSite(delta + t.offset, t.reason, source?=t.source)
  })
  let safepoints : Array[@obj.SafepointSite] = self.polls.map(off => {
    SafepointSite(delta + off, Cancellation, [])
  })
  let object = @obj.build(
    if self.arm {
      AArch64
    } else {
      X64
    },
    code,
    relocations~,
    traps~,
    safepoints~,
    unwind~,
  )
  (object.with_compact_sources(self.symbol, delta, self.sources[:]), total)
}

///|
fn Asm::resolve(self : Asm) -> Unit raise Error {
  if self.arm {
    if self.branches.is_empty() {
      return
    }
    let a = @a64.CodeBuffer(code=self.code())
    let wide = self.pc() >= 1 << 20 &&
      self.branches
      .iter()
      .any(pair => {
        let (at, label) = pair
        a.read_word(at) != @a64.AARCH64_BRANCH &&
        !@a64.branch_reaches(at, self.labels[label], 19)
      })
    if wide {
      self.widen_conditions(a)
    }
    for (at, label) in self.branches {
      let target = self.labels[label]
      guard target >= 0 else { raise CompileError("unbound AArch64 label") }
      if a.read_word(at) == @a64.AARCH64_BRANCH {
        @a64.patch_relative_branch(a, at, target, 26)
      } else if wide {
        @a64.patch_wide_conditional_branch(a, at, target)
      } else {
        @a64.patch_relative_branch(a, at, target, 19)
      }
    }
  } else {
    for (at, label) in self.branches {
      guard self.labels[label] >= 0 &&
        self.x.patch_rel32(at, at + 4, self.labels[label]) else {
        raise CompileError("invalid x64 branch")
      }
    }
  }
}

///|
/// Only a body with an out-of-range imm19 needs a second layout. Reserve
/// all its conditional extensions together so widening one edge cannot
/// push another out of range. Unconditional table entries stay one word.
fn Asm::widen_conditions(self : Asm, a : @a64.CodeBuffer) -> Unit {
  let words = self.pc() / 4
  let offsets = FixedArray::make(words + 1, 0)
  for (at, _) in self.branches {
    if a.read_word(at) != @a64.AARCH64_BRANCH {
      offsets[at / 4 + 1] = 4
    }
  }
  for i in 1..<=words {
    offsets[i] += offsets[i - 1] + 4
  }
  for _ in words..<(offsets[words] / 4) {
    a.emit_word(0U)
  }
  for i = words - 1; i >= 0; i = i - 1 {
    a.patch_word(offsets[i], a.read_word(i * 4))
  }
  for i, (at, label) in self.branches {
    self.branches[i] = (offsets[at / 4], label)
  }
  for i, at in self.labels {
    if at >= 0 {
      self.labels[i] = offsets[at / 4]
    }
  }
  for i, r in self.relocations {
    self.relocations[i] = Relocation(
      offsets[r.offset / 4],
      r.kind,
      r.target,
      addend=r.addend,
    )
  }
  for i, t in self.traps {
    self.traps[i] = TrapSite(offsets[t.offset / 4], t.reason, source?=t.source)
  }
  for i, at in self.polls {
    self.polls[i] = offsets[at / 4]
  }
  for i, site in self.sources {
    let offset = offsets[site.offset / 4]
    self.sources[i] = {
      ..site,
      offset,
      length: offsets[(site.offset + site.length) / 4] - offset,
    }
  }
}

///|
fn CacheState::poll(self : CacheState, symbol : @native.ExternalSymbol) -> Unit {
  // Entry and loop headers already have canonical homes. A cooperative
  // yield snapshots the root chain before transferring control to the host.
  let frame = self.enter_roots(self.next())
  let out = self.out
  out.load_vmctx_to(if out.arm { 0 } else { 7 })
  out.polls.push(out.pc())
  out.call(External(symbol))
  if frame is Some(slot) {
    self.leave_roots(slot)
  }
}

///|
/// Stage the new arguments below the frame. Save the return chain before
/// overwriting it and leave SP below the staged values until the last read.
fn Asm::prepare_tail_frame(
  self : Asm,
  incoming : Int32,
  outgoing : Int32,
) -> Unit {
  self.emit_callee_saves(false)
  if self.arm {
    self.load(14, 29, 0)
    self.load(30, 29, 8)
    self.imm(11, (16 + incoming - outgoing).to_int64())
    self.a.emit_word(0x8b0b03abU) // add x11, x29, x11
    for i in 0..<(outgoing / 8) {
      self.load(10, 31, i * 8)
      self.arm_mem(0xf9000000U, 10, 11, i)
    }
    self.a.emit_word(0x9100017fU) // mov sp, x11
    self.mov(29, 14)
  } else {
    self.load(10, 5, 0)
    self.load(11, 5, 8)
    self.x.x86_emit_lea_disp(R64, 5, 5, 8 + incoming - outgoing)
    self.x.x86_emit_mov_m64_r64(5, 0, 11)
    for i in 0..<(outgoing / 8) {
      self.load(11, 4, i * 8)
      self.x.x86_emit_mov_m64_r64(5, 8 + i * 8, 11)
    }
    self.mov(4, 5)
    self.mov(5, 10)
  }
}

///|
fn Asm::tail_call(
  self : Asm,
  index : Int32?,
  incoming : Int32,
  outgoing : Int32,
) -> Unit {
  self.prepare_tail_frame(incoming, outgoing)
  if index is Some(i) {
    let target = @obj.RelocationTarget::Code(CodeSymbol("wasm.func.\{i}"))
    if self.arm {
      self.relocations.push(Relocation(self.pc(), AArch64Jump26, target))
      self.a.emit_word(@a64.AARCH64_BRANCH)
    } else {
      self.x.emit_byte(0xe9)
      self.relocations.push(Relocation(self.pc(), X64PcRelative32, target))
      @x64.emit_u32_le(self.x, 0)
    }
  } else if self.arm {
    self.a.emit_word(@a64.encode_register_branch(16))
  } else {
    self.x.x86_emit_jmp_r64(0)
  }
}
