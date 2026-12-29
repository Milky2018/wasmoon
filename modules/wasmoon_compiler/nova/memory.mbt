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
fn CacheState::address32(
  self : CacheState,
  addr : Location,
  reg : Int32,
) -> Unit {
  let out = self.out
  if reg >= 0 {
    out.mov(0, reg, wide=false)
    return
  }
  match addr {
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
/// Return a base register holding `memory0_base` without bounds checking.
fn Asm::mem0_base(out : Asm, ctx : Context) -> Int32 {
  if out.mem0_reg >= 0 {
    return out.mem0_reg
  }
  if out.arm && out.cached_memory == 0 {
    return 16
  }
  let vmctx = out.vmctx_source(2)
  if out.arm {
    out.load(16, vmctx, ctx.memory0_base_offset)
    out.cached_memory = 0
    out.cached_memory_has_len = false
    16
  } else {
    out.load(1, vmctx, ctx.memory0_base_offset)
    1
  }
}

///|
fn Asm::x64_mem_disp(
  out : Asm,
  bytes : Int32,
  store : Bool,
  signed : Bool,
  fp : Bool,
  reg : Int32,
  base : Int32,
  disp : Int32,
) -> Unit {
  if fp {
    if store {
      if bytes == 8 {
        out.x.x86_emit_movsd_m64_xmm(base, disp, reg)
      } else {
        out.x.x86_emit_movss_m32_xmm(base, disp, reg)
      }
    } else if bytes == 8 {
      out.x.x86_emit_movsd_xmm_m64(reg, base, disp)
    } else {
      out.x.x86_emit_movss_xmm_m32(reg, base, disp)
    }
  } else if store {
    match bytes {
      1 => out.x.x86_emit_mov_m8_r8(base, disp, reg)
      2 => out.x.x86_emit_mov_m16_r16(base, disp, reg)
      4 => out.x.x86_emit_mov_m32_r32(base, disp, reg)
      _ => out.x.x86_emit_mov_m64_r64(base, disp, reg)
    }
  } else {
    match (bytes, signed) {
      (1, true) => out.x.x86_emit_movsx_r64_m8(reg, base, disp)
      (2, true) => out.x.x86_emit_movsx_r64_m16(reg, base, disp)
      (4, true) => out.x.x86_emit_movsxd_r64_m32(reg, base, disp)
      (1, _) => out.x.x86_emit_movzx_r32_m8(reg, base, disp)
      (2, _) => out.x.x86_emit_movzx_r32_m16(reg, base, disp)
      (4, _) => out.x.x86_emit_mov_r32_m32(reg, base, disp)
      _ => out.x.x86_emit_mov_r64_m64(reg, base, disp)
    }
  }
}

///|
fn Asm::x64_mem_indexed(
  out : Asm,
  bytes : Int32,
  store : Bool,
  signed : Bool,
  fp : Bool,
  reg : Int32,
  base : Int32,
  index : Int32,
  disp : Int32,
) -> Unit {
  if fp {
    if store {
      if bytes == 8 {
        out.x.x86_emit_movsd_m64_xmm_indexed(base, index, 0, disp, reg)
      } else {
        out.x.x86_emit_movss_m32_xmm_indexed(base, index, 0, disp, reg)
      }
    } else if bytes == 8 {
      out.x.x86_emit_movsd_xmm_m64_indexed(reg, base, index, 0, disp)
    } else {
      out.x.x86_emit_movss_xmm_m32_indexed(reg, base, index, 0, disp)
    }
  } else if store {
    match bytes {
      1 => out.x.x86_emit_mov_m8_r8_indexed(base, index, 0, disp, reg)
      2 => out.x.x86_emit_mov_m16_r16_indexed(base, index, 0, disp, reg)
      4 => out.x.x86_emit_mov_m32_r32_indexed(base, index, 0, disp, reg)
      _ => out.x.x86_emit_mov_m64_r64_indexed(base, index, 0, disp, reg)
    }
  } else {
    match (bytes, signed) {
      (1, true) =>
        out.x.x86_emit_movsx_r64_m8_indexed(reg, base, index, 0, disp)
      (2, true) =>
        out.x.x86_emit_movsx_r64_m16_indexed(reg, base, index, 0, disp)
      (4, true) =>
        out.x.x86_emit_movsxd_r64_m32_indexed(reg, base, index, 0, disp)
      (1, _) => out.x.x86_emit_movzx_r32_m8_indexed(reg, base, index, 0, disp)
      (2, _) => out.x.x86_emit_movzx_r32_m16_indexed(reg, base, index, 0, disp)
      (4, _) => out.x.x86_emit_mov_r32_m32_indexed(reg, base, index, 0, disp)
      _ => out.x.x86_emit_mov_r64_m64_indexed(reg, base, index, 0, disp)
    }
  }
}

///|
/// Direct guard-paged `memory 0` load/store without software bounds checks.
/// The 8 GiB + 64 KiB `PROT_NONE` / `PAGE_NOACCESS` reservation catches every
/// out-of-bounds `(uint64_t)(uint32_t)addr + (uint64_t)offset` in hardware.
fn CacheState::guarded_mem0_scalar(
  self : CacheState,
  ctx : Context,
  offset : Int64,
  bytes : Int32,
  store : Bool,
  signed : Bool,
  fp : Bool,
  target_slot~ : Int32 = -1,
) -> Unit {
  let out = self.out
  let mut use_fp = fp
  let val_reg = if store {
    if fp {
      match self.stack[self.stack.length() - 1] {
        Const(_) | Reg(_) => {
          use_fp = false
          self.read_reg(self.pop(), 11)
        }
        _ => self.float_store_reg(2, bytes == 8)
      }
    } else {
      self.read_reg(self.pop(), 11)
    }
  } else {
    -1
  }
  let addr = self.pop()
  let areg = if addr is Const(_) { -1 } else { self.resident_reg(addr) }
  let addr_pin = if !use_fp && areg >= 0 {
    let pid = self.gpr.to_pid[areg]
    if pid >= 0 {
      1 << pid
    } else {
      0
    }
  } else {
    0
  }
  let base = out.mem0_base(ctx)
  let reg = if store {
    val_reg
  } else if use_fp {
    self.float_result(bytes == 8, target_slot~)
  } else {
    self.reserve_result(pinned_mask=addr_pin, target_slot~)
  }
  if out.arm {
    let (arm_scaled_op, arm_reg_op) = if use_fp {
      if bytes == 8 {
        if store {
          (0xfd000000U, 0xfc200000U)
        } else {
          (0xfd400000U, 0xfc600000U)
        }
      } else if store {
        (0xbd000000U, 0xbc200000U)
      } else {
        (0xbd400000U, 0xbc600000U)
      }
    } else {
      let size = match bytes {
        1 => 0x38000000U
        2 => 0x78000000U
        4 => 0xb8000000U
        _ => 0xf8000000U
      }
      let opc = if store { 0U } else if signed { 0x800000U } else { 0x400000U }
      (size | 0x01000000U | opc, size | 0x00200000U | opc)
    }
    let width64 = bytes.to_int64()
    if addr is Const(n) {
      let eff = (n & 0xffffffffL) + offset
      if eff % width64 == 0L && eff / width64 < 4096L {
        let imm12 = (eff / width64).to_int().reinterpret_as_uint()
        out.a.emit_word(
          arm_scaled_op |
          (imm12 << 10) |
          (base.reinterpret_as_uint() << 5) |
          reg.reinterpret_as_uint(),
        )
      } else {
        out.imm(0, eff)
        out.a.emit_word(
          arm_reg_op |
          0x6800U |
          (base.reinterpret_as_uint() << 5) |
          reg.reinterpret_as_uint(),
        )
      }
    } else if offset == 0L {
      let w_idx = if areg >= 0 {
        areg
      } else {
        self.address32(addr, -1)
        0
      }
      out.a.emit_word(
        arm_reg_op |
        0x4800U |
        (w_idx.reinterpret_as_uint() << 16) |
        (base.reinterpret_as_uint() << 5) |
        reg.reinterpret_as_uint(),
      )
    } else if offset % width64 == 0L && offset / width64 < 4096L {
      let w_idx = if areg >= 0 {
        areg
      } else {
        self.address32(addr, -1)
        0
      }
      out.a.emit_word(
        0x8b204000U |
        (w_idx.reinterpret_as_uint() << 16) |
        (base.reinterpret_as_uint() << 5),
      )
      let imm12 = (offset / width64).to_int().reinterpret_as_uint()
      out.a.emit_word(arm_scaled_op | (imm12 << 10) | reg.reinterpret_as_uint())
    } else {
      self.address32(addr, areg)
      if offset < 1L << 24 {
        let lo = (offset & 0xfffL).to_int()
        let hi = (offset >> 12).to_int()
        if lo != 0 {
          out.add_immediate(lo, true)
        }
        if hi != 0 {
          out.a.emit_word(0x91400000U | (hi.reinterpret_as_uint() << 10))
        }
      } else {
        out.imm(1, offset)
        out.binary(Add, true)
      }
      out.a.emit_word(
        arm_reg_op |
        0x6800U |
        (base.reinterpret_as_uint() << 5) |
        reg.reinterpret_as_uint(),
      )
    }
  } else if addr is Const(n) {
    let eff = (n & 0xffffffffL) + offset
    if eff <= 0x7fffffffL {
      out.x64_mem_disp(bytes, store, signed, use_fp, reg, base, eff.to_int())
    } else {
      out.imm(0, eff)
      out.x64_mem_indexed(bytes, store, signed, use_fp, reg, base, 0, 0)
    }
  } else {
    self.address32(addr, areg)
    if offset <= 0x7fffffffL {
      out.x64_mem_indexed(
        bytes,
        store,
        signed,
        use_fp,
        reg,
        base,
        0,
        offset.to_int(),
      )
    } else {
      out.imm(2, offset)
      out.binary(Add, true, dst=0, src=2)
      out.x64_mem_indexed(bytes, store, signed, use_fp, reg, base, 0, 0)
    }
  }
}

///|
fn CacheState::float_access(
  self : CacheState,
  ctx : Context,
  index : Int32,
  offset : Int64,
  bytes : Int32,
  store~ : Bool = false,
  target_slot~ : Int32 = -1,
) -> Unit {
  if ctx.use_guard_pages(index) && offset >= 0L && offset <= 0xffffffffL {
    self.guarded_mem0_scalar(
      ctx,
      offset,
      bytes,
      store,
      false,
      true,
      target_slot~,
    )
    return
  }
  self.access(ctx, index, offset, bytes, store~, fp=true, target_slot~)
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
  fp~ : Bool = false,
  target_slot~ : Int32 = -1,
) -> Unit {
  if ctx.use_guard_pages(index) && offset >= 0L && offset <= 0xffffffffL {
    self.guarded_mem0_scalar(
      ctx,
      offset,
      bytes,
      store,
      signed,
      fp,
      target_slot~,
    )
    return
  }
  let out = self.out
  let mut use_fp = fp
  let value = if store {
    if fp {
      match self.stack[self.stack.length() - 1] {
        Const(_) | Reg(_) => {
          use_fp = false
          self.read_reg(self.pop(), 11)
        }
        _ => self.float_store_reg(2, bytes == 8)
      }
    } else {
      self.read_reg(self.pop(), 11)
    }
  } else {
    -1
  }
  let addr = self.pop()
  let local_slot = self.local_slot_of(addr)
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
    let check = if local_slot > 0 && !ctx.shared[index] {
      let covered = out.checked_local is Some((m, s, bound)) &&
        m == index &&
        s == local_slot &&
        end <= bound
      if !covered {
        out.checked_local = Some((index, local_slot, end))
      }
      !covered
    } else {
      true
    }
    let reg = self.resident_reg(addr)
    if out.arm && offset == 0L {
      address_reg = reg
    }
    if check || address_reg < 0 {
      self.address32(addr, reg)
      out.compute_end(false, offset, end)
    }
    out.memory_base(ctx, index, check~)
  }
  let addr_pin = if !use_fp && address_reg >= 0 {
    let pid = self.gpr.to_pid[address_reg]
    if pid >= 0 {
      1 << pid
    } else {
      0
    }
  } else {
    0
  }
  let reg = if store {
    value
  } else if use_fp {
    self.float_result(bytes == 8, target_slot~)
  } else {
    self.reserve_result(pinned_mask=addr_pin, target_slot~)
  }
  out.scalar_end(bytes, store, signed, use_fp, reg, base, address_reg)
}

///|
fn Asm::checked_address(
  out : Asm,
  ctx : Context,
  index : Int32,
  offset : Int64,
  bytes : Int32,
  allow_guard~ : Bool = false,
) -> Unit {
  if allow_guard &&
    ctx.use_guard_pages(index) &&
    offset >= 0L &&
    offset <= 0xffffffffL {
    out.mov(0, 0, wide=false)
    if offset > 0L {
      if offset <= 4095L {
        out.add_immediate(offset.to_int(), true)
      } else {
        out.imm(1, offset)
        out.binary(Add, true)
      }
    }
    let base = out.mem0_base(ctx)
    out.binary(Add, true, src=base)
    return
  }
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
  if out.cached_memory == index && (!check || out.cached_memory_has_len) {
    if check {
      out.cmp(0, 17)
      out.check(RawLs, MemoryOutOfBounds)
    }
    return 16
  }
  let vmctx = out.vmctx_source(2)
  if index == 0 {
    out.load(2, vmctx, ctx.memory0_offset)
  } else {
    out.load(2, vmctx, ctx.memories_offset)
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
    out.cached_memory_has_len = true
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
  fp : Bool,
  reg : Int32,
  base : Int32,
  address_reg : Int32,
) -> Unit {
  if out.arm {
    let size = if fp {
      if bytes == 8 {
        0xfc000000U
      } else {
        0xbc000000U
      }
    } else {
      match bytes {
        1 => 0x38000000U
        2 => 0x78000000U
        4 => 0xb8000000U
        _ => 0xf8000000U
      }
    }
    let op = if store {
      0U
    } else if !fp && signed {
      0x800000U
    } else {
      0x400000U
    }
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
  } else {
    out.x64_mem_indexed(bytes, store, signed, fp, reg, 1, 0, -bytes)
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
  let fp_src = if store && (ty is F32 || ty is F64) {
    self.cache.float_store_reg(2, ty is F64)
  } else {
    -1
  }
  let vmctx = out.vmctx_source(0)
  if self.ctx.inline_globals_offset >= 0 {
    out.load(
      0,
      vmctx,
      self.ctx.inline_globals_offset + i * self.ctx.global_value_stride,
    )
  } else {
    out.load(0, vmctx, self.ctx.globals_offset)
    out.indexed_load(0, i)
  }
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
  if ty is F32 || ty is F64 {
    let wide = ty is F64
    if store {
      if out.arm {
        out.arm_mem(if wide { 0xfd000000U } else { 0xbd000000U }, fp_src, 0, 0)
      } else if wide {
        out.x.x86_emit_movsd_m64_xmm(0, 0, fp_src)
      } else {
        out.x.x86_emit_movss_m32_xmm(0, 0, fp_src)
      }
    } else {
      let dst = self.cache.float_result(
        wide,
        target_slot=self.next_target_slot(),
      )
      if out.arm {
        out.arm_mem(if wide { 0xfd400000U } else { 0xbd400000U }, dst, 0, 0)
      } else if wide {
        out.x.x86_emit_movsd_xmm_m64(dst, 0, 0)
      } else {
        out.x.x86_emit_movss_xmm_m32(dst, 0, 0)
      }
    }
    return
  }
  if store {
    self.cache.take(1)
    if ty is I32 {
      out.mov(1, 1, wide=false)
    }
    if out.arm {
      out.arm_mem(0xf9000000U, 1, 0, 0)
    } else {
      out.x.x86_emit_mov_m64_r64(0, 0, 1)
    }
  } else if value_kind(ty) is GcRef64 {
    out.load(0, 0, 0)
    self.cache.root_result()
  } else {
    let dst = self.cache.reserve_result(target_slot=self.next_target_slot())
    out.load(dst, 0, 0)
  }
}
