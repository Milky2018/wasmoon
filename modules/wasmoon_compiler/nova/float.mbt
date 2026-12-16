///|
/// The scalar cache stores raw bits, including NaN payloads and signed zero.
priv enum FloatOp {
  Plus
  Minus
  Times
  Divide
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
fn Compiler::float_op(self : Compiler, op : FloatOp, wide : Bool) -> Unit {
  let out = self.cache.out
  let compare = match op {
    Eq | Ne | Lt | Le | Gt | Ge => true
    _ => false
  }
  if op is Root {
    self.cache.take(0)
  } else if !out.arm && (op is Gt || op is Ge) {
    self.cache.take(0)
    self.cache.take(1)
  } else {
    self.cache.take(1)
    self.cache.take(0)
  }
  out.fp_inputs(wide, op is Root)
  if out.arm {
    let word = match op {
      Plus => 0x1e212800U
      Minus => 0x1e213800U
      Times => 0x1e210800U
      Divide => 0x1e211800U
      Root => 0x1e21c000U
      _ => 0x1e212000U
    }
    out.a.emit_word(word | (if wide { 0x400000U } else { 0U }))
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
  if !compare {
    out.fp_output(wide, self.ctx.canonical)
  }
  self.cache.result()
}
