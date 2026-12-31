///|
#valtype
priv enum Binary {
  Add
  Sub
  Mul
  And
  Or
  Xor
  Shl
  Shr
  Sar
  Rol
  Ror
  Div(Bool, Bool)
}

///|
/// Division uses fixed scratch registers. AArch64 can take a separate
/// left operand. Only a variable rotate-left destroys the right operand.
fn Asm::binary(
  self : Asm,
  op : Binary,
  wide : Bool,
  dst~ : Int32 = 0,
  src~ : Int32 = 1,
  left~ : Int32 = dst,
) -> Unit {
  if op is Div(signed, rem) {
    self.divide(wide, signed, rem)
    return
  }
  if self.arm {
    let rd = dst.reinterpret_as_uint()
    let rm = src.reinterpret_as_uint()
    let opcode : UInt32 = match op {
      Add => 0x0b000000U
      Sub => 0x4b000000U
      Mul => 0x1b007c00U
      And => 0x0a000000U
      Or => 0x2a000000U
      Xor => 0x4a000000U
      Shl => 0x1ac02000U
      Shr => 0x1ac02400U
      Sar => 0x1ac02800U
      Rol | Ror => {
        if op is Rol {
          self.a.emit_word(0x4b0003e0U | (rm << 16) | rm)
        }
        0x1ac02c00U
      }
      _ => abort("unexpected integer operation")
    }
    self.a.emit_word(
      opcode |
      (if wide { 0x80000000U } else { 0U }) |
      (rm << 16) |
      (left.reinterpret_as_uint() << 5) |
      rd,
    )
  } else {
    let w : @x64.GprEncodingWidth = if wide { R64 } else { R32 }
    match op {
      Add => self.x.x86_emit_gpr(Add, w, dst, src)
      Sub => self.x.x86_emit_gpr(Sub, w, dst, src)
      Mul => self.x.x86_emit_gpr(Imul, w, dst, src)
      And => self.x.x86_emit_gpr(And, w, dst, src)
      Or => self.x.x86_emit_gpr(Or, w, dst, src)
      Xor => self.x.x86_emit_gpr(Xor, w, dst, src)
      Shl => self.x.x86_emit_gpr_shift_cl(Shl, w, dst)
      Shr => self.x.x86_emit_gpr_shift_cl(Shr, w, dst)
      Sar => self.x.x86_emit_gpr_shift_cl(Sar, w, dst)
      Rol => self.x.x86_emit_gpr_shift_cl(Rol, w, dst)
      Ror => self.x.x86_emit_gpr_shift_cl(Ror, w, dst)
      _ => abort("unexpected integer operation")
    }
  }
}

///|
/// Return false without emitting if the constant needs a register.
fn Asm::binary_immediate(
  self : Asm,
  op : Binary,
  wide : Bool,
  dst : Int32,
  left : Int32,
  k : Int64,
) -> Bool {
  match op {
    Shl | Shr | Sar | Rol | Ror => {
      let mask = if wide { 63 } else { 31 }
      let amount = k.to_int() & mask
      if self.arm {
        let width : @a64.GprWidth = if wide { W64 } else { W32 }
        let shift : @a64.AArch64Shift = match op {
          Shl => Lsl
          Shr => Lsr
          Sar => Asr
          _ => Ror
        }
        let count = if op is Rol { -amount & mask } else { amount }
        self.a.emit_word(
          @a64.encode_shift_immediate(width, shift, count, dst, left),
        )
      } else {
        let width : @x64.GprEncodingWidth = if wide { R64 } else { R32 }
        let shift : @x64.GprShiftOp = match op {
          Shl => Shl
          Shr => Shr
          Sar => Sar
          Rol => Rol
          _ => Ror
        }
        self.x.x86_emit_gpr_shift_imm8(shift, width, dst, amount)
      }
    }
    Add | Sub if k >= -4095L && k <= 4095L => {
      let delta = if op is Add { k.to_int() } else { -k.to_int() }
      self.add_immediate(delta, wide, dst~, left~)
    }
    And | Or | Xor =>
      if self.arm {
        let width : @a64.GprWidth = if wide { W64 } else { W32 }
        guard @a64.logical_immediate_bits(k.reinterpret_as_uint64(), width)
          is Some(bits) else {
          return false
        }
        let base = match op {
          And => 0x12000000U
          Or => 0x32000000U
          _ => 0x52000000U
        }
        self.a.emit_word(
          base |
          (if wide { 0x80000000U } else { 0U }) |
          (bits.reinterpret_as_uint() << 10) |
          (left.reinterpret_as_uint() << 5) |
          dst.reinterpret_as_uint(),
        )
      } else {
        // The 64-bit encoding sign-extends imm32.
        guard !wide || k.to_int().to_int64() == k else { return false }
        let width : @x64.GprEncodingWidth = if wide { R64 } else { R32 }
        let logical : @x64.GprImmediateOp = match op {
          And => And
          Or => Or
          _ => Xor
        }
        self.x.x86_emit_gpr_imm(logical, width, dst, k.to_int())
      }
    _ => return false
  }
  true
}

///|
fn Asm::divide(self : Asm, wide : Bool, signed : Bool, rem : Bool) -> Unit {
  self.test_zero(1, wide~)
  self.check(RawNe, IntegerDivisionByZero)
  let done = self.label()
  if signed {
    let normal = self.label()
    self.imm(2, -1L)
    self.cmp(1, 2, wide~)
    self.jump(normal, cond=RawNe)
    // MIN % -1 is defined even on targets where IDIV would trap.
    if rem {
      self.imm(0, 0L)
      self.jump(done)
    } else {
      self.imm(2, if wide { -9223372036854775808L } else { -2147483648L })
      self.cmp(0, 2, wide~)
      self.check(RawNe, IntegerOverflow)
    }
    self.bind_preserving_cache(normal)
  }
  if self.arm {
    let sf = if wide { 0x80000000U } else { 0U }
    let div = if signed { 0x1ac10c00U } else { 0x1ac10800U }
    self.a.emit_word(sf | div | (if rem { 2U } else { 0U }))
    if rem {
      self.a.emit_word(sf | 0x1b018040U)
    } // msub r0, r2, r1, r0
  } else {
    if signed {
      if wide {
        self.x.x86_emit_cqo()
        self.x.x86_emit_idiv_r64(1)
      } else {
        self.x.x86_emit_cdq()
        self.x.x86_emit_idiv_r32(1)
      }
    } else {
      self.x.x86_emit_gpr(Xor, R32, 2, 2)
      if wide {
        self.x.x86_emit_div_r64(1)
      } else {
        self.x.x86_emit_div_r32(1)
      }
    }
    if rem {
      self.mov(0, 2)
    }
  }
  self.bind_preserving_cache(done)
}

///|
fn Asm::add_immediate(
  self : Asm,
  n : Int32,
  wide : Bool,
  dst~ : Int32 = 0,
  left~ : Int32 = dst,
  flags~ : Bool = false,
) -> Unit {
  if self.arm {
    let base = if n < 0 { 0x51000000U } else { 0x11000000U }
    self.a.emit_word(
      base |
      (if flags { 0x20000000U } else { 0U }) |
      (if wide { 0x80000000U } else { 0U }) |
      (n.abs().reinterpret_as_uint() << 10) |
      (left.reinterpret_as_uint() << 5) |
      dst.reinterpret_as_uint(),
    )
  } else {
    self.x.x86_emit_gpr_imm(Add, if wide { R64 } else { R32 }, dst, n)
  }
}

///|
fn Asm::sign_extend(self : Asm, bits : Int32, wide : Bool) -> Unit {
  if self.arm {
    self.a.emit_word(
      (if wide { 0x93400000U } else { 0x13000000U }) |
      ((bits - 1).reinterpret_as_uint() << 10),
    )
  } else {
    if bits == 8 {
      self.x.x86_emit_movsx_r32_r8(0, 0)
    }
    if bits == 16 {
      self.x.x86_emit_movsx_r32_r16(0, 0)
    }
    if wide {
      self.x.x86_emit_movsxd_r64_r32(0, 0)
    }
  }
}

///|
fn CacheState::count_bits(
  self : CacheState,
  wide : Bool,
  population~ : Bool = false,
  trailing~ : Bool = false,
) -> Unit {
  self.take(0)
  let out = self.out
  if !wide {
    out.mov(0, 0, wide=false)
  }
  if out.arm {
    let sf = if wide { 0x80000000U } else { 0U }
    if population {
      out.a.emit_word(0x9e670000U) // fmov d0, x0
      out.a.emit_word(0x0e205800U) // cnt v0.8b, v0.8b
      out.a.emit_word(0x0e31b800U) // addv b0, v0.8b
      out.a.emit_word(0x1e260000U) // fmov w0, s0
    } else {
      if trailing {
        out.a.emit_word(sf | 0x5ac00000U)
      }
      out.a.emit_word(sf | 0x5ac01000U)
    }
  } else if population {
    // The baseline ISA does not require POPCNT.
    let loop_ = out.label()
    let done = out.label()
    out.imm(2, 0L)
    out.bind_preserving_cache(loop_)
    out.test_zero(0, wide=true)
    out.jump(done, cond=RawEq)
    out.mov(1, 0)
    out.add_immediate(-1, true)
    out.binary(And, true)
    out.x.x86_emit_gpr_imm(Add, R32, 2, 1)
    out.jump(loop_)
    out.bind_preserving_cache(done)
    out.mov(0, 2)
  } else {
    let found = out.label()
    let done = out.label()
    out.test_zero(0, wide=true)
    out.jump(found, cond=RawNe)
    out.imm(0, if wide { 64L } else { 32L })
    out.jump(done)
    out.bind_preserving_cache(found)
    if trailing {
      out.x.x86_emit_bsf_r64_r64(0, 0)
    } else {
      out.x.x86_emit_bsr_r64_r64(0, 0)
      out.x.x86_emit_gpr_imm(Xor, R32, 0, if wide { 63 } else { 31 })
    }
    out.bind_preserving_cache(done)
  }
  self.result()
}

///|
/// A constant emits no code. Forward it to an adjacent integer operation
/// within the current arm and attribute the result to that operation.
fn Compiler::integer_constant(
  self : Compiler,
  frame : Control,
  n : Int64,
  wide : Bool,
  cached_pid~ : Int32 = -1,
) -> Unit {
  let cache = self.cache
  if cached_pid >= 0 {
    // The dispatcher has only advanced over local.get so far.
    frame.cursor += 1
    self.ordinal += 1
    cache.out.ordinal = self.ordinal
  }
  guard self.flat is Some(_) && frame.cursor < frame.body.length() else {
    return cache.push_integer_operands(n, cached_pid)
  }
  let op : Binary = match frame.body[frame.cursor] {
    // Leave the existing flag-producing loop counter fold intact.
    I32Add | I32Sub if frame.cursor + 2 < frame.body.length() &&
      frame.body[frame.cursor + 1] is LocalTee(_) &&
      frame.body[frame.cursor + 2] is BrIf(_) =>
      return cache.push_integer_operands(n, cached_pid)
    I32Add | I64Add => Add
    I32Sub | I64Sub => Sub
    I32Mul | I64Mul => Mul
    I32And | I64And => And
    I32Or | I64Or => Or
    I32Xor | I64Xor => Xor
    I32Shl | I64Shl => Shl
    I32ShrS | I64ShrS => Sar
    I32ShrU | I64ShrU => Shr
    I32Rotl | I64Rotl => Rol
    I32Rotr | I64Rotr => Ror
    _ => return cache.push_integer_operands(n, cached_pid)
  }
  // Count both operands for the frame peak even when neither was pushed.
  cache.peak = cache.peak.max(
    cache.next() + (if cached_pid >= 0 { 2 } else { 1 }),
  )
  frame.cursor += 1
  self.ordinal += 1
  cache.out.ordinal = self.ordinal
  let target = self.next_target_slot()
  let mut result : ImmediateResult = StackResult
  if cached_pid >= 0 && target.is_some() && target.slot() <= MAX_CACHEABLE_SLOT {
    // Only the arithmetic emits code. Leave out.ordinal at that instruction.
    result = if frame.body[frame.cursor] is LocalTee(_) {
      TeeResult
    } else {
      SetResult
    }
    frame.cursor += 1
    self.ordinal += 1
  }
  cache.binary_const(op, wide, n, target, cached_pid~, result~)
}

///|
fn CacheState::push_integer_operands(
  self : CacheState,
  n : Int64,
  pid : Int32,
) -> Unit {
  if pid >= 0 {
    self.push_local_reg(pid)
  }
  self.push(Const(n))
}

///|
/// Fold an in-place i32 counter update and its local.tee on any GPR-cached
/// local slot. The following br_if consumes the arithmetic flags directly.
fn Compiler::counter_update(self : Compiler, subtract : Bool) -> Bool {
  let frame = self.frames[self.frames.length() - 1]
  guard frame.cursor + 1 < frame.body.length() &&
    frame.body[frame.cursor] is LocalTee(i) &&
    frame.body[frame.cursor + 1] is BrIf(_) &&
    self.cache.try_add_local_counter_imm(i, subtract) else {
    return false
  }
  self.condition = Some(RawNe)
  frame.cursor += 1
  self.ordinal += 1
  true
}

///|
fn CacheState::read_reg(
  self : CacheState,
  value : Location,
  scratch : Int32,
) -> Int32 {
  let reg = self.resident_reg(value)
  if reg >= 0 {
    return reg
  }
  self.read(value, scratch)
  scratch
}

///|
fn Compiler::compare(
  self : Compiler,
  cond : @x64.RawCondition,
  wide : Bool,
) -> Unit {
  let cache = self.cache
  let out = cache.out
  let rhs = cache.pop()
  let lhs = cache.pop()
  let left = cache.read_reg(lhs, 0)
  if rhs is Const(0L) {
    out.test_zero(left, wide~)
  } else if out.arm && rhs is Const(k) && k >= 0L && k <= 4095L {
    out.a.emit_word(
      (if wide { 0xf100001fU } else { 0x7100001fU }) |
      (k.to_int().reinterpret_as_uint() << 10) |
      (left.reinterpret_as_uint() << 5),
    )
  } else if !out.arm && rhs is Const(k) && k == k.to_int().to_int64() {
    out.x.x86_emit_gpr_imm(Cmp, if wide { R64 } else { R32 }, left, k.to_int())
  } else {
    let right = cache.read_reg(rhs, 1)
    out.cmp(left, right, wide~)
  }
  self.condition_result(cond)
}

///|
/// An adjacent branch consumes the flags directly. Synchronizing homes
/// emits only loads, moves and stores, which preserve the condition flags.
fn Compiler::condition_result(
  self : Compiler,
  cond : @x64.RawCondition,
  target_slot~ : SlotHint = no_slot_hint,
) -> Unit {
  let f = self.frames[self.frames.length() - 1]
  if f.cursor < f.body.length() &&
    f.body[f.cursor] is (BrIf(_) | If(_, _, _) | Select | SelectTyped(_)) {
    self.condition = Some(cond)
  } else {
    self.cache.out.set(cond)
    self.cache.result(target_slot~)
  }
}

///|
fn Compiler::false_condition(self : Compiler) -> @x64.RawCondition {
  guard self.condition is Some(cond) else {
    let reg = self.cache.read_reg(self.cache.pop(), 0)
    self.cache.out.test_zero(reg)
    return RawEq
  }
  self.condition = None
  invert_condition(cond)
}

///|
fn invert_condition(cond : @x64.RawCondition) -> @x64.RawCondition {
  match cond {
    RawEq => RawNe
    RawNe => RawEq
    RawLo => RawHs
    RawHs => RawLo
    RawHi => RawLs
    RawLs => RawHi
    RawLt => RawGe
    RawGe => RawLt
    RawLe => RawGt
    RawGt => RawLe
    _ => abort("expected an integer comparison")
  }
}
