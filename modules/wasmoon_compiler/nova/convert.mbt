///|
fn Compiler::round_float(self : Compiler, wide : Bool, mode : Int32) -> Unit {
  let out = self.cache.out
  let tgt = self.next_target_slot()
  let src = self.cache.float_input(0, wide)
  if out.arm {
    let op = match mode {
      0 => 0x1e244000U // frintn
      1 => 0x1e254000U // frintm
      2 => 0x1e24c000U // frintp
      _ => 0x1e25c000U // frintz
    }
    let src_pid = self.cache.fpr.to_pid[src]
    let pin = if src_pid >= 0 { 1 << src_pid } else { 0 }
    let dst = if self.ctx.canonical {
      0
    } else {
      self.cache.float_result(wide, pinned_mask=pin, target_slot=tgt)
    }
    out.a.emit_word(
      op |
      (if wide { 0x400000U } else { 0U }) |
      (src * 32 + dst).reinterpret_as_uint(),
    )
    if !self.ctx.canonical {
      return
    }
  } else if wide {
    out.x.x86_emit_roundsd_xmm_xmm_imm8(0, src, mode)
  } else {
    out.x.x86_emit_roundss_xmm_xmm_imm8(0, src, mode)
  }
  if self.ctx.canonical {
    out.fp_output(wide, true)
    self.cache.result(target_slot=tgt)
  } else {
    out.x.x86_emit_xmm(
      Movaps,
      self.cache.float_result(wide, target_slot=tgt),
      0,
    )
  }
}

///|
fn Asm::widen_float(self : Asm) -> Unit {
  if self.arm {
    self.a.emit_word(0x1e22c000U)
  } else {
    self.x.x86_emit_xmm(Cvtss2sd, 0, 0)
  }
}

///|
fn Compiler::resize_float(self : Compiler, widen : Bool) -> Unit {
  let out = self.cache.out
  let tgt = self.next_target_slot()
  let src = self.cache.float_input(0, !widen)
  if out.arm {
    let src_pid = self.cache.fpr.to_pid[src]
    let pin = if src_pid >= 0 { 1 << src_pid } else { 0 }
    let dst = if self.ctx.canonical {
      0
    } else {
      self.cache.float_result(widen, pinned_mask=pin, target_slot=tgt)
    }
    let op = if widen { 0x1e22c000U } else { 0x1e624000U }
    out.a.emit_word(op | (src * 32 + dst).reinterpret_as_uint())
    if !self.ctx.canonical {
      return
    }
  } else if widen {
    out.x.x86_emit_xmm(Cvtss2sd, 0, src)
  } else {
    out.x.x86_emit_xmm(Cvtsd2ss, 0, src)
  }
  if self.ctx.canonical {
    out.fp_output(widen, true)
    self.cache.result(target_slot=tgt)
  } else {
    out.x.x86_emit_xmm(
      Movaps,
      self.cache.float_result(widen, target_slot=tgt),
      0,
    )
  }
}

///|
fn Compiler::to_float(
  self : Compiler,
  i64 : Bool,
  f64 : Bool,
  unsigned : Bool,
) -> Unit {
  let out = self.cache.out
  let tgt = self.next_target_slot()
  let src_loc = self.cache.pop()
  if out.arm {
    let src_gpr = self.cache.read_reg(src_loc, 0)
    let dst = self.cache.float_result(f64, target_slot=tgt)
    out.a.emit_word(
      0x1e220000U |
      (if unsigned { 0x10000U } else { 0U }) |
      (if i64 { 0x80000000U } else { 0U }) |
      (if f64 { 0x400000U } else { 0U }) |
      (src_gpr * 32 + dst).reinterpret_as_uint(),
    )
    return
  }
  self.cache.read(src_loc, 0)
  let dst = self.cache.float_result(f64, target_slot=tgt)
  if !i64 && !unsigned {
    if f64 {
      out.x.x86_emit_cvtsi2sd_xmm_r32(dst, 0)
    } else {
      out.x.x86_emit_cvtsi2ss_xmm_r32(dst, 0)
    }
  } else {
    let convert = fn() {
      if f64 {
        out.x.x86_emit_cvtsi2sd_xmm_r64(dst, 0)
      } else {
        out.x.x86_emit_cvtsi2ss_xmm_r64(dst, 0)
      }
    }
    if !i64 {
      out.mov(0, 0, wide=false)
    }
    if i64 && unsigned {
      let regular = out.label()
      let done = out.label()
      out.test_zero(0, wide=true)
      out.jump(regular, cond=RawGe)
      // Keep a sticky bit so halving a large unsigned input rounds only once.
      out.mov(2, 0)
      out.imm(1, 1L)
      out.binary(And, true, dst=2)
      out.binary(Shr, true)
      out.binary(Or, true, src=2)
      convert()
      out.x.x86_emit_xmm(if f64 { Addsd } else { Addss }, dst, dst)
      out.jump(done)
      out.bind_preserving_cache(regular)
      convert()
      out.bind_preserving_cache(done)
    } else {
      convert()
    }
  }
}

///|
fn Asm::compare_double(self : Asm, limit : Double) -> Unit {
  self.imm(1, limit.reinterpret_as_int64())
  if self.arm {
    self.a.emit_word(0x9e670021U)
    self.a.emit_word(0x1e612000U)
  } else {
    self.x.x86_emit_movq_xmm_r64(1, 1)
    self.x.x86_emit_xmm(Ucomisd, 0, 1)
  }
}

///|
fn Compiler::trunc_float(
  self : Compiler,
  f64 : Bool,
  i64 : Bool,
  unsigned : Bool,
  sat : Bool,
) -> Unit {
  let out = self.cache.out
  let tgt = self.next_target_slot()
  let src = self.cache.float_input(0, f64)
  let arm_op = 0x1e380000U |
    (if unsigned { 0x10000U } else { 0U }) |
    (if i64 { 0x80000000U } else { 0U })
  if sat && out.arm {
    // FCVTZS/FCVTZU already clamp both ends and map NaN to zero.
    let dst = self.cache.reserve_result(target_slot=tgt)
    out.a.emit_word(
      arm_op |
      (if f64 { 0x400000U } else { 0U }) |
      (src * 32 + dst).reinterpret_as_uint(),
    )
    return
  }
  if out.arm && src != 0 {
    out.fp_mov(0, src)
  }
  if !f64 {
    out.widen_float()
  }
  let nan = out.label()
  let low = out.label()
  let high = if sat { out.label() } else { low }
  let done = out.label()
  // Test the open interval *before* truncation. For i64 the next smaller
  // representable double is already below the valid range.
  out.compare_double(
    if unsigned {
      -1.0
    } else if i64 {
      -9223372036854775808.0
    } else {
      -2147483649.0
    },
  )
  out.jump(nan, cond=RawPs)
  out.jump(low, cond=if i64 && !unsigned { RawLo } else { RawLs })
  out.compare_double(
    if i64 {
      if unsigned {
        18446744073709551616.0
      } else {
        9223372036854775808.0
      }
    } else if unsigned {
      4294967296.0
    } else {
      2147483648.0
    },
  )
  out.jump(high, cond=RawHs)
  if out.arm {
    out.a.emit_word(arm_op | 0x400000U)
  } else {
    if i64 && unsigned {
      let regular = out.label()
      out.compare_double(9223372036854775808.0)
      out.jump(regular, cond=RawLo)
      out.x.x86_emit_xmm(Subsd, 0, 1)
      out.x.x86_emit_cvttsd2si_r64_xmm(0, 0)
      out.imm(1, -9223372036854775808L)
      out.binary(Xor, true)
      out.jump(done)
      out.bind_preserving_cache(regular)
    }
    out.x.x86_emit_cvttsd2si_r64_xmm(0, 0)
  }
  out.jump(done)
  out.bind_preserving_cache(nan)
  if sat {
    out.imm(0, 0L)
    out.jump(done)
    out.bind_preserving_cache(low)
    out.imm(
      0,
      if unsigned {
        0L
      } else if i64 {
        -9223372036854775808L
      } else {
        -2147483648L
      },
    )
    out.jump(done)
    out.bind_preserving_cache(high)
    out.imm(
      0,
      if unsigned {
        -1L
      } else if i64 {
        9223372036854775807L
      } else {
        2147483647L
      },
    )
  } else {
    out.trap(InvalidConversionToInteger)
    out.bind_preserving_cache(low)
    out.trap(IntegerOverflow)
  }
  out.bind_preserving_cache(done)
  self.cache.result(target_slot=tgt)
}
