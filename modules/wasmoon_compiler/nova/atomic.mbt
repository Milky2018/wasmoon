///|
/// Preserve the original value in register 0 through a compare/exchange
/// retry. Register 2 holds the address, 11 the guest's input and 1 the update.
fn Compiler::emit_atomic(
  self : Compiler,
  op : @types.AtomicOpcode,
  memory : Int32,
  offset : Int64,
) -> Unit {
  let cache = self.cache
  let out = cache.out
  if op.operation is Fence {
    if out.arm {
      out.a.emit_word(0xd5033bbfU) // dmb ish
    } else {
      out.x.x86_emit_mfence()
    }
    return
  }
  let args = match op.operation {
    Load => 0
    CompareExchange | Wait => 2
    _ => 1
  }
  let i = cache.stack.length() - args - 1
  cache.read(cache.stack[i], 0)
  if op.width > 1 {
    // Alignment traps precede bounds traps, including on address wrap.
    out.mov(2, 0)
    out.add_immediate(offset.to_int() & (op.width - 1), false, dst=2)
    out.imm(1, op.width.to_int64() - 1L)
    out.binary(And, false, dst=2)
    out.test_zero(2)
    out.check(RawEq, UnalignedAtomic)
  }
  out.checked_address(self.ctx, memory, offset, op.width)
  if op.operation is Wait && !self.ctx.shared[memory] {
    out.trap(User(@runtime.WASM_TRAP_ATOMIC_WAIT_NON_SHARED_MEMORY))
    self.live = false
    return
  }
  if op.operation is Wait || op.operation is Notify {
    cache.sync()
    out.store(0, cache.homes[i] * 8)
    if op.operation is Notify {
      self.helper(AtomicNotify, [Imm(memory), Wide, Word])
    } else if op.width == 8 {
      self.helper(AtomicWait64, [Imm(memory), Wide, Wide, Wide])
    } else {
      self.helper(AtomicWait32, [Imm(memory), Wide, Word, Wide])
    }
    cache.result()
    return
  }
  out.mov(2, 0)
  if args > 0 {
    cache.take(11)
  }
  if args == 2 {
    cache.take(0)
  }
  ignore(cache.pop())
  if out.arm {
    out.arm_atomic(op)
  } else {
    out.x64_atomic(op)
  }
  if !(op.operation is Store) {
    cache.result()
  }
}

///|
fn Asm::atomic_update(self : Asm, op : @types.AtomicRmwOp, wide : Bool) -> Unit {
  let binary = match op {
    Add => Add
    Sub => Sub
    And => And
    Or => Or
    Xor => Xor
    Exchange => {
      self.mov(1, 11)
      return
    }
  }
  self.mov(1, 0)
  self.binary(binary, wide, dst=1, src=11)
}

///|
fn Asm::arm_atomic(self : Asm, op : @types.AtomicOpcode) -> Unit {
  let size = op.natural_alignment.reinterpret_as_uint() << 30
  match op.operation {
    Load => self.a.emit_word(size | 0x08dffc40U) // ldar r0, [x2]
    Store => self.a.emit_word(size | 0x089ffc4bU) // stlr r11, [x2]
    Rmw(_) | CompareExchange => {
      if op.operation is CompareExchange {
        if op.width < 8 {
          self.imm(1, (1L << (8 * op.width)) - 1L)
          self.binary(And, true)
        }
        self.cached_memory = -1
        self.mov(16, 0)
      }
      let retry = self.label()
      let done = self.label()
      self.bind_preserving_cache(retry)
      self.a.emit_word(size | 0x085ffc40U) // ldaxr r0, [x2]
      if op.operation is Rmw(update) {
        self.atomic_update(update, op.width == 8)
      } else {
        self.cmp(0, 16)
        self.jump(done, cond=RawNe)
        self.mov(1, 11)
      }
      self.a.emit_word(size | 0x0811fc41U) // stlxr w17, r1, [x2]
      self.cached_memory_has_len = false
      self.test_zero(17)
      self.jump(retry, cond=RawNe)
      self.bind_preserving_cache(done)
    }
    _ => abort("expected a memory operation")
  }
}

///|
fn Asm::x64_atomic(self : Asm, op : @types.AtomicOpcode) -> Unit {
  let width : @x64.X64AccessWidth = match op.width {
    1 => W8
    2 => W16
    4 => W32
    _ => W64
  }
  match op.operation {
    Load => self.scalar_memory(op.width, false)
    Store => self.x.x86_emit_xchg_memory(width, 2, 11)
    CompareExchange => {
      self.x.x86_emit_lock_cmpxchg(width, 2, 11)
      if op.width < 8 {
        self.imm(1, (1L << (8 * op.width)) - 1L)
        self.binary(And, true)
      }
    }
    Rmw(update) => {
      self.scalar_memory(op.width, false)
      let retry = self.label()
      self.bind_preserving_cache(retry)
      self.atomic_update(update, op.width == 8)
      self.x.x86_emit_lock_cmpxchg(width, 2, 1)
      self.jump(retry, cond=RawNe)
    }
    _ => abort("expected a memory operation")
  }
}
