///|
fn index_arg(wide : Bool) -> HelperArg {
  if wide {
    Wide
  } else {
    Word
  }
}

///|
/// Return the local slot written by an immediately following `local.set` in
/// the current block, allowing ALU/FPU/load instructions to target the local's
/// resident register directly in place without an intermediate move.
#inline
fn Compiler::next_target_slot(self : Compiler) -> Int32 {
  let frame = self.frames[self.frames.length() - 1]
  if frame.cursor < frame.body.length() &&
    frame.body[frame.cursor] is LocalSet(i) {
    self.cache.locals[i + 1].slot()
  } else {
    -1
  }
}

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
    TryTable(t, handlers, body) => self.try_table(t, handlers, body)
    Throw(t) => {
      let count = self.ctx.module_.validated_func_type_at(self.ctx.tags[t]).params.length()
      let start = cache.homes[cache.stack.length() - count]
      self.helper(ExceptionThrow, [
        Imm(t),
        Address(start),
        Imm(cache.next() - start),
      ])
      self.live = false
    }
    ThrowRef => {
      self.helper(ExceptionThrowRef, [Wide])
      self.live = false
    }
    Br(d) => {
      self.sync_branch(d)
      self.branch(d)
      self.live = false
    }
    Return => {
      self.sync_branch(self.frames.length() - 1)
      self.branch(self.frames.length() - 1)
      self.live = false
    }
    BrIf(d) => {
      let cond = self.false_condition()
      self.sync_branch(d)
      let dest = self.frames[self.frames.length() - 1 - d]
      if self.budget is None &&
        self.handlers == 0 &&
        dest.header is Some((label, _, snap)) &&
        cache.matches_locals_snapshot(snap) &&
        dest.base + dest.params.length() == cache.stack.length() {
        out.jump(label, cond=invert_condition(cond))
        return
      }
      let skip = out.label()
      out.jump(skip, cond~)
      self.branch(d)
      out.bind_preserving_cache(skip)
    }
    BrTable(targets, default_) => {
      cache.take(0)
      // Flush cached locals once upfront so N-way switch tables do not
      // emit duplicate per-target reconciliation sequences.
      cache.sync()
      for i, d in targets {
        let next = out.label()
        out.imm(1, i.to_int64())
        out.cmp(0, 1, wide=false)
        out.jump(next, cond=RawNe)
        self.branch(d)
        out.bind_preserving_cache(next)
      }
      self.branch(default_)
      self.live = false
    }
    Call(i) => cache.invoke(Some(i), self.ctx.plan(i))
    ReturnCall(i) => {
      self.close_handlers(self.frames.length())
      self.debit()
      cache.invoke(Some(i), self.ctx.plan(i), tail=Some(self.incoming))
      self.live = false
    }
    CallIndirect(t, m) | ReturnCallIndirect(t, m) =>
      self.invoke_ref(t, Some(m), op is ReturnCallIndirect(_, _))
    CallRef(t) | ReturnCallRef(t) =>
      self.invoke_ref(t, None, op is ReturnCallRef(_))
    GlobalGet(i) => self.global_access(i, false)
    GlobalSet(i) => self.global_access(i, true)
    Atomic(code, m, _, k) =>
      self.emit_atomic(@types.atomic_opcode(code).unwrap(), m, k)
    MemoryGrow(m) => {
      self.helper(MemoryGrow, [Imm(m), index_arg(self.ctx.memory64[m]), Imm(-1)])
      cache.result()
    }
    MemorySize(m) => {
      self.helper(MemorySize, [Imm(m)])
      cache.result()
    }
    MemoryCopy(d, s) => {
      let w = self.ctx.memory64
      self.helper(MemoryCopy, [
        Imm(d),
        Imm(s),
        index_arg(w[d]),
        index_arg(w[s]),
        index_arg(w[d] && w[s]),
      ])
    }
    MemoryFill(m) => {
      let addr = index_arg(self.ctx.memory64[m])
      self.helper(MemoryFill, [Imm(m), addr, Word, addr])
    }
    MemoryInit(m, data) =>
      self.helper(MemoryInit, [
        Imm(m),
        Imm(data),
        index_arg(self.ctx.memory64[m]),
        Word,
        Word,
      ])
    TableGet(t) => {
      self.helper(TableGet, [Imm(t), index_arg(self.ctx.table64[t])])
      cache.root_result()
    }
    TableSet(t) =>
      self.helper(TableFill, [
        Imm(t),
        index_arg(self.ctx.table64[t]),
        Wide,
        Imm(1),
      ])
    TableSize(t) => {
      let vmctx = out.vmctx_source(0)
      out.load(0, vmctx, self.ctx.table_sizes_offset)
      out.indexed_load(0, t)
      cache.result()
    }
    TableGrow(t) => {
      let value = cache.homes[cache.stack.length() - 2]
      self.helper(TableGrow, [Imm(t), index_arg(self.ctx.table64[t]), At(value)])
      ignore(cache.pop())
      cache.result()
    }
    TableCopy(d, s) => {
      let w = self.ctx.table64
      self.helper(TableCopy, [
        Imm(d),
        Imm(s),
        index_arg(w[d]),
        index_arg(w[s]),
        index_arg(w[d] && w[s]),
      ])
    }
    TableFill(t) => {
      let addr = index_arg(self.ctx.table64[t])
      self.helper(TableFill, [Imm(t), addr, Wide, addr])
    }
    TableInit(t, elem) =>
      self.helper(TableInit, [
        Imm(t),
        Imm(elem),
        index_arg(self.ctx.table64[t]),
        Word,
        Word,
      ])
    ElemDrop(elem) => self.helper(ElemDrop, [Imm(elem)])
    // Keep null and tagged i31 values visible as references to OSR.
    RefNull(_) => {
      out.imm(0, 0L)
      cache.root_result()
    }
    RefFunc(i) => {
      self.helper(FunctionReference, [Imm(i)])
      cache.root_result()
    }
    RefAsNonNull => {
      cache.take(0)
      out.test_zero(0, wide=true)
      out.check(RawNe, NullReference)
      cache.root_result()
    }
    RefIsNull => {
      cache.take(0)
      out.test_zero(0, wide=true)
      out.set(RawEq)
      cache.result()
    }
    RefEqInstr => self.compare(RawEq, true)
    RefI31 => {
      cache.take(0)
      // The low bit is the tag. Doubling in i32 discards the high bit.
      out.binary(Add, false, src=0)
      out.add_immediate(1, false)
      cache.root_result()
    }
    I31GetS | I31GetU => {
      cache.take(0)
      out.test_zero(0, wide=true)
      out.check(RawNe, NullReference)
      out.imm(1, 1L)
      out.binary(if op is I31GetS { Sar } else { Shr }, false)
      cache.result()
    }
    ExternConvertAny | AnyConvertExtern => ()
    BrOnNull(d) | BrOnNonNull(d) => {
      self.sync_branch(d)
      let value = cache.pop()
      cache.read(value, 0)
      let skip = out.label()
      out.test_zero(0, wide=true)
      let null = op is BrOnNull(_)
      out.jump(skip, cond=if null { RawNe } else { RawEq })
      if !null {
        cache.push(value)
      }
      self.branch(d)
      out.bind_preserving_cache(skip)
      if null {
        cache.push(value)
      } else {
        ignore(cache.pop())
      }
    }
    StructNew(t) | StructNewDefault(t) =>
      self.struct_new(t, op is StructNewDefault(_))
    StructGet(t, f) | StructGetS(t, f) | StructGetU(t, f) | StructSet(t, f) =>
      self.aggregate_access(
        t,
        Some(f),
        op is StructSet(_, _),
        op is StructGetS(_, _),
      )
    ArrayNew(t) | ArrayNewDefault(t) =>
      self.array_new(t, op is ArrayNewDefault(_))
    ArrayGet(t) | ArrayGetS(t) | ArrayGetU(t) | ArraySet(t) =>
      self.aggregate_access(t, None, op is ArraySet(_), op is ArrayGetS(_))
    ArrayLen => {
      self.helper(GcArrayLen, [Wide], context=false)
      cache.result()
    }
    ArrayNewFixed(t, n) => {
      let first = cache.stack.length() - n
      let start = cache.homes[first]
      if self.ctx.module_.validated_array_type_at(t).element.storage_type
        is Val(V128) {
        self.helper(
          GcAllocArrayFromSlotsSlow,
          [Imm(t), Address(start), Imm(n)],
          allocates=true,
        )
      } else {
        self.helper(
          GcAllocArrayFromValuesSlow,
          [Imm(t), Address(start), Imm(n), Imm(-1), Imm(self.index)],
          allocates=true,
        )
      }
      cache.restore(first, [])
      cache.root_result()
    }
    ArrayFill(t) =>
      if self.ctx.module_.validated_array_type_at(t).element.storage_type
        is Val(V128) {
        cache.sync()
        let count = cache.pop()
        let slot = cache.pop().slot()
        self.helper(
          GcArrayFillV128,
          [Wide, Word, Address(slot), At(count.slot())],
          context=false,
        )
      } else {
        self.helper(GcArrayFill, [Wide, Word, Wide, Word], context=false)
      }
    ArrayCopy(_, _) =>
      self.helper(GcArrayCopy, [Wide, Word, Wide, Word, Word], context=false)
    ArrayNewData(t, i) | ArrayNewElem(t, i) => {
      self.helper(
        if op is ArrayNewData(_, _) {
          GcArrayNewData
        } else {
          GcArrayNewElem
        },
        [Imm(t), Imm(i), Word, Word],
        allocates=true,
      )
      cache.root_result()
    }
    ArrayInitData(t, i) | ArrayInitElem(t, i) =>
      self.helper(
        if op is ArrayInitData(_, _) {
          GcArrayInitData
        } else {
          GcArrayInitElem
        },
        [Imm(t), Imm(i), Wide, Word, Word, Word],
      )
    RefTest(t) | RefTestNull(t) | RefCast(t) | RefCastNull(t) => {
      let cast = op is RefCast(_) || op is RefCastNull(_)
      let nullable = op is RefTestNull(_) || op is RefCastNull(_)
      self.helper(if cast { GcRefCast } else { GcRefTest }, [
        Wide,
        Imm(heap_type(t)),
        Imm(if nullable { 1 } else { 0 }),
      ])
      if cast {
        cache.root_result()
      } else {
        cache.result()
      }
    }
    BrOnCast(d, _, t) | BrOnCastFail(d, _, t) => {
      self.helper(GcRefTest, [
        At(cache.homes[cache.stack.length() - 1]),
        Imm(heap_type(t)),
        Imm(if t.is_nullable() { 1 } else { 0 }),
      ])
      let skip = out.label()
      out.test_zero(0)
      out.jump(skip, cond=if op is BrOnCast(_, _, _) { RawEq } else { RawNe })
      self.branch(d)
      out.bind_preserving_cache(skip)
    }
    DataDrop(data) => self.helper(DataDrop, [Imm(data)])
    Drop => cache.pop() |> ignore
    Select | SelectTyped(_) => {
      let false_cond = self.false_condition()
      let rhs = cache.pop()
      let lhs = cache.pop()
      let is_fp = match op {
        SelectTyped([t]) => t is (F32 | F64)
        SelectTyped(_) => false
        _ =>
          !(lhs is Vector(_)) &&
          !(lhs is Root(_)) &&
          !(rhs is Root(_)) &&
          (lhs is FloatReg(_, _) || rhs is FloatReg(_, _))
      }
      if is_fp {
        let wide = if op is SelectTyped([F64]) {
          true
        } else if op is SelectTyped([F32]) {
          false
        } else if lhs is FloatReg(_, w) {
          w
        } else if rhs is FloatReg(_, w) {
          w
        } else {
          true
        }
        let rreg = cache.read_fpr(rhs, 1, wide)
        let r_pid = cache.fpr.to_pid[rreg]
        let lreg = cache.read_fpr(lhs, 0, wide)
        let l_pid = cache.fpr.to_pid[lreg]
        if out.arm {
          let pin = (if r_pid >= 0 { 1 << r_pid } else { 0 }) |
            (if l_pid >= 0 { 1 << l_pid } else { 0 })
          let dst = cache.float_result(
            wide,
            pinned_mask=pin,
            target_slot=self.next_target_slot(),
          )
          let true_cond = arm_condition(invert_condition(false_cond))
          // fcsel s_dst/d_dst, s_lreg/d_lreg, s_rreg/d_rreg, true_cond
          out.a.emit_word(
            0x1e200c00U |
            (if wide { 0x400000U } else { 0U }) |
            (rreg.reinterpret_as_uint() << 16) |
            (true_cond << 12) |
            (lreg.reinterpret_as_uint() << 5) |
            dst.reinterpret_as_uint(),
          )
        } else {
          let dst = if l_pid >= 0 &&
            cache.fpr.use_count[l_pid] == 0 &&
            lreg != rreg {
            cache.fpr.inc(l_pid)
            cache.set_fpr_wide(l_pid, wide)
            cache.push(FloatReg(lreg, wide))
            lreg
          } else {
            let pin = if r_pid >= 0 { 1 << r_pid } else { 0 }
            let d = cache.float_result(
              wide,
              pinned_mask=pin,
              target_slot=self.next_target_slot(),
            )
            out.fp_mov(d, lreg)
            d
          }
          let done = out.label()
          out.jump(done, cond=invert_condition(false_cond))
          out.fp_mov(dst, rreg)
          out.bind_preserving_cache(done)
        }
      } else if !(lhs is Vector(_)) && !(lhs is Root(_)) && !(rhs is Root(_)) {
        let rreg = cache.read_reg(rhs, 1)
        let r_pid = cache.gpr.to_pid[rreg]
        if out.arm {
          let lreg = cache.read_reg(lhs, 0)
          let l_pid = cache.gpr.to_pid[lreg]
          let pin = (if r_pid >= 0 { 1 << r_pid } else { 0 }) |
            (if l_pid >= 0 { 1 << l_pid } else { 0 })
          let dst = cache.reserve_result(
            pinned_mask=pin,
            target_slot=self.next_target_slot(),
          )
          let true_cond = arm_condition(invert_condition(false_cond))
          // csel x_dst, x_lreg, x_rreg, true_cond
          out.a.emit_word(
            0x9a800000U |
            (rreg.reinterpret_as_uint() << 16) |
            (true_cond << 12) |
            (lreg.reinterpret_as_uint() << 5) |
            dst.reinterpret_as_uint(),
          )
        } else {
          let l_reg = cache.resident_reg(lhs)
          let l_pid = if l_reg >= 0 { cache.gpr.to_pid[l_reg] } else { -1 }
          let dst = if l_pid >= 0 &&
            cache.gpr.use_count[l_pid] == 0 &&
            l_reg != rreg {
            cache.gpr.inc(l_pid)
            cache.push(Reg(l_reg))
            l_reg
          } else {
            let pin = if r_pid >= 0 { 1 << r_pid } else { 0 }
            let d = cache.reserve_result(
              pinned_mask=pin,
              target_slot=self.next_target_slot(),
            )
            cache.read(lhs, d)
            d
          }
          out.x.x86_emit_cmovcc_rr(false_cond, dst, rreg)
        }
      } else {
        if !(rhs is Vector(_)) {
          cache.read(rhs, 1)
        }
        cache.read(lhs, 0)
        let done = out.label()
        out.jump(done, cond=invert_condition(false_cond))
        if lhs is Vector(_) {
          cache.read(rhs, 0)
          out.bind_preserving_cache(done)
          cache.vector_result(0)
        } else {
          out.mov(0, 1)
          out.bind_preserving_cache(done)
          if lhs is Root(_) || rhs is Root(_) {
            cache.root_result()
          } else {
            cache.result()
          }
        }
      }
    }
    LocalGet(i) => cache.local_get(i)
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
    F32DemoteF64 => self.resize_float(false)
    F64PromoteF32 => self.resize_float(true)
    F32Nearest => self.round_float(false, 0)
    F32Floor => self.round_float(false, 1)
    F32Ceil => self.round_float(false, 2)
    F32Trunc => self.round_float(false, 3)
    F32ConvertI32S => self.to_float(false, false, false)
    I32TruncF32S => self.trunc_float(false, false, false, false)
    I32TruncSatF32S => self.trunc_float(false, false, false, true)
    F32ConvertI32U => self.to_float(false, false, true)
    I32TruncF32U => self.trunc_float(false, false, true, false)
    I32TruncSatF32U => self.trunc_float(false, false, true, true)
    F32ConvertI64S => self.to_float(true, false, false)
    I64TruncF32S => self.trunc_float(false, true, false, false)
    I64TruncSatF32S => self.trunc_float(false, true, false, true)
    F32ConvertI64U => self.to_float(true, false, true)
    I64TruncF32U => self.trunc_float(false, true, true, false)
    I64TruncSatF32U => self.trunc_float(false, true, true, true)
    F64Nearest => self.round_float(true, 0)
    F64Floor => self.round_float(true, 1)
    F64Ceil => self.round_float(true, 2)
    F64Trunc => self.round_float(true, 3)
    F64ConvertI32S => self.to_float(false, true, false)
    I32TruncF64S => self.trunc_float(true, false, false, false)
    I32TruncSatF64S => self.trunc_float(true, false, false, true)
    F64ConvertI32U => self.to_float(false, true, true)
    I32TruncF64U => self.trunc_float(true, false, true, false)
    I32TruncSatF64U => self.trunc_float(true, false, true, true)
    F64ConvertI64S => self.to_float(true, true, false)
    I64TruncF64S => self.trunc_float(true, true, false, false)
    I64TruncSatF64S => self.trunc_float(true, true, false, true)
    F64ConvertI64U => self.to_float(true, true, true)
    I64TruncF64U => self.trunc_float(true, true, true, false)
    I64TruncSatF64U => self.trunc_float(true, true, true, true)
    F32Eq => self.float_op(Eq, false, target_slot=self.next_target_slot())
    F32Ne => self.float_op(Ne, false, target_slot=self.next_target_slot())
    F32Lt => self.float_op(Lt, false, target_slot=self.next_target_slot())
    F32Le => self.float_op(Le, false, target_slot=self.next_target_slot())
    F32Gt => self.float_op(Gt, false, target_slot=self.next_target_slot())
    F32Ge => self.float_op(Ge, false, target_slot=self.next_target_slot())
    F32Add => self.float_op(Plus, false, target_slot=self.next_target_slot())
    F32Sub => self.float_op(Minus, false, target_slot=self.next_target_slot())
    F32Mul => self.float_op(Times, false, target_slot=self.next_target_slot())
    F32Div => self.float_op(Divide, false, target_slot=self.next_target_slot())
    F32Min => self.float_op(Min, false, target_slot=self.next_target_slot())
    F32Max => self.float_op(Max, false, target_slot=self.next_target_slot())
    F32Sqrt => self.float_op(Root, false, target_slot=self.next_target_slot())
    F64Eq => self.float_op(Eq, true, target_slot=self.next_target_slot())
    F64Ne => self.float_op(Ne, true, target_slot=self.next_target_slot())
    F64Lt => self.float_op(Lt, true, target_slot=self.next_target_slot())
    F64Le => self.float_op(Le, true, target_slot=self.next_target_slot())
    F64Gt => self.float_op(Gt, true, target_slot=self.next_target_slot())
    F64Ge => self.float_op(Ge, true, target_slot=self.next_target_slot())
    F64Add => self.float_op(Plus, true, target_slot=self.next_target_slot())
    F64Sub => self.float_op(Minus, true, target_slot=self.next_target_slot())
    F64Mul => self.float_op(Times, true, target_slot=self.next_target_slot())
    F64Div => self.float_op(Divide, true, target_slot=self.next_target_slot())
    F64Min => self.float_op(Min, true, target_slot=self.next_target_slot())
    F64Max => self.float_op(Max, true, target_slot=self.next_target_slot())
    F64Sqrt => self.float_op(Root, true, target_slot=self.next_target_slot())
    F32Neg | F64Neg | F32Abs | F64Abs | F32Copysign | F64Copysign => {
      let wide = op is F64Neg || op is F64Abs || op is F64Copysign
      let copy = op is F32Copysign || op is F64Copysign
      let sign = if wide { -9223372036854775808L } else { 0x80000000L }
      let tgt = self.next_target_slot()
      if out.arm {
        if copy {
          let rreg = cache.read_fpr(cache.pop(), 1, wide)
          let lreg = cache.read_fpr(cache.pop(), 0, wide)
          let r_pid = cache.fpr.to_pid[rreg]
          let l_pid = cache.fpr.to_pid[lreg]
          let pin = (if r_pid >= 0 { 1 << r_pid } else { 0 }) |
            (if l_pid >= 0 { 1 << l_pid } else { 0 })
          let dst = cache.float_result(wide, pinned_mask=pin, target_slot=tgt)
          cache.load_const_fpr(dst, sign, wide)
          // bsl v_dst.16b, v_rreg.16b, v_lreg.16b
          out.a.emit_word(
            0x6e601c00U |
            (lreg.reinterpret_as_uint() << 16) |
            (rreg.reinterpret_as_uint() << 5) |
            dst.reinterpret_as_uint(),
          )
        } else {
          let src = cache.float_input(0, wide)
          let src_pid = cache.fpr.to_pid[src]
          let pin = if src_pid >= 0 { 1 << src_pid } else { 0 }
          let dst = cache.float_result(wide, pinned_mask=pin, target_slot=tgt)
          let base = if op is F32Neg || op is F64Neg {
            0x1e214000U
          } else {
            0x1e20c000U
          }
          out.a.emit_word(
            base |
            (if wide { 0x400000U } else { 0U }) |
            (src * 32 + dst).reinterpret_as_uint(),
          )
        }
      } else if copy {
        let rreg = cache.read_fpr(cache.pop(), 1, wide)
        let lreg = cache.read_fpr(cache.pop(), 0, wide)
        cache.load_const_fpr(2, sign, wide)
        out.fp_mov(3, 2)
        out.x.x86_emit_xmm(Andps, 3, rreg)
        out.x.x86_emit_xmm(Andnps, 2, lreg)
        out.x.x86_emit_xmm(Orps, 2, 3)
        out.fp_mov(cache.float_result(wide, target_slot=tgt), 2)
      } else if op is F32Neg || op is F64Neg {
        let sreg = cache.read_fpr(cache.pop(), 0, wide)
        let s_pid = cache.fpr.to_pid[sreg]
        cache.load_const_fpr(1, sign, wide)
        let dst = if s_pid >= 0 && cache.fpr.use_count[s_pid] == 0 {
          cache.fpr.inc(s_pid)
          cache.set_fpr_wide(s_pid, wide)
          cache.push(FloatReg(sreg, wide))
          sreg
        } else {
          let pin = if s_pid >= 0 { 1 << s_pid } else { 0 }
          let d = cache.float_result(wide, pinned_mask=pin, target_slot=tgt)
          out.fp_mov(d, sreg)
          d
        }
        out.x.x86_emit_xmm(Xorps, dst, 1)
      } else {
        let sreg = cache.read_fpr(cache.pop(), 0, wide)
        let s_pid = cache.fpr.to_pid[sreg]
        let pin = if s_pid >= 0 { 1 << s_pid } else { 0 }
        let dst = cache.float_result(wide, pinned_mask=pin, target_slot=tgt)
        cache.load_const_fpr(dst, sign, wide)
        out.x.x86_emit_xmm(Andnps, dst, sreg)
      }
    }
    F32Load(m, _, k) =>
      cache.float_access(self.ctx, m, k, 4, target_slot=self.next_target_slot())
    F64Load(m, _, k) =>
      cache.float_access(self.ctx, m, k, 8, target_slot=self.next_target_slot())
    F32Store(m, _, k) => cache.float_access(self.ctx, m, k, 4, store=true)
    F64Store(m, _, k) => cache.float_access(self.ctx, m, k, 8, store=true)
    I32Eqz | I64Eqz => {
      let reg = cache.read_reg(cache.pop(), 0)
      out.test_zero(reg, wide=op is I64Eqz)
      self.condition_result(RawEq)
    }
    I32Add | I32Sub =>
      if !self.counter_update(op is I32Sub) {
        cache.binary(
          if op is I32Add {
            Add
          } else {
            Sub
          },
          false,
          target_slot=self.next_target_slot(),
        )
      }
    I32Mul => cache.binary(Mul, false, target_slot=self.next_target_slot())
    I32DivS =>
      cache.binary(Div(true, false), false, target_slot=self.next_target_slot())
    I32DivU =>
      cache.binary(
        Div(false, false),
        false,
        target_slot=self.next_target_slot(),
      )
    I32RemS =>
      cache.binary(Div(true, true), false, target_slot=self.next_target_slot())
    I32RemU =>
      cache.binary(Div(false, true), false, target_slot=self.next_target_slot())
    I32And => cache.binary(And, false, target_slot=self.next_target_slot())
    I32Or => cache.binary(Or, false, target_slot=self.next_target_slot())
    I32Xor => cache.binary(Xor, false, target_slot=self.next_target_slot())
    I32Shl => cache.binary(Shl, false, target_slot=self.next_target_slot())
    I32ShrS => cache.binary(Sar, false, target_slot=self.next_target_slot())
    I32ShrU => cache.binary(Shr, false, target_slot=self.next_target_slot())
    I32Rotl => cache.binary(Rol, false, target_slot=self.next_target_slot())
    I32Rotr => cache.binary(Ror, false, target_slot=self.next_target_slot())
    I32Eq => self.compare(RawEq, false)
    I32Ne => self.compare(RawNe, false)
    I32LtS => self.compare(RawLt, false)
    I32LtU => self.compare(RawLo, false)
    I32GtS => self.compare(RawGt, false)
    I32GtU => self.compare(RawHi, false)
    I32LeS => self.compare(RawLe, false)
    I32LeU => self.compare(RawLs, false)
    I32GeS => self.compare(RawGe, false)
    I32GeU => self.compare(RawHs, false)
    I64Add128 | I64Sub128 => {
      cache.take(11)
      cache.take(1)
      cache.take(2)
      cache.take(0)
      let add = op is I64Add128
      if out.arm {
        out.a.emit_word(if add { 0xab010000U } else { 0xeb010000U }) // adds/subs x0,x0,x1
        out.a.emit_word(if add { 0x9a0b0042U } else { 0xda0b0042U }) // adc/sbc x2,x2,x11
      } else {
        out.binary(if add { Add } else { Sub }, true)
        out.x.emit_byte(0x4c)
        out.x.emit_byte(if add { 0x11 } else { 0x19 })
        out.x.emit_byte(0xda) // adc/sbb rdx,r11
      }
      cache.result()
      out.mov(cache.reserve_result(), 2)
    }
    I64MulWideS | I64MulWideU => {
      cache.take(1)
      cache.take(0)
      if out.arm {
        out.a.emit_word(
          if op is I64MulWideS {
            0x9b417c02U
          } else {
            0x9bc17c02U
          },
        ) // smulh/umulh x2,x0,x1
        out.binary(Mul, true)
      } else if op is I64MulWideS {
        out.x.x86_emit_imul1_r64(1)
      } else {
        out.x.x86_emit_mul_r64(1)
      }
      cache.result()
      out.mov(cache.reserve_result(), 2)
    }
    I64Add => cache.binary(Add, true, target_slot=self.next_target_slot())
    I64Sub => cache.binary(Sub, true, target_slot=self.next_target_slot())
    I64Mul => cache.binary(Mul, true, target_slot=self.next_target_slot())
    I64DivS =>
      cache.binary(Div(true, false), true, target_slot=self.next_target_slot())
    I64DivU =>
      cache.binary(Div(false, false), true, target_slot=self.next_target_slot())
    I64RemS =>
      cache.binary(Div(true, true), true, target_slot=self.next_target_slot())
    I64RemU =>
      cache.binary(Div(false, true), true, target_slot=self.next_target_slot())
    I64And => cache.binary(And, true, target_slot=self.next_target_slot())
    I64Or => cache.binary(Or, true, target_slot=self.next_target_slot())
    I64Xor => cache.binary(Xor, true, target_slot=self.next_target_slot())
    I64Shl => cache.binary(Shl, true, target_slot=self.next_target_slot())
    I64ShrS => cache.binary(Sar, true, target_slot=self.next_target_slot())
    I64ShrU => cache.binary(Shr, true, target_slot=self.next_target_slot())
    I64Rotl => cache.binary(Rol, true, target_slot=self.next_target_slot())
    I64Rotr => cache.binary(Ror, true, target_slot=self.next_target_slot())
    I64Eq => self.compare(RawEq, true)
    I64Ne => self.compare(RawNe, true)
    I64LtS => self.compare(RawLt, true)
    I64LtU => self.compare(RawLo, true)
    I64GtS => self.compare(RawGt, true)
    I64GtU => self.compare(RawHi, true)
    I64LeS => self.compare(RawLe, true)
    I64LeU => self.compare(RawLs, true)
    I64GeS => self.compare(RawGe, true)
    I64GeU => self.compare(RawHs, true)
    I32WrapI64 | I64ExtendI32U => {
      let top = cache.pop()
      if top is Const(n) {
        cache.push(Const(n & 0xffffffffL))
      } else {
        let tgt = self.next_target_slot()
        if top is Reg(r) {
          let pid = cache.gpr.to_pid[r]
          if pid >= 0 && cache.gpr.use_count[pid] == 0 {
            cache.gpr.inc(pid)
            cache.push(Reg(r))
            out.mov(r, r, wide=false)
            return
          }
          let pin = if pid >= 0 { 1 << pid } else { 0 }
          let dst = cache.reserve_result(pinned_mask=pin, target_slot=tgt)
          out.mov(dst, r, wide=false)
        } else {
          let src = cache.resident_reg(top)
          if src >= 0 {
            let pid = cache.gpr.to_pid[src]
            let pin = if pid >= 0 { 1 << pid } else { 0 }
            let dst = cache.reserve_result(pinned_mask=pin, target_slot=tgt)
            out.mov(dst, src, wide=false)
          } else {
            let dst = cache.reserve_result(target_slot=tgt)
            match top {
              Slot(i) if !out.arm || i < 2048 =>
                if out.arm {
                  out.arm_mem(0xb9400000U, dst, out.sp, i * 2)
                } else {
                  out.x.x86_emit_mov_r32_m32(dst, out.sp, i * 8)
                }
              _ => {
                cache.read(top, dst)
                out.mov(dst, dst, wide=false)
              }
            }
          }
        }
      }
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
      cache.result(target_slot=self.next_target_slot())
    }
    I32Load(m, _, k) | I64Load32U(m, _, k) =>
      cache.access(self.ctx, m, k, 4, target_slot=self.next_target_slot())
    I64Load(m, _, k) =>
      cache.access(self.ctx, m, k, 8, target_slot=self.next_target_slot())
    I32Load8U(m, _, k) | I64Load8U(m, _, k) =>
      cache.access(self.ctx, m, k, 1, target_slot=self.next_target_slot())
    I32Load8S(m, _, k) | I64Load8S(m, _, k) =>
      cache.access(
        self.ctx,
        m,
        k,
        1,
        signed=true,
        target_slot=self.next_target_slot(),
      )
    I32Load16U(m, _, k) | I64Load16U(m, _, k) =>
      cache.access(self.ctx, m, k, 2, target_slot=self.next_target_slot())
    I32Load16S(m, _, k) | I64Load16S(m, _, k) =>
      cache.access(
        self.ctx,
        m,
        k,
        2,
        signed=true,
        target_slot=self.next_target_slot(),
      )
    I64Load32S(m, _, k) =>
      cache.access(
        self.ctx,
        m,
        k,
        4,
        signed=true,
        target_slot=self.next_target_slot(),
      )
    I32Store(m, _, k) | I64Store32(m, _, k) =>
      cache.access(self.ctx, m, k, 4, store=true)
    I64Store(m, _, k) => cache.access(self.ctx, m, k, 8, store=true)
    I32Store8(m, _, k) | I64Store8(m, _, k) =>
      cache.access(self.ctx, m, k, 1, store=true)
    I32Store16(m, _, k) | I64Store16(m, _, k) =>
      cache.access(self.ctx, m, k, 2, store=true)
    V128Const(bytes) => {
      for i in 0..<2 {
        out.imm(0, @types.bytes_to_int64_le(bytes, i * 8))
        out.store(0, (cache.next() + i) * 8)
      }
      cache.push_home(V128)
    }
    V128Load(m, _, k) => self.vector_access(m, k, 16)
    V128Load8x8S(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I16x8, Signed))),
      )
    V128Load8x8U(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I16x8, Unsigned))),
      )
    V128Load16x4S(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I32x4, Signed))),
      )
    V128Load16x4U(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I32x4, Unsigned))),
      )
    V128Load32x2S(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I64x2, Signed))),
      )
    V128Load32x2U(m, _, k) =>
      self.vector_access(
        m,
        k,
        8,
        transform=Some(Convert(ExtendLow(I64x2, Unsigned))),
      )
    V128Load8Splat(m, _, k) =>
      self.vector_access(m, k, 1, transform=Some(Splat(I8x16)))
    V128Load16Splat(m, _, k) =>
      self.vector_access(m, k, 2, transform=Some(Splat(I16x8)))
    V128Load32Splat(m, _, k) =>
      self.vector_access(m, k, 4, transform=Some(Splat(I32x4)))
    V128Load64Splat(m, _, k) =>
      self.vector_access(m, k, 8, transform=Some(Splat(I64x2)))
    V128Load32Zero(m, _, k) => self.vector_access(m, k, 4)
    V128Load64Zero(m, _, k) => self.vector_access(m, k, 8)
    V128Store(m, _, k) => self.vector_access(m, k, 16, store=true)
    V128Load8Lane(m, _, k, i) =>
      self.vector_access(m, k, 1, transform=Some(ReplaceLane(I8x16, i)))
    V128Load16Lane(m, _, k, i) =>
      self.vector_access(m, k, 2, transform=Some(ReplaceLane(I16x8, i)))
    V128Load32Lane(m, _, k, i) =>
      self.vector_access(m, k, 4, transform=Some(ReplaceLane(I32x4, i)))
    V128Load64Lane(m, _, k, i) =>
      self.vector_access(m, k, 8, transform=Some(ReplaceLane(I64x2, i)))
    V128Store8Lane(m, _, k, i) =>
      self.vector_access(
        m,
        k,
        1,
        store=true,
        transform=Some(ExtractLane(I8x16, i, Some(Unsigned))),
      )
    V128Store16Lane(m, _, k, i) =>
      self.vector_access(
        m,
        k,
        2,
        store=true,
        transform=Some(ExtractLane(I16x8, i, Some(Unsigned))),
      )
    V128Store32Lane(m, _, k, i) =>
      self.vector_access(
        m,
        k,
        4,
        store=true,
        transform=Some(ExtractLane(I32x4, i, None)),
      )
    V128Store64Lane(m, _, k, i) =>
      self.vector_access(
        m,
        k,
        8,
        store=true,
        transform=Some(ExtractLane(I64x2, i, None)),
      )
    I8x16Shuffle(mask) =>
      self.vector(Shuffle(FixedArray::makei(16, i => mask[i])))
    I8x16Swizzle => self.vector(Swizzle)
    I8x16Splat => self.vector(Splat(I8x16))
    I16x8Splat => self.vector(Splat(I16x8))
    I32x4Splat => self.vector(Splat(I32x4))
    I64x2Splat => self.vector(Splat(I64x2))
    F32x4Splat => self.vector(Splat(F32x4))
    F64x2Splat => self.vector(Splat(F64x2))
    I8x16ExtractLaneS(i) => self.vector(ExtractLane(I8x16, i, Some(Signed)))
    I8x16ExtractLaneU(i) => self.vector(ExtractLane(I8x16, i, Some(Unsigned)))
    I16x8ExtractLaneS(i) => self.vector(ExtractLane(I16x8, i, Some(Signed)))
    I16x8ExtractLaneU(i) => self.vector(ExtractLane(I16x8, i, Some(Unsigned)))
    I32x4ExtractLane(i) => self.vector(ExtractLane(I32x4, i, None))
    I64x2ExtractLane(i) => self.vector(ExtractLane(I64x2, i, None))
    F32x4ExtractLane(i) => self.vector(ExtractLane(F32x4, i, None))
    F64x2ExtractLane(i) => self.vector(ExtractLane(F64x2, i, None))
    I8x16ReplaceLane(i) => self.vector(ReplaceLane(I8x16, i))
    I16x8ReplaceLane(i) => self.vector(ReplaceLane(I16x8, i))
    I32x4ReplaceLane(i) => self.vector(ReplaceLane(I32x4, i))
    I64x2ReplaceLane(i) => self.vector(ReplaceLane(I64x2, i))
    F32x4ReplaceLane(i) => self.vector(ReplaceLane(F32x4, i))
    F64x2ReplaceLane(i) => self.vector(ReplaceLane(F64x2, i))
    I8x16Eq => self.vector(IntCompare(I8x16, Equal))
    I8x16Ne => self.vector(IntCompare(I8x16, NotEqual))
    I8x16LtS => self.vector(IntCompare(I8x16, LessThan(Signed)))
    I8x16LtU => self.vector(IntCompare(I8x16, LessThan(Unsigned)))
    I8x16GtS => self.vector(IntCompare(I8x16, GreaterThan(Signed)))
    I8x16GtU => self.vector(IntCompare(I8x16, GreaterThan(Unsigned)))
    I8x16LeS => self.vector(IntCompare(I8x16, LessOrEqual(Signed)))
    I8x16LeU => self.vector(IntCompare(I8x16, LessOrEqual(Unsigned)))
    I8x16GeS => self.vector(IntCompare(I8x16, GreaterOrEqual(Signed)))
    I8x16GeU => self.vector(IntCompare(I8x16, GreaterOrEqual(Unsigned)))
    I16x8Eq => self.vector(IntCompare(I16x8, Equal))
    I16x8Ne => self.vector(IntCompare(I16x8, NotEqual))
    I16x8LtS => self.vector(IntCompare(I16x8, LessThan(Signed)))
    I16x8LtU => self.vector(IntCompare(I16x8, LessThan(Unsigned)))
    I16x8GtS => self.vector(IntCompare(I16x8, GreaterThan(Signed)))
    I16x8GtU => self.vector(IntCompare(I16x8, GreaterThan(Unsigned)))
    I16x8LeS => self.vector(IntCompare(I16x8, LessOrEqual(Signed)))
    I16x8LeU => self.vector(IntCompare(I16x8, LessOrEqual(Unsigned)))
    I16x8GeS => self.vector(IntCompare(I16x8, GreaterOrEqual(Signed)))
    I16x8GeU => self.vector(IntCompare(I16x8, GreaterOrEqual(Unsigned)))
    I32x4Eq => self.vector(IntCompare(I32x4, Equal))
    I32x4Ne => self.vector(IntCompare(I32x4, NotEqual))
    I32x4LtS => self.vector(IntCompare(I32x4, LessThan(Signed)))
    I32x4LtU => self.vector(IntCompare(I32x4, LessThan(Unsigned)))
    I32x4GtS => self.vector(IntCompare(I32x4, GreaterThan(Signed)))
    I32x4GtU => self.vector(IntCompare(I32x4, GreaterThan(Unsigned)))
    I32x4LeS => self.vector(IntCompare(I32x4, LessOrEqual(Signed)))
    I32x4LeU => self.vector(IntCompare(I32x4, LessOrEqual(Unsigned)))
    I32x4GeS => self.vector(IntCompare(I32x4, GreaterOrEqual(Signed)))
    I32x4GeU => self.vector(IntCompare(I32x4, GreaterOrEqual(Unsigned)))
    I64x2Eq => self.vector(IntCompare(I64x2, Equal))
    I64x2Ne => self.vector(IntCompare(I64x2, NotEqual))
    I64x2LtS => self.vector(IntCompare(I64x2, LessThan(Signed)))
    I64x2GtS => self.vector(IntCompare(I64x2, GreaterThan(Signed)))
    I64x2LeS => self.vector(IntCompare(I64x2, LessOrEqual(Signed)))
    I64x2GeS => self.vector(IntCompare(I64x2, GreaterOrEqual(Signed)))
    F32x4Eq => self.vector(FloatCompare(F32x4, Equal))
    F32x4Ne => self.vector(FloatCompare(F32x4, NotEqual))
    F32x4Lt => self.vector(FloatCompare(F32x4, LessThan))
    F32x4Gt => self.vector(FloatCompare(F32x4, GreaterThan))
    F32x4Le => self.vector(FloatCompare(F32x4, LessOrEqual))
    F32x4Ge => self.vector(FloatCompare(F32x4, GreaterOrEqual))
    F64x2Eq => self.vector(FloatCompare(F64x2, Equal))
    F64x2Ne => self.vector(FloatCompare(F64x2, NotEqual))
    F64x2Lt => self.vector(FloatCompare(F64x2, LessThan))
    F64x2Gt => self.vector(FloatCompare(F64x2, GreaterThan))
    F64x2Le => self.vector(FloatCompare(F64x2, LessOrEqual))
    F64x2Ge => self.vector(FloatCompare(F64x2, GreaterOrEqual))
    V128Not => self.vector(Bitwise(Not))
    V128And => self.vector(Bitwise(And))
    V128AndNot => self.vector(Bitwise(AndNot))
    V128Or => self.vector(Bitwise(Or))
    V128Xor => self.vector(Bitwise(Xor))
    V128Bitselect => self.vector(Bitwise(BitSelect))
    V128AnyTrue => self.vector(Predicate(AnyTrue))
    I8x16Abs => self.vector(IntUnary(I8x16, Absolute))
    I8x16Neg => self.vector(IntUnary(I8x16, Negate))
    I8x16Popcnt => self.vector(IntUnary(I8x16, PopulationCount))
    I8x16AllTrue => self.vector(Predicate(AllTrue(I8x16)))
    I8x16Bitmask => self.vector(Predicate(BitMask(I8x16)))
    I8x16NarrowI16x8S => self.vector(Convert(Narrow(I8x16, Signed)))
    I8x16NarrowI16x8U => self.vector(Convert(Narrow(I8x16, Unsigned)))
    I8x16Shl => self.vector(IntShift(I8x16, Left))
    I8x16ShrS => self.vector(IntShift(I8x16, Right(Signed)))
    I8x16ShrU => self.vector(IntShift(I8x16, Right(Unsigned)))
    I8x16Add => self.vector(IntBinary(I8x16, Add))
    I8x16AddSatS => self.vector(IntBinary(I8x16, SaturatingAdd(Signed)))
    I8x16AddSatU => self.vector(IntBinary(I8x16, SaturatingAdd(Unsigned)))
    I8x16Sub => self.vector(IntBinary(I8x16, Sub))
    I8x16SubSatS => self.vector(IntBinary(I8x16, SaturatingSub(Signed)))
    I8x16SubSatU => self.vector(IntBinary(I8x16, SaturatingSub(Unsigned)))
    I8x16MinS => self.vector(IntBinary(I8x16, Min(Signed)))
    I8x16MinU => self.vector(IntBinary(I8x16, Min(Unsigned)))
    I8x16MaxS => self.vector(IntBinary(I8x16, Max(Signed)))
    I8x16MaxU => self.vector(IntBinary(I8x16, Max(Unsigned)))
    I8x16AvgrU => self.vector(IntBinary(I8x16, AverageUnsigned))
    I16x8ExtAddPairwiseI8x16S =>
      self.vector(IntUnary(I16x8, ExtendAddPairwise(Signed)))
    I16x8ExtAddPairwiseI8x16U =>
      self.vector(IntUnary(I16x8, ExtendAddPairwise(Unsigned)))
    I16x8Abs => self.vector(IntUnary(I16x8, Absolute))
    I16x8Neg => self.vector(IntUnary(I16x8, Negate))
    I16x8Q15MulrSatS =>
      self.vector(IntBinary(I16x8, Q15MultiplyRoundedSaturating))
    I16x8AllTrue => self.vector(Predicate(AllTrue(I16x8)))
    I16x8Bitmask => self.vector(Predicate(BitMask(I16x8)))
    I16x8NarrowI32x4S => self.vector(Convert(Narrow(I16x8, Signed)))
    I16x8NarrowI32x4U => self.vector(Convert(Narrow(I16x8, Unsigned)))
    I16x8ExtendLowI8x16S => self.vector(Convert(ExtendLow(I16x8, Signed)))
    I16x8ExtendHighI8x16S => self.vector(Convert(ExtendHigh(I16x8, Signed)))
    I16x8ExtendLowI8x16U => self.vector(Convert(ExtendLow(I16x8, Unsigned)))
    I16x8ExtendHighI8x16U => self.vector(Convert(ExtendHigh(I16x8, Unsigned)))
    I16x8Shl => self.vector(IntShift(I16x8, Left))
    I16x8ShrS => self.vector(IntShift(I16x8, Right(Signed)))
    I16x8ShrU => self.vector(IntShift(I16x8, Right(Unsigned)))
    I16x8Add => self.vector(IntBinary(I16x8, Add))
    I16x8AddSatS => self.vector(IntBinary(I16x8, SaturatingAdd(Signed)))
    I16x8AddSatU => self.vector(IntBinary(I16x8, SaturatingAdd(Unsigned)))
    I16x8Sub => self.vector(IntBinary(I16x8, Sub))
    I16x8SubSatS => self.vector(IntBinary(I16x8, SaturatingSub(Signed)))
    I16x8SubSatU => self.vector(IntBinary(I16x8, SaturatingSub(Unsigned)))
    I16x8Mul => self.vector(IntBinary(I16x8, Mul))
    I16x8MinS => self.vector(IntBinary(I16x8, Min(Signed)))
    I16x8MinU => self.vector(IntBinary(I16x8, Min(Unsigned)))
    I16x8MaxS => self.vector(IntBinary(I16x8, Max(Signed)))
    I16x8MaxU => self.vector(IntBinary(I16x8, Max(Unsigned)))
    I16x8AvgrU => self.vector(IntBinary(I16x8, AverageUnsigned))
    I16x8ExtMulLowI8x16S =>
      self.vector(IntBinary(I16x8, ExtendMultiply(Low, Signed)))
    I16x8ExtMulHighI8x16S =>
      self.vector(IntBinary(I16x8, ExtendMultiply(High, Signed)))
    I16x8ExtMulLowI8x16U =>
      self.vector(IntBinary(I16x8, ExtendMultiply(Low, Unsigned)))
    I16x8ExtMulHighI8x16U =>
      self.vector(IntBinary(I16x8, ExtendMultiply(High, Unsigned)))
    I32x4ExtAddPairwiseI16x8S =>
      self.vector(IntUnary(I32x4, ExtendAddPairwise(Signed)))
    I32x4ExtAddPairwiseI16x8U =>
      self.vector(IntUnary(I32x4, ExtendAddPairwise(Unsigned)))
    I32x4Abs => self.vector(IntUnary(I32x4, Absolute))
    I32x4Neg => self.vector(IntUnary(I32x4, Negate))
    I32x4AllTrue => self.vector(Predicate(AllTrue(I32x4)))
    I32x4Bitmask => self.vector(Predicate(BitMask(I32x4)))
    I32x4ExtendLowI16x8S => self.vector(Convert(ExtendLow(I32x4, Signed)))
    I32x4ExtendHighI16x8S => self.vector(Convert(ExtendHigh(I32x4, Signed)))
    I32x4ExtendLowI16x8U => self.vector(Convert(ExtendLow(I32x4, Unsigned)))
    I32x4ExtendHighI16x8U => self.vector(Convert(ExtendHigh(I32x4, Unsigned)))
    I32x4Shl => self.vector(IntShift(I32x4, Left))
    I32x4ShrS => self.vector(IntShift(I32x4, Right(Signed)))
    I32x4ShrU => self.vector(IntShift(I32x4, Right(Unsigned)))
    I32x4Add => self.vector(IntBinary(I32x4, Add))
    I32x4Sub => self.vector(IntBinary(I32x4, Sub))
    I32x4Mul => self.vector(IntBinary(I32x4, Mul))
    I32x4MinS => self.vector(IntBinary(I32x4, Min(Signed)))
    I32x4MinU => self.vector(IntBinary(I32x4, Min(Unsigned)))
    I32x4MaxS => self.vector(IntBinary(I32x4, Max(Signed)))
    I32x4MaxU => self.vector(IntBinary(I32x4, Max(Unsigned)))
    I32x4DotI16x8S => self.vector(IntBinary(I32x4, Dot16To32Signed))
    I32x4ExtMulLowI16x8S =>
      self.vector(IntBinary(I32x4, ExtendMultiply(Low, Signed)))
    I32x4ExtMulHighI16x8S =>
      self.vector(IntBinary(I32x4, ExtendMultiply(High, Signed)))
    I32x4ExtMulLowI16x8U =>
      self.vector(IntBinary(I32x4, ExtendMultiply(Low, Unsigned)))
    I32x4ExtMulHighI16x8U =>
      self.vector(IntBinary(I32x4, ExtendMultiply(High, Unsigned)))
    I64x2Abs => self.vector(IntUnary(I64x2, Absolute))
    I64x2Neg => self.vector(IntUnary(I64x2, Negate))
    I64x2AllTrue => self.vector(Predicate(AllTrue(I64x2)))
    I64x2Bitmask => self.vector(Predicate(BitMask(I64x2)))
    I64x2ExtendLowI32x4S => self.vector(Convert(ExtendLow(I64x2, Signed)))
    I64x2ExtendHighI32x4S => self.vector(Convert(ExtendHigh(I64x2, Signed)))
    I64x2ExtendLowI32x4U => self.vector(Convert(ExtendLow(I64x2, Unsigned)))
    I64x2ExtendHighI32x4U => self.vector(Convert(ExtendHigh(I64x2, Unsigned)))
    I64x2Shl => self.vector(IntShift(I64x2, Left))
    I64x2ShrS => self.vector(IntShift(I64x2, Right(Signed)))
    I64x2ShrU => self.vector(IntShift(I64x2, Right(Unsigned)))
    I64x2Add => self.vector(IntBinary(I64x2, Add))
    I64x2Sub => self.vector(IntBinary(I64x2, Sub))
    I64x2Mul => self.vector(IntBinary(I64x2, Mul))
    I64x2ExtMulLowI32x4S =>
      self.vector(IntBinary(I64x2, ExtendMultiply(Low, Signed)))
    I64x2ExtMulHighI32x4S =>
      self.vector(IntBinary(I64x2, ExtendMultiply(High, Signed)))
    I64x2ExtMulLowI32x4U =>
      self.vector(IntBinary(I64x2, ExtendMultiply(Low, Unsigned)))
    I64x2ExtMulHighI32x4U =>
      self.vector(IntBinary(I64x2, ExtendMultiply(High, Unsigned)))
    F32x4Ceil => self.vector(FloatUnary(F32x4, Ceil))
    F32x4Floor => self.vector(FloatUnary(F32x4, Floor))
    F32x4Trunc => self.vector(FloatUnary(F32x4, Truncate))
    F32x4Nearest => self.vector(FloatUnary(F32x4, Nearest))
    F32x4Abs => self.vector(FloatUnary(F32x4, Absolute))
    F32x4Neg => self.vector(FloatUnary(F32x4, Negate))
    F32x4Sqrt => self.vector(FloatUnary(F32x4, SquareRoot))
    F32x4Add => self.vector(FloatBinary(F32x4, Add))
    F32x4Sub => self.vector(FloatBinary(F32x4, Sub))
    F32x4Mul => self.vector(FloatBinary(F32x4, Mul))
    F32x4Div => self.vector(FloatBinary(F32x4, Div))
    F32x4Min => self.vector(FloatBinary(F32x4, Min))
    F32x4Max => self.vector(FloatBinary(F32x4, Max))
    F32x4Pmin => self.vector(FloatBinary(F32x4, PseudoMin))
    F32x4Pmax => self.vector(FloatBinary(F32x4, PseudoMax))
    F64x2Ceil => self.vector(FloatUnary(F64x2, Ceil))
    F64x2Floor => self.vector(FloatUnary(F64x2, Floor))
    F64x2Trunc => self.vector(FloatUnary(F64x2, Truncate))
    F64x2Nearest => self.vector(FloatUnary(F64x2, Nearest))
    F64x2Abs => self.vector(FloatUnary(F64x2, Absolute))
    F64x2Neg => self.vector(FloatUnary(F64x2, Negate))
    F64x2Sqrt => self.vector(FloatUnary(F64x2, SquareRoot))
    F64x2Add => self.vector(FloatBinary(F64x2, Add))
    F64x2Sub => self.vector(FloatBinary(F64x2, Sub))
    F64x2Mul => self.vector(FloatBinary(F64x2, Mul))
    F64x2Div => self.vector(FloatBinary(F64x2, Div))
    F64x2Min => self.vector(FloatBinary(F64x2, Min))
    F64x2Max => self.vector(FloatBinary(F64x2, Max))
    F64x2Pmin => self.vector(FloatBinary(F64x2, PseudoMin))
    F64x2Pmax => self.vector(FloatBinary(F64x2, PseudoMax))
    I32x4TruncSatF32x4S =>
      self.vector(Convert(FloatToInt(F32x4, I32x4, Signed, Saturating)))
    I32x4TruncSatF32x4U =>
      self.vector(Convert(FloatToInt(F32x4, I32x4, Unsigned, Saturating)))
    F32x4ConvertI32x4S => self.vector(Convert(IntToFloat(I32x4, F32x4, Signed)))
    F32x4ConvertI32x4U =>
      self.vector(Convert(IntToFloat(I32x4, F32x4, Unsigned)))
    I32x4TruncSatF64x2SZero =>
      self.vector(Convert(FloatToInt(F64x2, I32x4, Signed, Saturating)))
    I32x4TruncSatF64x2UZero =>
      self.vector(Convert(FloatToInt(F64x2, I32x4, Unsigned, Saturating)))
    F64x2ConvertLowI32x4S =>
      self.vector(Convert(IntToFloat(I32x4, F64x2, Signed)))
    F64x2ConvertLowI32x4U =>
      self.vector(Convert(IntToFloat(I32x4, F64x2, Unsigned)))
    F32x4DemoteF64x2Zero => self.vector(Convert(DemoteZeroF64x2))
    F64x2PromoteLowF32x4 => self.vector(Convert(PromoteLowF32x4))
    I8x16RelaxedSwizzle => self.vector(Swizzle)
    I32x4RelaxedTruncF32x4S =>
      self.vector(Convert(FloatToInt(F32x4, I32x4, Signed, Saturating)))
    I32x4RelaxedTruncF32x4U =>
      self.vector(Convert(FloatToInt(F32x4, I32x4, Unsigned, Saturating)))
    I32x4RelaxedTruncF64x2SZero =>
      self.vector(Convert(FloatToInt(F64x2, I32x4, Signed, Saturating)))
    I32x4RelaxedTruncF64x2UZero =>
      self.vector(Convert(FloatToInt(F64x2, I32x4, Unsigned, Saturating)))
    F32x4RelaxedMadd => self.vector(FloatTernary(F32x4, FusedMultiplyAdd))
    F32x4RelaxedNmadd =>
      self.vector(FloatTernary(F32x4, FusedNegatedMultiplyAdd))
    F64x2RelaxedMadd => self.vector(FloatTernary(F64x2, FusedMultiplyAdd))
    F64x2RelaxedNmadd =>
      self.vector(FloatTernary(F64x2, FusedNegatedMultiplyAdd))
    I8x16RelaxedLaneselect => self.vector(Bitwise(BitSelect))
    I16x8RelaxedLaneselect => self.vector(Bitwise(BitSelect))
    I32x4RelaxedLaneselect => self.vector(Bitwise(BitSelect))
    I64x2RelaxedLaneselect => self.vector(Bitwise(BitSelect))
    F32x4RelaxedMin => self.vector(FloatBinary(F32x4, Min))
    F32x4RelaxedMax => self.vector(FloatBinary(F32x4, Max))
    F64x2RelaxedMin => self.vector(FloatBinary(F64x2, Min))
    F64x2RelaxedMax => self.vector(FloatBinary(F64x2, Max))
    I16x8RelaxedQ15mulrS =>
      self.vector(IntBinary(I16x8, Q15MultiplyRoundedSaturating))
    I16x8RelaxedDotI8x16I7x16S => self.vector(Relaxed(Dot8To16Signed))
    I32x4RelaxedDotI8x16I7x16AddS => self.vector(Relaxed(Dot8To32AddSigned))
    ContNew(_)
    | ContBind(_, _)
    | Suspend(_)
    | Resume(_, _)
    | ResumeThrow(_, _, _)
    | ResumeThrowRef(_, _)
    | Switch(_, _) => raise ExperimentalInstruction(self.ordinal, op)
  }
}
