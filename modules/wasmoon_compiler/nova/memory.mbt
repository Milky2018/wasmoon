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
/// Check the exclusive end, including carry for memory64.
/// Read the descriptor on every access, including after calls to the host.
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
  if store {
    self.take(11)
  }
  self.take(0)
  out.checked_address(ctx, index, offset, bytes)
  out.scalar_memory(bytes, store)
  if !store {
    if signed {
      out.sign_extend(bytes * 8, true)
    }
    self.result()
  }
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
  let end_offset = offset + bytes.to_int64()
  if end_offset <= 0L {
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
  out.load(2, out.sp, 0)
  if index == 0 {
    out.load(2, 2, ctx.memory0_offset)
  } else {
    out.load(2, 2, ctx.memories_offset)
    out.indexed_load(2, index)
  }
  let length = @layout.NativeLayoutField::MemoryCurrentLength.offset()
  if out.arm && ctx.shared[index] {
    out.mov(1, 2)
    out.add_immediate(length, true, dst=1)
    out.a.emit_word(0xc8dffc21U) // ldar x1, [x1]
  } else {
    out.load(1, 2, length)
  }
  out.cmp(0, 1)
  out.check(RawLs, MemoryOutOfBounds)
  out.add_immediate(-bytes, true)
  out.load(1, 2, @layout.NativeLayoutField::MemoryBase.offset())
  out.binary(Add, true)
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
