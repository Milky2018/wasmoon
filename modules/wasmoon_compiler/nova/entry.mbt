///|
/// The fast path reads a target and a remaining budget from non-executable
/// instance storage. Only the resolver can publish a nonzero budget.
pub fn entry_stubs(
  arm : Bool,
  first : Int32,
  offsets : FixedArray[Int32],
) -> @obj.UnlinkedCodeObject raise Error {
  let out = Asm::new(arm)
  let shared = out.label()
  out.bind(shared)
  let tmp = if arm { 16 } else { 0 }
  let context = if arm { 0 } else { 7 }
  out.stub_address(context, "nova.context")
  out.load_table(11, context, NovaCells)
  if arm {
    out.a.emit_word(0x8b0a116bU) // add x11, x11, x10, lsl #4
  } else {
    out.mov(0, 10)
    out.x.x86_emit_gpr(Add, R64, 0, 0)
    out.x.x86_emit_lea_indexed(R64, 11, 11, 0, 3, 0)
  }
  out.load(tmp, 11, 8)
  // Both exhaustion states have a zero low word. Live budgets, including
  // refills below twice Int32::max_value, fit in 32 bits. Final -1 stays hot.
  out.test_zero(tmp)
  let cold = out.label()
  out.jump(cold, cond=RawEq)
  out.jump_to_body()
  out.bind(cold)
  out.stub_address(tmp, "nova.slow")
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
  out.finish_stub()
}

///|
/// Emit absolute relocations so the JIT can bind the template before
/// placing it in a batch, regardless of the distance to the target.
fn Asm::stub_address(self : Asm, reg : Int32, name : String) -> Unit {
  if self.arm {
    self.a.emit_word(0x58000040U | reg.reinterpret_as_uint()) // ldr xN, pc+8
    self.a.emit_word(0x14000003U) // skip the literal
    self.a.emit_word(0U)
    self.a.emit_word(0U)
  } else {
    self.x.x86_emit_mov_imm64(reg, 0L)
  }
  self.relocations.push(
    Relocation(self.pc() - 8, Absolute64, External(ExternalSymbol(name))),
  )
}

///|
fn Asm::finish_stub(self : Asm) -> @obj.UnlinkedCodeObject raise Error {
  self.resolve()
  @obj.build(
    if self.arm {
      AArch64
    } else {
      X64
    },
    if self.arm {
      self.a.code()
    } else {
      self.x.code()
    },
    relocations=self.relocations,
  )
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
/// internal ABI registers and call the resolver with loop ordinal zero.
/// The callback either publishes a target or unwinds through the bridge.
pub fn resolver_stub(arm : Bool) -> @obj.UnlinkedCodeObject raise Error {
  let out = Asm::new(arm)
  let regs = if arm {
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 30]
  } else {
    [7, 6, 2, 1, 8, 9, 12, 11]
  }
  let bytes = if arm { 224 } else { 200 }
  out.adjust(bytes, true)
  for i, r in regs {
    out.store(r, i * 8)
  }
  for i in 0..<8 {
    out.vector_slot(i, bytes - 128 + i * 16, true)
  }
  out.mov(if arm { 1 } else { 6 }, 10)
  out.imm(2, 0L)
  if arm {
    out.stub_address(16, "nova.bridge")
    out.a.emit_word(@a64.encode_register_branch(16, link=true))
  } else {
    out.stub_address(0, "nova.bridge")
    out.x.x86_emit_call_r64(0)
  }
  for i, r in regs {
    out.load(r, out.sp, i * 8)
  }
  for i in 0..<8 {
    out.vector_slot(i, bytes - 128 + i * 16, false)
  }
  out.adjust(bytes, false)
  out.jump_to_body()
  out.finish_stub()
}

///|
/// Budgets at or above this threshold reserve bit 0 of the 64-bit budget
/// cell to record that at least one invocation has returned or tail-called.
/// Smaller test budgets keep exact unit debits for deterministic OSR gates.
pub const RETURN_MARK_MIN_BUDGET : Int32 = 1024

///|
pub fn supports_return_mark(budget : Int32) -> Bool {
  budget >= RETURN_MARK_MIN_BUDGET
}

///|
pub fn initial_budget_cell(budget : Int32) -> Int64 {
  if supports_return_mark(budget) {
    budget.to_int64() & -2L
  } else {
    budget.to_int64()
  }
}

///|
/// Estimate work in emitted bytes, including Liftoff's allowances for
/// a call (1000) and the budget check (20). Fold the cost at compile time.
fn Compiler::debit(
  self : Compiler,
  loop_header? : Int32,
  osr~ : Int32? = None,
) -> Unit {
  guard self.budget is Some(budget) else { return }
  let out = self.cache.out
  let distance = match loop_header {
    Some(start) => out.pc() - start
    // A late return in a large dispatcher includes the code of untaken
    // arms in its offset. Bound that estimate so expensive bodies need
    // repeated calls to promote. Backedges still charge the full loop.
    None => out.pc().min(4 * 1024) + 1000
  }
  let raw_cost = (distance + 20).min((budget / 4).max(1))
  let mark = supports_return_mark(budget)
  let cost = if mark { ((raw_cost + 1) & -2).max(2) } else { raw_cost }
  out.debit(
    self.index,
    cost,
    osr,
    if loop_header is Some(_) {
      Backedge
    } else if mark {
      MarkedReturn
    } else {
      UnmarkedReturn
    },
  )
}

///|
fn Asm::load_table(
  self : Asm,
  dst : Int32,
  context : Int32,
  field : @layout.NativeLayoutField,
) -> Unit {
  let offset = field.offset()
  if self.arm && offset >= -256 && offset <= 255 {
    // NovaTargets sits exactly at the lower limit of LDUR's signed imm9.
    self.a.emit_word(
      0xf8400000U |
      ((offset & 0x1ff).reinterpret_as_uint() << 12) |
      (context.reinterpret_as_uint() << 5) |
      dst.reinterpret_as_uint(),
    )
  } else if self.arm {
    self.a.emit_word(
      0xd1000000U |
      ((-offset).reinterpret_as_uint() << 10) |
      (context.reinterpret_as_uint() << 5) |
      dst.reinterpret_as_uint(),
    )
    self.load(dst, dst, 0)
  } else {
    self.load(dst, context, offset)
  }
}

///|
priv enum DebitKind {
  Backedge
  MarkedReturn
  UnmarkedReturn
}

///|
/// Keep the low word zero for entry resolution. The negative high word
/// prevents later debits from overwriting the cause before reentry.
const BACKEDGE_EXHAUSTED : Int64 = -0x1_0000_0000L

///|
/// Preserve -1 if a nested call already promoted us.
/// When return marking is active, even debits preserve bit 0 across backedges
/// while non-exhausted returns set bit 0 (`odd - even != 0`).
fn Asm::debit(
  self : Asm,
  index : Int32,
  cost : Int32,
  osr : Int32?,
  kind : DebitKind,
) -> Unit {
  let vmctx = self.vmctx_source(11)
  self.load_table(11, vmctx, NovaCells)
  let offset = if self.arm && index >= 2048 {
    self.imm(0, index.to_int64() * 16L)
    self.binary(Add, true, dst=11, src=0)
    8
  } else {
    index * 16 + 8
  }
  self.load(0, 11, offset)
  let skip = self.label()
  if osr is None {
    self.test_zero(0, wide=true)
    self.jump(skip, cond=RawLe)
    if kind is MarkedReturn && !self.binary_immediate(Or, true, 0, 0, 1L) {
      abort("expected 64-bit immediate OR encoding for return mark")
    }
  }
  if self.arm && cost > 4095 {
    self.imm(1, cost.to_int64())
    self.binary(Sub, true)
    self.test_zero(0, wide=true)
  } else {
    self.add_immediate(-cost, true, flags=true)
  }
  if osr is Some(label) {
    // Let the resolver saturate the cell. This keeps the hot edge down
    // to a single conditional branch even for already-promoted frames.
    self.jump(label, cond=RawLe)
  } else {
    let save = self.label()
    self.jump(save, cond=RawGt)
    self.imm(0, if kind is Backedge { BACKEDGE_EXHAUSTED } else { 0L })
    self.bind_preserving_cache(save)
  }
  if self.arm {
    self.arm_mem(0xf9000000U, 0, 11, offset / 8)
  } else {
    self.x.x86_emit_mov_m64_r64(11, offset, 0)
  }
  self.bind_preserving_cache(skip)
}
