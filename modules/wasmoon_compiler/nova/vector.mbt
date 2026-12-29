///|
fn Asm::stack_address(self : Asm, dst : Int32, offset : Int32) -> Unit {
  if !self.arm {
    self.x.x86_emit_lea_disp(R64, dst, 4, offset)
  } else if offset >= 1 << 24 {
    // The two ADD immediates below cover only the low 24 bits.
    self.imm(dst, offset.to_int64())
    let r = dst.reinterpret_as_uint()
    self.a.emit_word(0x8b2063e0U | (r << 16) | r) // add Xd, sp, Xd
  } else {
    self.a.emit_word(
      0x910003e0U |
      ((offset % 4096).reinterpret_as_uint() << 10) |
      dst.reinterpret_as_uint(),
    )
    if offset >= 4096 {
      self.a.emit_word(
        0x91400000U |
        ((offset / 4096).reinterpret_as_uint() << 10) |
        (dst * 33).reinterpret_as_uint(),
      )
    }
  }
}

///|
fn Asm::vector_slot(
  self : Asm,
  reg : Int32,
  offset : Int32,
  store : Bool,
) -> Unit {
  if self.arm {
    let op = if store { 0x3d800000U } else { 0x3dc00000U }
    if offset % 16 == 0 {
      self.arm_mem(op, reg, 31, offset / 16)
    } else {
      self.cached_memory_has_len = false
      self.stack_address(17, offset)
      self.arm_mem(op, reg, 17, 0)
    }
  } else if store {
    self.x.x86_emit_movdqu_m128_xmm(4, offset, reg)
  } else {
    self.x.x86_emit_movdqu_xmm_m128(reg, 4, offset)
  }
}

///|
fn CacheState::vector_result(self : CacheState, reg : Int32) -> Unit {
  self.out.vector_slot(reg, self.next() * 8, true)
  self.push_home(V128)
}

///|
fn Asm::vector_op(self : Asm, op : @lowering.VectorOp) -> Unit raise Error {
  self.cached_memory = -1
  let emit = match self.encode_vector {
    Some(emit) => emit
    None => {
      let f = if self.arm {
        @arm_encoding.vector_encoder(self.code)
      } else {
        @x_encoding.vector_encoder(self.code)
      }
      self.encode_vector = Some(f)
      f
    }
  }
  emit(op)
}

///|
fn Asm::vector_memory(self : Asm, store : Bool) -> Unit {
  if self.arm {
    self.arm_mem(if store { 0x3d800000U } else { 0x3dc00000U }, 0, 0, 0)
  } else if store {
    self.x.x86_emit_movdqu_m128_xmm(0, 0, 0)
  } else {
    self.x.x86_emit_movdqu_xmm_m128(0, 0, 0)
  }
}

///|
fn Compiler::vector(
  self : Compiler,
  op : @lowering.VectorOp,
) -> Unit raise Error {
  let cache = self.cache
  let out = cache.out
  // Target-specific sequences may use integer scratch registers.
  cache.sync()
  match op {
    Splat(lane) => {
      cache.take(0)
      if !lane.is_integer() {
        out.fp_inputs(lane is F64x2, true)
      }
    }
    ReplaceLane(lane, _) => {
      cache.take(0)
      if !lane.is_integer() {
        if out.arm {
          out.a.emit_word(if lane is F64x2 { 0x9e670001U } else { 0x1e270001U })
        } else {
          out.x.x86_emit_movq_xmm_r64(1, 0)
        }
      }
      cache.take(0)
    }
    IntShift(_, _) => {
      cache.take(0)
      cache.take(0)
    }
    FloatTernary(_, _) | Bitwise(BitSelect) | Relaxed(Dot8To32AddSigned) => {
      cache.take(2)
      cache.take(1)
      cache.take(0)
    }
    Predicate(_)
    | IntUnary(_, _)
    | FloatUnary(_, _)
    | Bitwise(Not)
    | ExtractLane(_, _, _) => cache.take(0)
    Convert(kind) if !(kind is Narrow(_, _)) => cache.take(0)
    _ => {
      cache.take(1)
      cache.take(0)
    }
  }
  out.vector_op(op)
  if self.ctx.canonical {
    match op {
      FloatUnary(_, Absolute | Negate)
      | FloatBinary(_, PseudoMin | PseudoMax) => ()
      FloatUnary(lane, _) | FloatBinary(lane, _) | FloatTernary(lane, _) =>
        out.canonical_vector(lane is F64x2)
      Convert(PromoteLowF32x4) => out.canonical_vector(true)
      Convert(DemoteZeroF64x2) => out.canonical_vector(false)
      _ => ()
    }
  }
  match op {
    Predicate(_) => cache.result()
    ExtractLane(lane, _, _) => {
      if !lane.is_integer() {
        if out.arm {
          out.a.emit_word(if lane is F64x2 { 0x9e660060U } else { 0x1e260060U })
        } else {
          out.x.x86_emit_movq_r64_xmm(0, 3)
        }
      }
      cache.result()
    }
    _ => cache.vector_result(3)
  }
}

///|
/// Select the canonical bit pattern only in lanes unequal to themselves.
fn Asm::canonical_vector(self : Asm, wide : Bool) -> Unit {
  self.imm(0, if wide { 0x7ff8000000000000L } else { 0x7fc000007fc00000L })
  if self.arm {
    self.a.emit_word(if wide { 0x4e63e462U } else { 0x4e23e462U }) // fcmeq v2, v3, v3
    self.a.emit_word(0x4e080c01U) // dup v1.2d, x0
    self.a.emit_word(0x6ee21c23U) // bif v3.16b, v1.16b, v2.16b
  } else {
    self.x.x86_emit_movq_xmm_r64(0, 0)
    self.x.x86_emit_shufps_xmm_xmm_imm8(0, 0, 0x44)
    self.x.x86_emit_xmm(Movaps, 1, 3)
    if wide {
      self.x.x86_emit_cmppd_xmm_xmm_imm8(1, 3, 0)
    } else {
      self.x.x86_emit_cmpps_xmm_xmm_imm8(1, 3, 0)
    }
    self.x.x86_emit_xmm(Andps, 3, 1)
    self.x.x86_emit_xmm(Andnps, 1, 0)
    self.x.x86_emit_xmm(Orps, 3, 1)
  }
}

///|
fn Compiler::vector_access(
  self : Compiler,
  m : Int32,
  k : Int64,
  bytes : Int32,
  store~ : Bool = false,
  transform~ : @lowering.VectorOp? = None,
) -> Unit raise Error {
  let cache = self.cache
  let out = cache.out
  cache.sync()
  if store {
    cache.take(0)
    if transform is Some(op) {
      out.vector_op(op)
      out.mov(11, 0)
    }
  } else if transform is Some(ReplaceLane(_, _)) {
    cache.take(0)
  }
  cache.take(0)
  out.checked_address(self.ctx, m, k, bytes, allow_guard=true)
  if bytes == 16 {
    out.vector_memory(store)
    if !store {
      cache.vector_result(0)
    }
    return
  }
  out.scalar_memory(bytes, store)
  if store {
    return
  }
  if transform is Some(op) {
    if op is Convert(_) {
      out.fp_inputs(true, true)
    }
    out.vector_op(op)
    cache.vector_result(3)
  } else {
    out.fp_inputs(true, true)
    cache.vector_result(0)
  }
}
