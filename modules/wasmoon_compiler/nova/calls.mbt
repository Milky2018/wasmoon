///|
pub struct Context {
  module_ : @types.Module
  signatures : Array[@native.Signature]
  func_types : FixedArray[Int32]
  type_plans : FixedArray[(@abi.InternalCallPlan, @native.Signature)?]
  abi : @abi.InternalAbi
  arm : Bool
  imports : Int32
  poll : @native.ExternalSymbol?
  memory64 : Array[Bool]
  shared : Array[Bool]
  memory0_offset : Int32
  memories_offset : Int32
  table_sizes_offset : Int32
  globals : Array[@types.ValueType]
  globals_offset : Int32
  table64 : Array[Bool]
  tags : Array[Int32]
  symbols : @runtime.RuntimeSymbols
  signature : (@types.FuncType) -> @native.Signature
  canonical : Bool
}

///|
pub fn Context::new(
  module_ : @types.Module,
  signatures : Array[@native.Signature],
  abi : @abi.InternalAbi,
  arm~ : Bool,
  imports~ : Int32,
  poll~ : @native.ExternalSymbol?,
  memory0_offset~ : Int32,
  memories_offset~ : Int32,
  table_sizes_offset~ : Int32,
  globals_offset~ : Int32,
  symbols~ : @runtime.RuntimeSymbols,
  signature~ : (@types.FuncType) -> @native.Signature,
  canonical~ : Bool,
) -> Context {
  let globals = []
  let table64 = []
  let tags = []
  let memory64 = []
  let shared = []
  let func_types = FixedArray::make(imports + module_.funcs.length(), -1)
  let mut func_import_cursor = 0
  for imp in module_.imports {
    match imp.desc {
      Func(t) => {
        if func_import_cursor < func_types.length() {
          func_types[func_import_cursor] = t
        }
        func_import_cursor += 1
      }
      Global(g) => globals.push(g.value_type)
      Tag(t) => tags.push(t)
      Memory(m) => {
        memory64.push(m.is_memory64)
        shared.push(m.is_shared)
      }
      Table(t) => table64.push(t.is_table64)
    }
  }
  for i, t in module_.funcs {
    let idx = imports + i
    if idx < func_types.length() {
      func_types[idx] = t
    }
  }
  for g in module_.globals {
    globals.push(g.type_.value_type)
  }
  for tag in module_.tags {
    tags.push(tag.type_idx)
  }
  for m in module_.memories {
    memory64.push(m.is_memory64)
    shared.push(m.is_shared)
  }
  for t in module_.tables {
    table64.push(t.type_.is_table64)
  }
  {
    module_,
    signatures,
    func_types,
    type_plans: FixedArray::make(module_.types.length(), None),
    abi,
    arm,
    imports,
    poll,
    memory64,
    shared,
    memory0_offset,
    memories_offset,
    table_sizes_offset,
    globals,
    globals_offset,
    table64,
    tags,
    symbols,
    signature,
    canonical,
  }
}

///|
fn Context::plan_for_type(
  self : Context,
  type_idx : Int32,
  sig_hint? : @native.Signature,
) -> (@abi.InternalCallPlan, @native.Signature) raise Error {
  if type_idx >= 0 &&
    type_idx < self.type_plans.length() &&
    self.type_plans[type_idx] is Some(cached) {
    return cached
  }
  let sig = match sig_hint {
    Some(s) => s
    None => (self.signature)(self.module_.validated_func_type_at(type_idx))
  }
  let layout = self.call_layout(sig)
  if type_idx >= 0 && type_idx < self.type_plans.length() {
    self.type_plans[type_idx] = Some(layout)
  }
  layout
}

///|
fn Context::plan(
  self : Context,
  index : Int32,
) -> (@abi.InternalCallPlan, @native.Signature) raise Error {
  if index >= 0 && index < self.func_types.length() {
    let type_idx = self.func_types[index]
    if type_idx >= 0 {
      return self.plan_for_type(type_idx, sig_hint=self.signatures[index])
    }
  }
  self.call_layout(self.signatures[index])
}

///|
fn Context::call_layout(
  self : Context,
  sig : @native.Signature,
) -> (@abi.InternalCallPlan, @native.Signature) raise Error {
  let plan = self.abi.call_plan(Signature([Ptr64, ..sig.params], sig.results))
  guard plan.stack_size + plan.result_area_size <= 32752 else {
    raise CompileError("stack argument area too large")
  }
  (plan, sig)
}

///|
fn CacheState::enter(self : CacheState, plan : @abi.InternalCallPlan) -> Unit {
  let out = self.out
  for i, arg in plan.arguments {
    let dst = self.locals[i].slot() * 8
    let vector = self.locals[i] is Vector(_)
    match arg {
      CallRegister(r) =>
        if r.class is Int {
          out.store(r.id, dst)
        } else if vector {
          out.vector_slot(r.id, dst, true)
        } else {
          out.fp_slot(r.id, dst, true)
        }
      CallStack(offset) => {
        out.load(11, out.fp, 16 + offset)
        out.store(11, dst)
        if vector {
          out.load(11, out.fp, 24 + offset)
          out.store(11, dst + 8)
        }
      }
    }
  }
  if self.locals.length() > plan.arguments.length() {
    out.zero_locals(self.locals[plan.arguments.length()].slot(), self.base)
  }
  if plan.result_area_register() is Some(r) {
    out.store(r.id, (self.base - 1) * 8)
  }
}

///|
fn Compiler::invoke_ref(
  self : Compiler,
  t : Int32,
  table : Int32?,
  tail : Bool,
) -> Unit raise Error {
  if tail {
    self.close_handlers(self.frames.length())
    self.debit()
  }
  let plan = self.ctx.plan_for_type(t)
  match table {
    Some(m) =>
      self.helper(TableCallTarget, [
        Imm(m),
        index_arg(self.ctx.table64[m]),
        Imm(t),
      ])
    None => self.helper(FuncRefCallTarget, [Wide])
  }
  if self.cache.out.arm {
    self.cache.out.mov(16, 0)
  }
  if tail {
    self.cache.invoke(None, plan, tail=Some(self.incoming))
    self.live = false
  } else {
    self.cache.invoke(None, plan)
  }
}

///|
/// Spill values live across the call. Integer arguments can be forwarded
/// unless an earlier ABI destination would overwrite their source (x64).
fn CacheState::prepare_arguments(
  self : CacheState,
  first : Int32,
  plan : @abi.InternalCallPlan,
) -> Unit {
  self.sync(count=first)
  let mut written = 0
  for i, arg in plan.arguments {
    let slot = first + i - 1
    if arg is CallRegister(r) && r.class is Int {
      if i > 0 {
        match self.stack[slot] {
          Reg(src) if (written & (1 << src)) == 0 => ()
          Slot(_) | Const(_) => ()
          _ => self.spill(slot)
        }
      }
      written = written | (1 << r.id)
    } else {
      self.spill(slot)
    }
  }
}

///|
/// Ordinary calls can forward operands starting at first. OSR exits only
/// use saved frame homes because the operand stack has changed by emission.
fn CacheState::pass_arguments(
  self : CacheState,
  plan : @abi.InternalCallPlan,
  sig : @native.Signature,
  total : Int32,
  homes : ArrayView[Int32],
  tail~ : Bool,
  first? : Int32,
) -> Unit {
  let out = self.out
  // Probe large outgoing areas just like the entry frame.
  for left = total; left > 0; left = left - 4096 {
    out.adjust(left.min(4096), true)
    if left >= 4096 {
      out.store(11, 0)
    }
  }
  for i, arg in plan.arguments {
    let src = total + (if i == 0 { 0 } else { 8 * homes[i - 1] })
    match arg {
      CallRegister(r) =>
        if r.class is Int && i > 0 && first is Some(first) {
          match self.stack[first + i - 1] {
            Slot(j) | Root(j) => out.load(r.id, out.sp, total + j * 8)
            loc => self.read(loc, r.id)
          }
        } else if r.class is Int {
          out.load(r.id, out.sp, src)
        } else if sig.params[i - 1] is V128 {
          out.vector_slot(r.id, src, false)
        } else {
          out.fp_slot(r.id, src, false)
        }
      CallStack(offset) => {
        out.load(11, out.sp, src)
        out.store(11, offset)
        if sig.params[i - 1] is V128 {
          out.load(11, out.sp, src + 8)
          out.store(11, offset + 8)
        }
      }
    }
  }
  if plan.result_area_register() is Some(r) {
    if tail {
      out.load(r.id, out.sp, total + (self.base - 1) * 8)
    } else if out.arm {
      out.a.emit_word(
        0x910003e8U | ((plan.stack_size % 4096).reinterpret_as_uint() << 10),
      )
      if plan.stack_size >= 4096 {
        out.a.emit_word(
          0x91400108U | ((plan.stack_size / 4096).reinterpret_as_uint() << 10),
        )
      }
    } else {
      out.store(r.id, plan.stack_size + plan.result_area_size)
      out.x.x86_emit_lea_disp(R64, r.id, 4, plan.stack_size)
    }
  }
}

///|
/// The end slot is exclusive. The last byte must fit a signed displacement
/// after shifting SP for the outgoing call.
fn check_call_offset(end : Int32, shift : Int32) -> Unit raise CompileError {
  guard end.to_int64() * 8L + shift.to_int64() <= @types.I32_MAX.to_int64() + 1L else {
    raise CompileError("outgoing frame too large")
  }
}

///|
fn CacheState::invoke(
  self : CacheState,
  index : Int32?,
  layout : (@abi.InternalCallPlan, @native.Signature),
  tail~ : Int32? = None,
) -> Unit raise CompileError {
  let out = self.out
  let (plan, sig) = layout
  out.invalidate_memory_cache()
  let first = self.stack.length() + 1 - plan.arguments.length()
  // A nested call's hidden result pointer overwrites callee-saved R12 on
  // x64. Keep its original value above the results, preserving alignment.
  let save_r12 = !out.arm && tail is None && plan.result_area_size > 0
  let area = if tail is Some(_) {
    0
  } else {
    plan.result_area_size + (if save_r12 { 16 } else { 0 })
  }
  let total = plan.stack_size + area
  check_call_offset(self.next(), total)
  let roots = if tail is None {
    let mut result_end = self.homes[first]
    for ty in sig.results {
      result_end += if ty is V128 { 2 } else { 1 }
    }
    // The callee pops its stack arguments before results are copied back.
    check_call_offset(result_end, area)
    self.enter_roots(result_end, indirect=index is None)
  } else {
    None
  }
  if roots is None {
    self.prepare_arguments(first, plan)
  }
  self.pass_arguments(
    plan,
    sig,
    total,
    self.homes[first:],
    tail=tail is Some(_),
    first~,
  )
  // Reuse the indirect-call register for a target that can still tier up.
  let direct = if index is Some(i) &&
    out.mutable_callee is Some(is_mutable) &&
    is_mutable(i) {
    let target = if out.arm { 16 } else { 0 }
    out.load_table(target, if out.arm { 0 } else { 7 }, NovaTargets)
    if out.arm && i >= 4096 {
      out.imm(11, i.to_int64() * 8L)
      out.binary(Add, true, dst=target, src=11)
      out.load(target, target, 0)
    } else {
      out.load(target, target, i * 8)
    }
    None
  } else {
    index
  }
  if tail is Some(incoming) {
    out.tail_call(direct, incoming, plan.stack_size)
    return
  }
  if direct is Some(i) {
    out.call(Code(CodeSymbol("wasm.func.\{i}")))
  } else if out.arm {
    out.a.emit_word(@a64.encode_register_branch(16, link=true))
  } else {
    out.x.x86_emit_call_r64(0)
  }
  if save_r12 {
    out.load(12, out.sp, plan.result_area_size)
  }
  // A single integer needs no result area. Keep it out of the frame
  // unless the root teardown below will call back into the runtime.
  if roots is None &&
    sig.results is [I32 | I64] &&
    plan.results is [CallResultRegister(r)] {
    self.truncate(first)
    out.mov(self.reserve_result(), r.id)
    return
  }
  self.restore(first, sig.results)
  for i, res in plan.results {
    let dest = area + self.homes[first + i] * 8
    if res is CallResultRegister(r) {
      if r.class is Int {
        out.store(r.id, dest)
      } else if sig.results[i] is V128 {
        out.vector_slot(r.id, dest, true)
      } else {
        out.fp_slot(r.id, dest, true)
      }
    } else if res is CallResultArea(offset, _) {
      out.load(11, out.sp, offset)
      out.store(11, dest)
      if sig.results[i] is V128 {
        out.load(11, out.sp, offset + 8)
        out.store(11, dest + 8)
      }
    }
  }
  out.adjust(area, false)
  if roots is Some(slot) {
    self.leave_roots(slot)
  }
}

///|
fn CacheState::leave(self : CacheState, plan : @abi.InternalCallPlan) -> Unit {
  if plan.results is [CallResultRegister(r)] && r.class is Int {
    self.take(r.id)
    self.out.ret(plan.stack_size)
    return
  }
  self.sync()
  if plan.result_area_size > 0 {
    self.out.load(11, self.out.sp, (self.base - 1) * 8)
    for i, res in plan.results {
      if res is CallResultArea(offset, _) {
        for word in 0..<(self.homes[i + 1] - self.homes[i]) {
          self.out.load(0, self.out.sp, (self.homes[i] + word) * 8)
          if self.out.arm {
            self.out.arm_mem(0xf9000000U, 0, 11, offset / 8 + word)
          } else {
            self.out.x.x86_emit_mov_m64_r64(11, offset + word * 8, 0)
          }
        }
      }
    }
  }
  for i, res in plan.results {
    if res is CallResultRegister(r) {
      let src = self.homes[i] * 8
      if r.class is Int {
        self.out.load(r.id, self.out.sp, src)
      } else if self.stack[i] is Vector(_) {
        self.out.vector_slot(r.id, src, false)
      } else {
        self.out.fp_slot(r.id, src, false)
      }
    }
  }
  self.out.ret(plan.stack_size)
}

///|
priv enum HelperArg {
  Word
  Wide
  Imm(Int32)
  Address(Int32)
  At(Int32)
}

///|
fn Compiler::helper(
  self : Compiler,
  helper : @runtime.WasmRuntimeHelper,
  args : Array[HelperArg],
  context~ : Bool = true,
  allocates~ : Bool = false,
  scratch_end~ : Int32 = 0,
) -> Unit {
  let cache = self.cache
  let frame = if allocates { cache.enter_roots(scratch_end) } else { None }
  if frame is None {
    cache.sync()
  }
  cache.runtime_call(self.ctx.symbols.symbol_name(helper), args, context~)
  if frame is Some(slot) {
    cache.out.store(0, slot * 8 + 32)
    cache.leave_roots(slot)
    cache.out.load(0, cache.out.sp, slot * 8 + 32)
  }
}

///|
/// Assign guest ABI registers in reverse operand order. The seventh
/// argument of array.init_data/elem is passed on the stack on x64.
fn CacheState::runtime_call(
  self : CacheState,
  symbol : String,
  args : Array[HelperArg],
  context~ : Bool = true,
) -> Unit {
  let out = self.out
  let regs = if out.arm {
    [0, 1, 2, 3, 4, 5, 6]
  } else {
    [7, 6, 2, 1, 8, 9, 11]
  }
  let start = if context { 1 } else { 0 }
  let extra = !out.arm && args.length() + start > 6
  for i = args.length() - 1; i >= 0; i = i - 1 {
    let dst = regs[i + start]
    match args[i] {
      Imm(n) => out.imm(dst, n.to_int64())
      Address(slot) => out.stack_address(dst, slot * 8)
      At(slot) => out.load(dst, out.sp, slot * 8)
      Word => {
        self.take(dst)
        out.mov(dst, dst, wide=false)
      }
      Wide => self.take(dst)
    }
  }
  if context {
    out.load(regs[0], out.sp, 0)
  }
  if extra {
    out.adjust(16, true)
    out.store(11, 0)
  }
  out.call(External(ExternalSymbol(symbol)))
  if extra {
    out.adjust(16, false)
  }
}

///|
fn Asm::fp_slot(self : Asm, reg : Int32, offset : Int32, store : Bool) -> Unit {
  if self.arm {
    self.arm_mem(
      if store {
        0xfd000000U
      } else {
        0xfd400000U
      },
      reg,
      31,
      offset / 8,
    )
  } else if store {
    self.x.x86_emit_movsd_m64_xmm(4, offset, reg)
  } else {
    self.x.x86_emit_movsd_xmm_m64(reg, 4, offset)
  }
}
