///|
/// The fast path reads a target and a remaining budget from non-executable
/// instance storage. Only the resolver can publish a nonzero budget.
pub fn entry_stubs(
  arm : Bool,
  context : Int64,
  cells : Int64,
  first : Int32,
  offsets : FixedArray[Int32],
  slow : Int64,
) -> Array[Byte] raise Error {
  let out = Asm::new(arm)
  let shared = out.label()
  out.bind(shared)
  let tmp = if arm { 16 } else { 0 }
  out.imm(if arm { 0 } else { 7 }, context)
  out.imm(11, cells)
  if arm {
    out.a.emit_word(0x8b0a116bU) // add x11, x11, x10, lsl #4
  } else {
    out.mov(0, 10)
    out.x.x86_emit_gpr(Add, R64, 0, 0)
    out.x.x86_emit_lea_indexed(R64, 11, 11, 0, 3, 0)
  }
  out.load(tmp, 11, 8)
  out.test_zero(tmp, wide=true)
  let cold = out.label()
  out.jump(cold, cond=RawEq)
  out.jump_to_body()
  out.bind(cold)
  out.imm(tmp, slow)
  if arm {
    out.a.emit_word(@a64.encode_register_branch(tmp))
  } else {
    out.x.x86_emit_jmp_r64(tmp)
  }
  for index in first..<offsets.length() {
    offsets[index] = out.pc()
    out.imm(10, index.to_int64())
    out.jump(shared)
  }
  out.resolve()
  if arm {
    out.a.code()
  } else {
    out.x.code()
  }
}

///|
fn Asm::jump_to_body(self : Asm) -> Unit {
  self.load(11, 11, 0)
  if self.arm {
    self.a.emit_word(@a64.encode_register_branch(11))
  } else {
    self.x.x86_emit_jmp_r64(11)
  }
}

///|
/// Shared cold path. Leave caller stack arguments untouched, spill the
/// internal ABI registers and call an ordinary (i32) -> () host bridge.
/// The callback either publishes a target or unwinds through the bridge.
pub fn resolver_stub(arm : Bool, bridge : Int64) -> Array[Byte] {
  let out = Asm::new(arm)
  let regs = if arm {
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 30]
  } else {
    [7, 6, 2, 1, 8, 9, 12, 11]
  }
  let bytes = if arm { 160 } else { 136 }
  out.adjust(bytes, true)
  for i, r in regs {
    out.store(r, i * 8)
  }
  for i in 0..<8 {
    out.fp_slot(i, bytes - 64 + i * 8, true)
  }
  out.mov(if arm { 1 } else { 6 }, 10)
  if arm {
    out.imm(16, bridge)
    out.a.emit_word(@a64.encode_register_branch(16, link=true))
  } else {
    out.imm(0, bridge)
    out.x.x86_emit_call_r64(0)
  }
  for i, r in regs {
    out.load(r, out.sp, i * 8)
  }
  for i in 0..<8 {
    out.fp_slot(i, bytes - 64 + i * 8, false)
  }
  out.adjust(bytes, false)
  out.jump_to_body()
  if arm {
    out.a.code()
  } else {
    out.x.code()
  }
}

///|
/// Estimate work in emitted bytes, including Liftoff's allowances for
/// a call (1000) and the budget check (20). Fold the cost at compile time.
fn Compiler::debit(self : Compiler, loop_header? : Int32) -> Unit {
  guard self.heat is Some((cell, budget)) else { return }
  let out = self.cache.out
  let distance = match loop_header {
    Some(start) => out.pc() - start
    None => out.pc() + 1000
  }
  let cost = (distance + 20).min((budget / 4).max(1))
  out.debit(cell, cost)
}

///|
/// Saturate at zero and preserve -1 if a nested call already promoted us.
/// TODO(OSR): transfer live values to an optimized loop header.
fn Asm::debit(self : Asm, cell : Int64, cost : Int32) -> Unit {
  self.imm(11, cell)
  self.load(0, 11, 8)
  self.test_zero(0, wide=true)
  let skip = self.label()
  self.jump(skip, cond=RawLe)
  if self.arm && cost > 4095 {
    self.imm(1, cost.to_int64())
    self.binary(Sub, true)
  } else {
    self.add_immediate(-cost, true)
  }
  self.test_zero(0, wide=true)
  let save = self.label()
  self.jump(save, cond=RawGe)
  self.imm(0, 0L)
  self.bind(save)
  if self.arm {
    self.arm_mem(0xf9000000U, 0, 11, 1)
  } else {
    self.x.x86_emit_mov_m64_r64(11, 8, 0)
  }
  self.bind(skip)
}
