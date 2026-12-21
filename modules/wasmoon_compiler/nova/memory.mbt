///|
fn Asm::indexed_load(self : Asm, base : Int32, index : Int32) -> Unit {
  if self.arm && index >= 4096 {
    self.imm(1, index.to_int64() * 8L)
    self.binary(Add, true, dst=base)
    self.load(base, base, 0)
  } else {
    self.load(base, base, index * 8)
  }
}

///|
/// Fold the memory32 zero extension into the move or frame load.
fn CacheState::address32(self : CacheState, addr : Location) -> Unit {
  let out = self.out
  match addr {
    Reg(r) => out.mov(0, r, wide=false)
    Slot(i) if self.cached(i) => out.mov(0, self.local_reg(i), wide=false)
    Slot(i) if !out.arm || i < 2048 =>
      if out.arm {
        out.arm_mem(0xb9400000U, 0, out.sp, i * 2)
      } else {
        out.x.x86_emit_mov_r32_m32(0, out.sp, i * 8)
      }
    _ => {
      self.read(addr, 0)
      out.mov(0, 0, wide=false)
    }
  }
}

///|
fn CacheState::access(
  self : CacheState,
  ctx : Context,
  index : Int32,
  offset : Int64,
  bytes : Int32,
  store~ : Bool = false,
  signed~ : Bool = false,
) -> Unit {
  let out = self.out
  let value = if store { self.read_reg(self.pop(), 11) } else { -1 }
  let addr = self.pop()
  let end = offset + bytes.to_int64()
  let mut address_reg = -1
  let base = if ctx.memory64[index] {
    self.read(addr, 0)
    out.compute_end(true, offset, end)
    out.memory_base(ctx, index, check=true)
  } else if addr is Const(n) {
    let limit = (n & 0xffffffffL) + end
    out.imm(0, limit)
    // Only defined memories have a minimum established here by allocation.
    let defined = index -
      (ctx.memory64.length() - ctx.module_.memories.length())
    let proven = if defined >= 0 && !ctx.shared[index] {
      let mem = ctx.module_.memories[defined]
      limit <= mem.limits.min << mem.page_size_log2
    } else {
      false
    }
    out.memory_base(ctx, index, check=!proven)
  } else {
    // Operand homes can be reused. Only an unchanged local identifies the
    // same address, and a shared memory must still acquire its current length.
    let check = if addr is Slot(slot) && slot < self.base && !ctx.shared[index] {
      let covered = out.checked_local is Some((m, s, bound)) &&
        m == index &&
        s == slot &&
        end <= bound
      if !covered {
        out.checked_local = Some((index, slot, end))
      }
      !covered
    } else {
      true
    }
    if out.arm && offset == 0L {
      address_reg = match addr {
        Reg(r) => r
        Slot(i) if self.cached(i) => self.local_reg(i)
        _ => -1
      }
    }
    if check || address_reg < 0 {
      self.address32(addr)
      out.compute_end(false, offset, end)
    }
    out.memory_base(ctx, index, check~)
  }
  let reg = if store { value } else { self.reserve_result() }
  out.scalar_end(bytes, store, signed, reg, base, address_reg)
}

///|
fn Asm::checked_address(
  out : Asm,
  ctx : Context,
  index : Int32,
  offset : Int64,
  bytes : Int32,
) -> Unit {
  let wide = ctx.memory64[index]
  if !wide {
    out.mov(0, 0, wide=false)
  }
  out.compute_end(wide, offset, offset + bytes.to_int64())
  let base = out.memory_base(ctx, index, check=true)
  out.add_immediate(-bytes, true)
  out.binary(Add, true, src=base)
}

///|
fn Asm::compute_end(
  out : Asm,
  wide : Bool,
  offset : Int64,
  end_offset : Int64,
) -> Unit {
  if offset < 0L || end_offset <= 0L {
    // An unsigned offset beyond the native address space always traps.
    out.trap(MemoryOutOfBounds)
  } else if wide {
    out.imm(1, end_offset)
    out.binary(Add, true)
    out.cmp(0, 1)
    out.check(RawHs, MemoryOutOfBounds)
  } else if end_offset <= 4095L {
    out.add_immediate(end_offset.to_int(), true)
  } else {
    out.imm(1, end_offset)
    out.binary(Add, true)
  }
}

///|
/// Return the base register after checking the exclusive end in register 0.
/// Shared memories always acquire their current length.
fn Asm::memory_base(
  out : Asm,
  ctx : Context,
  index : Int32,
  check~ : Bool,
) -> Int32 {
  if out.cached_memory == index {
    if check {
      out.cmp(0, 17)
      out.check(RawLs, MemoryOutOfBounds)
    }
    return 16
  }
  out.load(2, out.sp, 0)
  if index == 0 {
    out.load(2, 2, ctx.memory0_offset)
  } else {
    out.load(2, 2, ctx.memories_offset)
    out.indexed_load(2, index)
  }
  let base = @layout.NativeLayoutField::MemoryBase.offset()
  if !check {
    out.load(1, 2, base)
    return 1
  }
  let length = @layout.NativeLayoutField::MemoryCurrentLength.offset()
  if out.arm && !ctx.shared[index] && base == 0 && length == 8 {
    out.a.emit_word(0xa9404450U) // ldp x16, x17, [x2]
    out.cached_memory = index
    out.cmp(0, 17)
    out.check(RawLs, MemoryOutOfBounds)
    return 16
  } else {
    if out.arm && ctx.shared[index] {
      out.mov(1, 2)
      out.add_immediate(length, true, dst=1)
      out.a.emit_word(0xc8dffc21U) // ldar x1, [x1]
    } else {
      out.load(1, 2, length)
    }
    out.cmp(0, 1)
    out.load(1, 2, base)
  }
  out.check(RawLs, MemoryOutOfBounds)
  1
}

///|
/// Address the scalar at base + end - width. The displacement undoes the
/// bounds check's width increment without a separate subtraction.
fn Asm::scalar_end(
  out : Asm,
  bytes : Int32,
  store : Bool,
  signed : Bool,
  reg : Int32,
  base : Int32,
  address_reg : Int32,
) -> Unit {
  if out.arm {
    let size = match bytes {
      1 => 0x38000000U
      2 => 0x78000000U
      4 => 0xb8000000U
      _ => 0xf8000000U
    }
    let op = if store { 0U } else if signed { 0x800000U } else { 0x400000U }
    if address_reg >= 0 {
      // [base, Wm, UXTW] uses the original memory32 address even if its
      // upper bits are dirty. The checked end is only needed by the guard.
      out.a.emit_word(
        size |
        op |
        0x204800U |
        (address_reg.reinterpret_as_uint() << 16) |
        (base.reinterpret_as_uint() << 5) |
        reg.reinterpret_as_uint(),
      )
      return
    }
    out.binary(Add, true, src=base)
    let disp = (-bytes & 511).reinterpret_as_uint()
    out.a.emit_word(size | op | (disp << 12) | reg.reinterpret_as_uint())
  } else if store {
    match bytes {
      1 => out.x.x86_emit_mov_m8_r8_indexed(1, 0, 0, -1, reg)
      2 => out.x.x86_emit_mov_m16_r16_indexed(1, 0, 0, -2, reg)
      4 => out.x.x86_emit_mov_m32_r32_indexed(1, 0, 0, -4, reg)
      _ => out.x.x86_emit_mov_m64_r64_indexed(1, 0, 0, -8, reg)
    }
  } else {
    match (bytes, signed) {
      (1, true) => out.x.x86_emit_movsx_r64_m8_indexed(reg, 1, 0, 0, -1)
      (2, true) => out.x.x86_emit_movsx_r64_m16_indexed(reg, 1, 0, 0, -2)
      (4, true) => out.x.x86_emit_movsxd_r64_m32_indexed(reg, 1, 0, 0, -4)
      (1, _) => out.x.x86_emit_movzx_r32_m8_indexed(reg, 1, 0, 0, -1)
      (2, _) => out.x.x86_emit_movzx_r32_m16_indexed(reg, 1, 0, 0, -2)
      (4, _) => out.x.x86_emit_mov_r32_m32_indexed(reg, 1, 0, 0, -4)
      _ => out.x.x86_emit_mov_r64_m64_indexed(reg, 1, 0, 0, -8)
    }
  }
}

///|
fn Asm::scalar_memory(out : Asm, bytes : Int32, store : Bool) -> Unit {
  if out.arm {
    let op = match bytes {
      1 => 0x39000000U
      2 => 0x79000000U
      4 => 0xb9000000U
      _ => 0xf9000000U
    }
    if store {
      out.arm_mem(op, 11, 0, 0)
    } else {
      out.arm_mem(op | 0x400000U, 0, 0, 0)
    }
  } else if store {
    match bytes {
      1 => out.x.x86_emit_mov_m8_r8(0, 0, 11)
      2 => out.x.x86_emit_mov_m16_r16(0, 0, 11)
      4 => out.x.x86_emit_mov_m32_r32(0, 0, 11)
      _ => out.x.x86_emit_mov_m64_r64(0, 0, 11)
    }
  } else {
    match bytes {
      1 => out.x.x86_emit_movzx_r32_m8(0, 0, 0)
      2 => out.x.x86_emit_movzx_r32_m16(0, 0, 0)
      4 => out.x.x86_emit_mov_r32_m32(0, 0, 0)
      _ => out.x.x86_emit_mov_r64_m64(0, 0, 0)
    }
  }
}

///|
fn Compiler::global_access(self : Compiler, i : Int32, store : Bool) -> Unit {
  let ty = self.ctx.globals[i]
  let out = self.cache.out
  out.load(0, out.sp, 0)
  out.load(0, 0, self.ctx.globals_offset)
  out.imm(
    1,
    i.to_int64() *
    @layout.NativeLayoutField::GlobalValueStride.offset().to_int64(),
  )
  out.binary(Add, true)
  out.load(0, 0, 0)
  if ty is V128 {
    if store {
      self.cache.take(0)
    }
    out.vector_memory(store)
    if !store {
      self.cache.vector_result(0)
    }
    return
  }
  if store {
    self.cache.take(1)
    if ty is I32 || ty is F32 {
      out.mov(1, 1, wide=false)
    }
    if out.arm {
      out.arm_mem(0xf9000000U, 1, 0, 0)
    } else {
      out.x.x86_emit_mov_m64_r64(0, 0, 1)
    }
  } else {
    out.load(0, 0, 0)
    if value_kind(ty) is GcRef64 {
      self.cache.root_result()
    } else {
      self.cache.result()
    }
  }
}
