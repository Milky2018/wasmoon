///|
/// The scalar cache stores raw bits, including NaN payloads and signed zero.
priv enum FloatOp {
  Plus
  Minus
  Times
  Divide
  Min
  Max
  Root
  Eq
  Ne
  Lt
  Le
  Gt
  Ge
}

///|
fn Asm::fp_inputs(self : Asm, wide : Bool, unary : Bool) -> Unit {
  if self.arm {
    let op = if wide { 0x9e670000U } else { 0x1e270000U }
    self.a.emit_word(op)
    if !unary {
      self.a.emit_word(op | 0x21U)
    }
  } else {
    self.x.x86_emit_movq_xmm_r64(0, 0)
    if !unary {
      self.x.x86_emit_movq_xmm_r64(1, 1)
    }
  }
}

///|
fn Asm::fp_output(self : Asm, wide : Bool, canonical : Bool) -> Unit {
  if self.arm {
    self.a.emit_word(if wide { 0x9e660000U } else { 0x1e260000U })
  } else if wide {
    self.x.x86_emit_movq_r64_xmm(0, 0)
  } else {
    self.x.x86_emit_movd_r32_xmm(0, 0)
  }
  if canonical {
    let done = self.label()
    self.mov(2, 0)
    self.mov(1, 0)
    self.binary(Add, wide)
    self.imm(1, if wide { -9007199254740992L } else { 0xff000000L })
    self.cmp(0, 1, wide~)
    self.mov(0, 2)
    self.jump(done, cond=RawLs)
    self.imm(0, if wide { 0x7ff8000000000000L } else { 0x7fc00000L })
    self.bind(done)
  }
}

///|
fn CacheState::float_input(
  self : CacheState,
  dst : Int32,
  wide : Bool,
) -> Int32 {
  let loc = self.pop()
  let out = self.out
  if loc is FloatReg(r, _) {
    if out.arm {
      return r
    }
    out.x.x86_emit_xmm(Movaps, dst, r)
  } else if loc is Slot(i) && !self.cached(i) {
    out.fp_slot(dst, i * 8, false)
  } else {
    self.read(loc, dst)
    if out.arm {
      out.a.emit_word(
        (if wide { 0x9e670000U } else { 0x1e270000U }) |
        (dst * 33).reinterpret_as_uint(),
      )
    } else {
      out.x.x86_emit_movq_xmm_r64(dst, dst)
    }
  }
  dst
}

///|
fn CacheState::float_result(self : CacheState, wide : Bool) -> Int32 {
  let i = self.stack.length() % 4
  if self.fp_owners[i] >= 0 {
    self.spill(self.fp_owners[i])
  }
  self.fp_owners[i] = self.stack.length()
  self.push(FloatReg(i + 4, wide))
  i + 4
}

///|
fn Compiler::float_op(self : Compiler, op : FloatOp, wide : Bool) -> Unit {
  let out = self.cache.out
  let compare = match op {
    Eq | Ne | Lt | Le | Gt | Ge => true
    _ => false
  }
  let reverse = !out.arm && (op is Gt || op is Ge)
  let rhs = if op is Root {
    0
  } else {
    self.cache.float_input(if reverse { 0 } else { 1 }, wide)
  }
  let lhs = self.cache.float_input(if reverse { 1 } else { 0 }, wide)
  if out.arm {
    let word = match op {
      Plus => 0x1e212800U
      Minus => 0x1e213800U
      Times => 0x1e210800U
      Divide => 0x1e211800U
      Min => 0x1e215800U
      Max => 0x1e214800U
      Root => 0x1e21c000U
      _ => 0x1e212000U
    }
    let dst = if compare || self.ctx.canonical {
      0
    } else {
      self.cache.float_result(wide)
    }
    let base = if op is Root {
      word
    } else {
      (word & 0xffe0ffffU) | (rhs.reinterpret_as_uint() << 16)
    }
    out.a.emit_word(
      base |
      (if wide { 0x400000U } else { 0U }) |
      (lhs * 32 + dst).reinterpret_as_uint(),
    )
    if !compare && !self.ctx.canonical {
      return
    }
    if compare {
      out.set(
        match op {
          Eq => RawEq
          Ne => RawNe
          Lt => RawLo
          Le => RawLs
          Gt => RawGt
          Ge => RawGe
          _ => abort("invalid floating comparison")
        },
      )
    }
  } else if op is Min || op is Max {
    // SSE min/max select the second input for unordered or equal values.
    // Add to propagate NaNs and combine sign bits for mixed signed zeros.
    let ordered = out.label()
    let unordered = out.label()
    let done = out.label()
    out.x.x86_emit_xmm(if wide { Ucomisd } else { Ucomiss }, 0, 1)
    out.jump(ordered, cond=RawNe)
    out.jump(unordered, cond=RawPs)
    out.x.x86_emit_xmm(if op is Min { Orps } else { Andps }, 0, 1)
    out.jump(done)
    out.bind(unordered)
    out.x.x86_emit_xmm(if wide { Addsd } else { Addss }, 0, 1)
    out.jump(done)
    out.bind(ordered)
    out.x.x86_emit_xmm(
      if op is Min {
        if wide {
          Minsd
        } else {
          Minss
        }
      } else if wide {
        Maxsd
      } else {
        Maxss
      },
      0,
      1,
    )
    out.bind(done)
  } else {
    // SSE2 scalar arithmetic with fixed xmm0 and xmm1.
    out.x.emit_byte(if wide { 0xf2 } else { 0xf3 })
    out.x.emit_byte(0x0f)
    out.x.emit_byte(
      match op {
        Plus => 0x58
        Minus => 0x5c
        Times => 0x59
        Divide => 0x5e
        Root => 0x51
        _ => 0xc2
      },
    )
    out.x.emit_byte(if op is Root { 0xc0 } else { 0xc1 })
    if compare {
      out.x.emit_byte(
        match op {
          Eq => 0
          Ne => 4
          Lt | Gt => 1
          _ => 2
        },
      )
      out.x.x86_emit_movd_r32_xmm(0, 0)
      out.x.x86_emit_gpr_imm(And, R32, 0, 1)
    }
  }
  if compare {
    self.cache.result()
  } else if self.ctx.canonical {
    out.fp_output(wide, true)
    self.cache.result()
  } else {
    out.x.x86_emit_xmm(Movaps, self.cache.float_result(wide), 0)
  }
}
