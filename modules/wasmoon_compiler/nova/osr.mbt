///|
priv struct OsrExit {
  label : Int32
  header : Int32
  snapshot : LocalCacheSnapshot
  ordinal : Int32
  signature : @types.FuncType
}

///|
/// Allocation stack maps have one owner per function index. A later
/// instruction can disqualify even an earlier loop in the same function.
fn Compiler::check_osr(self : Compiler, op : @types.Instruction) -> Unit {
  match op {
    TryTable(_, _, _)
    | StructNew(_)
    | StructNewDefault(_)
    | ArrayNew(_)
    | ArrayNewDefault(_)
    | ArrayNewFixed(_, _)
    | ArrayNewData(_, _)
    | ArrayNewElem(_, _) => self.osr = None
    _ => ()
  }
}

///|
/// Locals and results are common to every loop. Only the operand prefix
/// and loop arguments distinguish signatures within this function.
fn Compiler::osr_signature(
  self : Compiler,
  stack : Array[@types.ValueType],
) -> @types.FuncType? raise Error {
  if self.osr_signatures.get(stack) is Some(signature) {
    return signature
  }
  let module_ = self.ctx.module_
  let body = self.index - self.ctx.imports
  let ft = module_.validated_func_type_at(module_.funcs[body])
  let params = ft.params[:].to_owned()
  params.append(module_.codes[body].locals[:])
  params.append(stack[:])
  let signature = @types.FuncType(params, ft.results)
  let sig = (self.ctx.signature)(signature)
  let plan = self.ctx.abi.call_plan(
    Signature([Ptr64, ..sig.params], sig.results),
  )
  let mut slot = self.cache.base
  for ty in stack {
    slot += if ty is V128 { 2 } else { 1 }
  }
  let result = if slot * 8 + plan.stack_size > 32768 ||
    plan.stack_size + plan.result_area_size > 32752 {
    None
  } else {
    Some(signature)
  }
  self.osr_signatures[stack] = result
  result
}

///|
fn Compiler::osr_label(
  self : Compiler,
  depth : Int32,
  dest : Control,
  header : Int32,
  snapshot : LocalCacheSnapshot,
) -> Int32? raise Error {
  guard self.osr is Some(_) else { return None }
  if dest.osr_label is Some(_) {
    return dest.osr_label
  }
  let stack : Array[@types.ValueType] = []
  // The frontend recovers the exact scalar types from the original body.
  for i in 0..<dest.base {
    match self.cache.stack[i] {
      Root(_) => return None
      Vector(_) => stack.push(V128)
      _ => stack.push(I64)
    }
  }
  let parent = self.frames[self.frames.length() - 2 - depth]
  guard parent.body[parent.cursor - 1] is Loop(ty, _) else { return None }
  match ty {
    InlineType(ts, _) => stack.append(ts[:])
    TypeIndex(i) =>
      stack.append(self.ctx.module_.validated_func_type_at(i).params[:])
    _ => ()
  }
  guard stack.iter().all(t => t is (I32 | I64 | F32 | F64 | V128)) &&
    self.osr_signature(stack) is Some(signature) else {
    return None
  }
  let label = self.cache.out.label()
  self.slow_paths.push({
    label,
    header,
    snapshot,
    ordinal: dest.ordinal,
    signature,
  })
  dest.osr_label = Some(label)
  Some(label)
}

///|
/// Keep only the header local snapshot and ordinal specific to each cold edge.
/// A zero result means the resolver promoted the ordinary entry with a
/// grace budget, so reload the header's cached locals and resume the loop.
fn Compiler::emit_osr(self : Compiler) -> Unit {
  guard !self.slow_paths.is_empty() else { return }
  let cache = self.cache
  let out = cache.out
  guard self.osr is Some(points) else {
    for exit in self.slow_paths {
      out.bind(exit.label)
      out.debit(self.index, self.budget.unwrap(), None)
      out.jump(exit.header)
    }
    return
  }
  let enter_osr = out.label()
  for exit in self.slow_paths {
    points[(self.index, exit.ordinal)] = exit.signature
    out.bind(exit.label)
    let snap = exit.snapshot
    for pid in 0..<cache.gpr_regs.length() {
      let slot = snap.gpr_slot(pid)
      if slot >= 0 && (snap.gpr_dirty & (1 << pid)) != 0 {
        out.store(cache.gpr_regs[pid], slot * 8)
      }
    }
    for pid in 0..<cache.fpr_regs.length() {
      let slot = snap.fpr_slot(pid)
      if slot >= 0 && (snap.fpr_dirty & (1 << pid)) != 0 {
        out.fp_slot(cache.fpr_regs[pid], slot * 8, true)
      }
    }
    let vmctx_arg = if out.arm { 0 } else { 7 }
    if out.vmctx_reg >= 0 {
      out.mov(vmctx_arg, out.vmctx_reg)
    } else {
      out.load(vmctx_arg, out.sp, 0)
    }
    out.imm(if out.arm { 1 } else { 6 }, self.index.to_int64())
    out.imm(2, exit.ordinal.to_int64())
    out.call(External(ExternalSymbol("nova.bridge")))
    out.test_zero(0, wide=true)
    out.jump(enter_osr, cond=RawNe)
    for pid in 0..<cache.gpr_regs.length() {
      let slot = snap.gpr_slot(pid)
      if slot >= 0 {
        out.load(cache.gpr_regs[pid], out.sp, slot * 8)
      }
    }
    for pid in 0..<cache.fpr_regs.length() {
      let slot = snap.fpr_slot(pid)
      if slot >= 0 {
        out.fp_slot(cache.fpr_regs[pid], slot * 8, false)
      }
    }
    out.jump(exit.header)
  }
  cache.clear_locals()
  out.bind(enter_osr)
  out.emit_callee_saves(false)
  if out.arm {
    out.a.emit_word(@a64.encode_register_branch(0))
  } else {
    out.x.x86_emit_jmp_r64(0)
  }
}

///|
/// Append the frame transfer only when the loop is promoted. Keeping the
/// optimized body at offset zero preserves all its source and trap offsets.
pub fn Context::osr_code(
  self : Context,
  index : Int32,
  sig : @native.Signature,
  body : ArrayView[Byte],
) -> Array[Byte] raise Error {
  let out = Asm::new(self.arm)
  let target = out.label()
  out.bind(target)
  out.code.append(body)
  let (incoming, original) = self.plan(index)
  let cache = CacheState::new(
    out,
    original.params,
    self.module_.codes[index - self.imports].locals,
    incoming.result_area_size > 0,
  )
  let (plan, _) = self.call_layout(sig)
  // The backedge already copied loop arguments to their header homes.
  // The hidden result pointer, if present, sits between locals and operands.
  let homes = cache.locals.map(loc => loc.slot())
  let mut slot = cache.base
  for ty in sig.params[homes.length() - 1:] {
    homes.push(slot)
    slot += if ty is V128 { 2 } else { 1 }
  }
  cache.pass_arguments(plan, sig, plan.stack_size, homes[1:], tail=true)
  out.prepare_tail_frame(incoming.stack_size, plan.stack_size)
  out.jump(target)
  out.resolve()
  out.code
}
