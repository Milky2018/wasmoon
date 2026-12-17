///|
fn Compiler::emit(self : Compiler, op : @types.Instruction) -> Unit raise Error {
  let cache = self.cache
  let out = cache.out
  match op {
    Nop => ()
    Unreachable => {
      out.trap(Unreachable)
      self.live = false
    }
    Block(t, body) | Loop(t, body) => {
      let (p, r) = self.ctx.arity(t)
      self.enter(body, p, r, loop_=op is Loop(_, _))
    }
    If(t, yes, no) => {
      let (p, r) = self.ctx.arity(t)
      self.enter(yes, p, r, else_=no)
    }
    Br(d) => {
      cache.sync()
      self.branch(d)
      self.live = false
    }
    Return => {
      cache.sync()
      self.branch(self.frames.length() - 1)
      self.live = false
    }
    BrIf(d) => {
      cache.take(0)
      cache.sync()
      let skip = out.label()
      out.test_zero(0)
      out.jump(skip, cond=RawEq)
      self.branch(d)
      out.bind(skip)
    }
    BrTable(targets, default_) => {
      cache.take(0)
      cache.sync()
      for i, d in targets {
        let next = out.label()
        out.imm(1, i.to_int64())
        out.cmp(0, 1, wide=false)
        out.jump(next, cond=RawNe)
        self.branch(d)
        out.bind(next)
      }
      self.branch(default_)
      self.live = false
    }
    Call(i) => cache.invoke(Some(i), self.ctx.plan(i))
    ReturnCall(i) => {
      self.debit()
      cache.invoke(Some(i), self.ctx.plan(i), tail=Some(self.incoming))
      self.live = false
    }
    CallIndirect(t, m) | ReturnCallIndirect(t, m) => {
      if op is ReturnCallIndirect(_, _) {
        self.debit()
      }
      let plan = self.ctx.call_layout(
        (self.ctx.signature)(self.ctx.module_.validated_func_type_at(t)),
      )
      self.helper(TableCallTarget, [
        Imm(m),
        if self.ctx.table64[m] {
          Wide
        } else {
          Word
        },
        Imm(t),
      ])
      if out.arm {
        out.mov(16, 0)
      }
      if op is ReturnCallIndirect(_, _) {
        cache.invoke(None, plan, tail=Some(self.incoming))
        self.live = false
      } else {
        cache.invoke(None, plan)
      }
    }
    GlobalGet(i) => self.global_access(i, false)
    GlobalSet(i) => self.global_access(i, true)
    MemoryGrow(0)
    | MemorySize(0)
    | MemoryCopy(0, 0)
    | MemoryFill(0)
    | MemoryInit(0, _) => {
      guard self.ctx.memory32 is Some(_) else {
        raise CompileError("expected memory32")
      }
      match op {
        MemoryGrow(_) => {
          self.helper(MemoryGrow, [Imm(0), Word, Imm(-1)])
          cache.result()
        }
        MemorySize(_) => {
          self.helper(MemorySize, [Imm(0)])
          cache.result()
        }
        MemoryCopy(_, _) =>
          self.helper(MemoryCopy, [Imm(0), Imm(0), Word, Word, Word])
        MemoryFill(_) => self.helper(MemoryFill, [Imm(0), Word, Word, Word])
        MemoryInit(_, data) =>
          self.helper(MemoryInit, [Imm(0), Imm(data), Word, Word, Word])
        _ => abort("invalid memory operation")
      }
    }
    DataDrop(data) => self.helper(DataDrop, [Imm(data)])
    Drop => cache.pop() |> ignore
    Select | SelectTyped(_) => {
      cache.take(2)
      cache.take(1)
      cache.take(0)
      let done = out.label()
      out.test_zero(2)
      out.jump(done, cond=RawNe)
      out.mov(0, 1)
      out.bind(done)
      cache.result()
    }
    LocalGet(i) => cache.push(Slot(i + 1))
    LocalSet(i) => cache.write_local(i, false)
    LocalTee(i) => cache.write_local(i, true)
    I32Const(n) => cache.push(Const(n.to_int64()))
    I64Const(n) => cache.push(Const(n))
    I32Clz => cache.count_bits(false)
    I64Clz => cache.count_bits(true)
    I32Ctz => cache.count_bits(false, trailing=true)
    I64Ctz => cache.count_bits(true, trailing=true)
    I32Popcnt => cache.count_bits(false, population=true)
    I64Popcnt => cache.count_bits(true, population=true)
    F32Const(n) => cache.push(Const(n.reinterpret_as_uint().to_int64()))
    F64Const(n) =>
      cache.push(Const(n.reinterpret_as_uint64().reinterpret_as_int64()))
    F32ReinterpretI32
    | I32ReinterpretF32
    | F64ReinterpretI64
    | I64ReinterpretF64 => ()
    F32Eq => self.float_op(Eq, false)
    F32Ne => self.float_op(Ne, false)
    F32Lt => self.float_op(Lt, false)
    F32Le => self.float_op(Le, false)
    F32Gt => self.float_op(Gt, false)
    F32Ge => self.float_op(Ge, false)
    F32Add => self.float_op(Plus, false)
    F32Sub => self.float_op(Minus, false)
    F32Mul => self.float_op(Times, false)
    F32Div => self.float_op(Divide, false)
    F32Min => self.float_op(Min, false)
    F32Max => self.float_op(Max, false)
    F32Sqrt => self.float_op(Root, false)
    F64Eq => self.float_op(Eq, true)
    F64Ne => self.float_op(Ne, true)
    F64Lt => self.float_op(Lt, true)
    F64Le => self.float_op(Le, true)
    F64Gt => self.float_op(Gt, true)
    F64Ge => self.float_op(Ge, true)
    F64Add => self.float_op(Plus, true)
    F64Sub => self.float_op(Minus, true)
    F64Mul => self.float_op(Times, true)
    F64Div => self.float_op(Divide, true)
    F64Min => self.float_op(Min, true)
    F64Max => self.float_op(Max, true)
    F64Sqrt => self.float_op(Root, true)
    F32Neg | F64Neg | F32Abs | F64Abs | F32Copysign | F64Copysign => {
      let wide = op is F64Neg || op is F64Abs || op is F64Copysign
      let sign = if wide { -9223372036854775808L } else { 0x80000000L }
      let copy = op is F32Copysign || op is F64Copysign
      if copy {
        cache.push(Const(sign))
        cache.binary(And, wide)
        cache.take(2)
      }
      if op is F32Neg || op is F64Neg {
        cache.push(Const(sign))
        cache.binary(Xor, wide)
      } else {
        cache.take(0)
        out.imm(1, sign.lnot())
        out.binary(And, wide)
        if copy {
          out.mov(1, 2)
          out.binary(Or, wide)
        }
        cache.result()
      }
    }
    F32Load(m, _, k) => cache.access(self.ctx.memory32, m, k, 4)
    F64Load(m, _, k) => cache.access(self.ctx.memory32, m, k, 8)
    F32Store(m, _, k) => cache.access(self.ctx.memory32, m, k, 4, store=true)
    F64Store(m, _, k) => cache.access(self.ctx.memory32, m, k, 8, store=true)
    I32Eqz | I64Eqz => {
      cache.take(0)
      out.test_zero(0, wide=op is I64Eqz)
      out.set(RawEq)
      cache.result()
    }
    I32Add => cache.binary(Add, false)
    I32Sub => cache.binary(Sub, false)
    I32Mul => cache.binary(Mul, false)
    I32DivS => cache.binary(Div(true, false), false)
    I32DivU => cache.binary(Div(false, false), false)
    I32RemS => cache.binary(Div(true, true), false)
    I32RemU => cache.binary(Div(false, true), false)
    I32And => cache.binary(And, false)
    I32Or => cache.binary(Or, false)
    I32Xor => cache.binary(Xor, false)
    I32Shl => cache.binary(Shl, false)
    I32ShrS => cache.binary(Sar, false)
    I32ShrU => cache.binary(Shr, false)
    I32Rotl => cache.binary(Rol, false)
    I32Rotr => cache.binary(Ror, false)
    I32Eq => cache.binary(Compare(RawEq), false)
    I32Ne => cache.binary(Compare(RawNe), false)
    I32LtS => cache.binary(Compare(RawLt), false)
    I32LtU => cache.binary(Compare(RawLo), false)
    I32GtS => cache.binary(Compare(RawGt), false)
    I32GtU => cache.binary(Compare(RawHi), false)
    I32LeS => cache.binary(Compare(RawLe), false)
    I32LeU => cache.binary(Compare(RawLs), false)
    I32GeS => cache.binary(Compare(RawGe), false)
    I32GeU => cache.binary(Compare(RawHs), false)
    I64Add => cache.binary(Add, true)
    I64Sub => cache.binary(Sub, true)
    I64Mul => cache.binary(Mul, true)
    I64DivS => cache.binary(Div(true, false), true)
    I64DivU => cache.binary(Div(false, false), true)
    I64RemS => cache.binary(Div(true, true), true)
    I64RemU => cache.binary(Div(false, true), true)
    I64And => cache.binary(And, true)
    I64Or => cache.binary(Or, true)
    I64Xor => cache.binary(Xor, true)
    I64Shl => cache.binary(Shl, true)
    I64ShrS => cache.binary(Sar, true)
    I64ShrU => cache.binary(Shr, true)
    I64Rotl => cache.binary(Rol, true)
    I64Rotr => cache.binary(Ror, true)
    I64Eq => cache.binary(Compare(RawEq), true)
    I64Ne => cache.binary(Compare(RawNe), true)
    I64LtS => cache.binary(Compare(RawLt), true)
    I64LtU => cache.binary(Compare(RawLo), true)
    I64GtS => cache.binary(Compare(RawGt), true)
    I64GtU => cache.binary(Compare(RawHi), true)
    I64LeS => cache.binary(Compare(RawLe), true)
    I64LeU => cache.binary(Compare(RawLs), true)
    I64GeS => cache.binary(Compare(RawGe), true)
    I64GeU => cache.binary(Compare(RawHs), true)
    I32WrapI64 | I64ExtendI32U => {
      cache.take(0)
      out.mov(0, 0, wide=false)
      cache.result()
    }
    I32Extend8S
    | I64Extend8S
    | I32Extend16S
    | I64Extend16S
    | I64Extend32S
    | I64ExtendI32S => {
      let bits = match op {
        I32Extend8S | I64Extend8S => 8
        I32Extend16S | I64Extend16S => 16
        _ => 32
      }
      cache.take(0)
      out.sign_extend(bits, true)
      cache.result()
    }
    I32Load(m, _, k) | I64Load32U(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 4)
    I64Load(m, _, k) => cache.access(self.ctx.memory32, m, k, 8)
    I32Load8U(m, _, k) | I64Load8U(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 1)
    I32Load8S(m, _, k) | I64Load8S(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 1, signed=true)
    I32Load16U(m, _, k) | I64Load16U(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 2)
    I32Load16S(m, _, k) | I64Load16S(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 2, signed=true)
    I64Load32S(m, _, k) => cache.access(self.ctx.memory32, m, k, 4, signed=true)
    I32Store(m, _, k) | I64Store32(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 4, store=true)
    I64Store(m, _, k) => cache.access(self.ctx.memory32, m, k, 8, store=true)
    I32Store8(m, _, k) | I64Store8(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 1, store=true)
    I32Store16(m, _, k) | I64Store16(m, _, k) =>
      cache.access(self.ctx.memory32, m, k, 2, store=true)
    _ => raise CompileError("unsupported instruction \{op}")
  }
}
