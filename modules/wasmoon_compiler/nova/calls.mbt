///|
/// Reusable per-context compiler scratch buffers. Stacks of instruction views
/// stay function-local so popped frames cannot retain entire decoded bodies.
priv struct CompileScratch {
  // Only stable calls need a relocation. Reuse one target per callee.
  direct_targets : Map[Int32, @obj.RelocationTarget]
  code_buf : EmitBuffer
  source_buf : Array[@obj.CompactSourceSite]
  mut slot_kind_buf : FixedArray[SlotKind]
  mut slot_reg_buf : FixedArray[Int32]
  gpr_pool : RegPool
  saved_gpr_pool : RegPool
  fpr_pool : RegPool
  reconcile_scratch : FixedArray[Int32]
  loop_g_seed : LoopSeedSet
  loop_f_seed : LoopSeedSet
  locals_buf : Array[Location]
  stack_buf : Array[Location]
  homes_buf : Array[Int32]
  slow_paths_buf : Array[OsrExit]
  osr_signatures_buf : Map[Array[@types.ValueType], @types.FuncType?]
}

///|
fn CompileScratch::new(arm : Bool) -> CompileScratch {
  {
    direct_targets: {},
    code_buf: EmitBuffer::new(large=arm),
    source_buf: [],
    slot_kind_buf: FixedArray::make(256, IntSlot),
    slot_reg_buf: FixedArray::make(256, -1),
    gpr_pool: RegPool::gprs(arm, false),
    saved_gpr_pool: RegPool::gprs(arm, true),
    fpr_pool: RegPool::fprs(arm),
    reconcile_scratch: FixedArray::make(12, -1),
    loop_g_seed: LoopSeedSet::new(),
    loop_f_seed: LoopSeedSet::new(),
    locals_buf: Array(capacity=64),
    stack_buf: Array(capacity=32),
    homes_buf: Array(capacity=32),
    slow_paths_buf: [],
    osr_signatures_buf: {},
  }
}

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
  page_size_log2 : Array[Int32]
  memory0_offset : Int32
  memory0_base_offset : Int32
  memories_offset : Int32
  table_sizes_offset : Int32
  globals : Array[@types.ValueType]
  globals_offset : Int32
  inline_globals_offset : Int32
  global_value_stride : Int32
  table64 : Array[Bool]
  tags : Array[Int32]
  symbols : @runtime.RuntimeSymbols
  signature : (@types.FuncType) -> @native.Signature
  canonical : Bool
  priv scratch : CompileScratch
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
  memory0_base_offset~ : Int32 = -1,
  memories_offset~ : Int32,
  table_sizes_offset~ : Int32,
  globals_offset~ : Int32,
  inline_globals_offset~ : Int32 = -1,
  global_value_stride~ : Int32 = 8,
  symbols~ : @runtime.RuntimeSymbols,
  signature~ : (@types.FuncType) -> @native.Signature,
  canonical~ : Bool,
) -> Context {
  let globals = []
  let table64 = []
  let tags = []
  let memory64 = []
  let shared = []
  let page_size_log2 = []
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
        page_size_log2.push(m.page_size_log2)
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
    page_size_log2.push(m.page_size_log2)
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
    page_size_log2,
    memory0_offset,
    memory0_base_offset,
    memories_offset,
    table_sizes_offset,
    globals,
    globals_offset,
    inline_globals_offset,
    global_value_stride,
    table64,
    tags,
    symbols,
    signature,
    canonical,
    scratch: CompileScratch::new(arm),
  }
}

///|
/// Hardware guard-page reservation (`8 GiB + 64 KiB`) backs every non-shared
/// 32-bit `memory 0` with standard 64 KiB Wasm pages (`page_size_log2 == 16`).
#inline
fn Context::use_guard_pages(self : Context, index : Int32) -> Bool {
  index == 0 &&
  !self.memory64.is_empty() &&
  !self.memory64[0] &&
  !self.shared[0] &&
  self.page_size_log2[0] == 16 &&
  self.memory0_base_offset >= 0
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
fn CacheState::enter(
  self : CacheState,
  plan : @abi.InternalCallPlan,
  body : ArrayView[@types.Instruction],
  poll_at_entry~ : Bool = false,
) -> Unit {
  let out = self.out
  // Save hidden result pointer first before x8 can be allocated on AArch64.
  if plan.result_area_register() is Some(r) {
    out.store(r.id, (self.base - 1) * 8)
  }
  // Keep slot 0 populated with VMContext for GC root frames and OSR transfers.
  match plan.arguments[0] {
    CallRegister(r) => out.store(r.id, 0)
    CallStack(offset) => {
      out.load(11, out.fp, 16 + offset)
      out.store(11, 0)
    }
  }
  // On x64, `zero_locals` uses `rep stosq` (`rax, rcx, rdi`) when zeroing > 8
  // words. Stage any incoming `rcx (1)` parameter in `r11 (11)` and zero first.
  let local_end = if plan.result_area_register() is Some(_) {
    self.base - 1
  } else {
    self.base
  }
  let has_extra_locals = self.locals.length() > plan.arguments.length()
  let first_local_slot = if has_extra_locals {
    self.locals[plan.arguments.length()].slot()
  } else {
    local_end
  }
  let mut rcx_in_r11 = false
  let mut zeroed = false
  if has_extra_locals && !out.arm && local_end - first_local_slot > 8 {
    for i in 1..<plan.arguments.length() {
      if plan.arguments[i] is CallRegister(r) && r.class is Int && r.id == 1 {
        out.mov(11, 1)
        rcx_in_r11 = true
        break
      }
    }
    out.zero_locals(first_local_slot, local_end)
    zeroed = true
  }

  let mut incoming_gpr_mask = 0
  let mut incoming_fpr_mask = 0
  for i in 1..<plan.arguments.length() {
    if plan.arguments[i] is CallRegister(r) {
      if r.class is Int {
        let r_id = if rcx_in_r11 && r.id == 1 { 11 } else { r.id }
        incoming_gpr_mask = incoming_gpr_mask | (1 << r_id)
      } else {
        incoming_fpr_mask = incoming_fpr_mask | (1 << r.id)
      }
    }
  }

  // Process all register-passed parameters before `CallStack` parameters so
  // `r11` (holding a staged `rcx` parameter across `rep stosq` on x64) can
  // never be overwritten by an earlier stack-passed FP/SIMD parameter copy.
  for i in 1..<plan.arguments.length() {
    if plan.arguments[i] is CallRegister(r) {
      let slot = self.locals[i].slot()
      let dst = slot * 8
      let kind = self.slot_kind[slot]
      if !poll_at_entry && kind == IntSlot && r.class is Int {
        let src_reg = if rcx_in_r11 && r.id == 1 { 11 } else { r.id }
        incoming_gpr_mask = self.seed_incoming_param(
          GprBank,
          slot,
          src_reg,
          true,
          incoming_gpr_mask,
        )
      } else if !poll_at_entry &&
        (kind == F32Slot || kind == F64Slot) &&
        !(r.class is Int) {
        incoming_fpr_mask = self.seed_incoming_param(
          FprBank,
          slot,
          r.id,
          kind == F64Slot,
          incoming_fpr_mask,
        )
      } else if r.class is Int {
        let src_reg = if rcx_in_r11 && r.id == 1 { 11 } else { r.id }
        incoming_gpr_mask = incoming_gpr_mask & (1 << src_reg).lnot()
        out.store(src_reg, dst)
      } else if kind == V128Slot {
        incoming_fpr_mask = incoming_fpr_mask & (1 << r.id).lnot()
        out.vector_slot(r.id, dst, true)
      } else {
        incoming_fpr_mask = incoming_fpr_mask & (1 << r.id).lnot()
        out.fp_slot(r.id, dst, true)
      }
    }
  }
  if plan.stack_size > 0 {
    for i in 1..<plan.arguments.length() {
      if plan.arguments[i] is CallStack(offset) {
        let slot = self.locals[i].slot()
        let dst = slot * 8
        out.load(11, out.fp, 16 + offset)
        out.store(11, dst)
        if self.slot_kind[slot] == V128Slot {
          out.load(11, out.fp, 24 + offset)
          out.store(11, dst + 8)
        }
      }
    }
  }
  if has_extra_locals && !zeroed {
    let mut initialized = 0
    if local_end - first_local_slot <= 8 && !poll_at_entry {
      // Leading scalar constant assignments cannot read a previous home.
      // Stop at the first other instruction, including control flow.
      for i = 0; i + 1 < body.length(); i = i + 2 {
        guard body[i] is (I32Const(_) | I64Const(_) | F32Const(_) | F64Const(_)) &&
          body[i + 1] is LocalSet(index) else {
          break
        }
        let slot = self.locals[index + 1].slot()
        if slot >= first_local_slot {
          initialized = initialized | (1 << (slot - first_local_slot))
        }
      }
    }
    out.zero_locals(first_local_slot, local_end, initialized~)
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
    self.cache.invoke(None, plan, tail=Some(self.plan.stack_size))
    self.live = false
  } else {
    self.cache.invoke(None, plan)
  }
}

///|
/// Forward scalar arguments in either direction when the register copies
/// allow it. Delay VMContext only when its register still holds an input.
fn CacheState::pass_integer_arguments(
  self : CacheState,
  plan : @abi.InternalCallPlan,
  first : Int32,
) -> Bool {
  let args = plan.arguments
  guard args[0] is CallRegister(ctx) else { return false }
  let mut sources = 0
  let mut destinations = 0
  let mut forward = true
  let mut reverse = true
  for i in 1..<args.length() {
    guard args[i] is CallRegister(r) && r.class is Int else { return false }
    let dst = 1 << r.id
    match self.stack[first + i - 1] {
      Reg(src) => {
        if src == r.id {
          continue
        }
        if (destinations & (1 << src)) != 0 {
          forward = false
        }
        sources = sources | (1 << src)
      }
      Const(_) | Slot(_) => ()
      _ => return false
    }
    if (sources & dst) != 0 {
      reverse = false
    }
    destinations = destinations | dst
  }
  if !forward && !reverse {
    return false
  }
  let delay_ctx = (sources & (1 << ctx.id)) != 0
  if !delay_ctx {
    self.out.load_vmctx_to(ctx.id)
  }
  for j in 1..<args.length() {
    let i = if forward { j } else { args.length() - j }
    guard args[i] is CallRegister(r) else { abort("expected register") }
    match self.stack[first + i - 1] {
      Slot(slot) => self.out.load(r.id, self.out.sp, slot * 8)
      loc => self.read(loc, r.id)
    }
  }
  if delay_ctx {
    self.out.load_vmctx_to(ctx.id)
  }
  true
}

///|
/// For mixed signatures, stack arguments or conflicting copies, spill
/// operands whose sources an earlier ABI destination would overwrite.
fn CacheState::prepare_arguments(
  self : CacheState,
  first : Int32,
  plan : @abi.InternalCallPlan,
) -> Unit {
  let mut int_written = 0
  let mut fp_written = 0
  for i, arg in plan.arguments {
    let slot = first + i - 1
    match arg {
      CallRegister(r) if r.class is Int => {
        if i > 0 {
          match self.stack[slot] {
            Reg(src) if (int_written & (1 << src)) == 0 => ()
            Slot(_) | Const(_) => ()
            _ => self.spill(slot)
          }
        }
        int_written = int_written | (1 << r.id)
      }
      CallRegister(r) => {
        if i > 0 {
          match self.stack[slot] {
            FloatReg(src, _) if (fp_written & (1 << src)) == 0 => ()
            Vector(_) | Slot(_) => ()
            _ => self.spill(slot)
          }
        }
        fp_written = fp_written | (1 << r.id)
      }
      CallStack(_) => if i > 0 { self.spill(slot) }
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
        if i == 0 && out.vmctx_reg.is_some() {
          out.mov(r.id, out.vmctx_reg.id())
        } else if r.class is Int && i > 0 && first is Some(first) {
          match self.stack[first + i - 1] {
            Slot(j) | Root(j) => out.load(r.id, out.sp, total + j * 8)
            loc => self.read(loc, r.id)
          }
        } else if !(r.class is Int) &&
          i > 0 &&
          first is Some(first) &&
          !(sig.params[i - 1] is V128) {
          match self.stack[first + i - 1] {
            FloatReg(src_fpr, _) => out.fp_mov(r.id, src_fpr)
            Slot(j) => out.fp_slot(r.id, total + j * 8, false)
            _ => out.fp_slot(r.id, src, false)
          }
        } else if r.class is Int {
          out.load(r.id, out.sp, src)
        } else if sig.params[i - 1] is V128 {
          if i > 0 &&
            first is Some(first) &&
            self.stack[first + i - 1] is Vector(j) {
            out.vector_slot(r.id, total + j * 8, false)
          } else {
            out.vector_slot(r.id, src, false)
          }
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
  discard~ : Bool = false,
  keep~ : Int32 = 0,
  target_slot~ : SlotHint = no_slot_hint,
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
    self.flush_all_locals(keep_gprs=keep)
    if first > 0 {
      self.sync(count=first, keep_locals=true)
    }
  }
  if roots is Some(_) ||
    total != 0 ||
    tail is Some(_) ||
    !self.pass_integer_arguments(plan, first) {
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
  }
  // Reuse the indirect-call register for a target that can still tier up.
  let direct = if index is Some(i) &&
    out.mutable_callee is Some(is_mutable) &&
    is_mutable(i) {
    let target = if out.arm { 16 } else { 0 }
    let table = if out.targets_reg.is_some() {
      out.targets_reg.id()
    } else {
      let ctx_reg = if out.vmctx_reg.is_some() {
        out.vmctx_reg.id()
      } else if out.arm {
        0
      } else {
        7
      }
      out.load_table(target, ctx_reg, NovaTargets)
      target
    }
    if out.arm {
      out.arm_mem(0xf9400000U, target, table, i)
    } else {
      out.load(target, table, i * 8)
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
    out.call(
      self.direct_targets.get_or_init(i, () => {
        Code(CodeSymbol("wasm.func.\{i}"))
      }),
    )
  } else if out.arm {
    out.a.emit_word(@a64.encode_register_branch(16, link=true))
  } else {
    out.x.x86_emit_call_r64(0)
  }
  if save_r12 {
    out.load(12, out.sp, plan.result_area_size)
  }
  // Void calls and discarded scalars need no result homes.
  if discard || sig.results.is_empty() {
    self.truncate(first)
    out.adjust(area, false)
    if roots is Some(slot) {
      self.leave_roots(slot)
    }
    return
  }
  // A single integer or float result needs no result area. Keep it in a
  // register unless root teardown below will call back into the runtime.
  if roots is None && plan.results is [CallResultRegister(r)] {
    if sig.results is [I32 | I64] {
      self.truncate(first)
      out.mov(self.reserve_result(target_slot~), r.id)
      return
    }
    if sig.results is [F32 | F64] {
      let wide = sig.results[0] is F64
      self.truncate(first)
      out.fp_mov(self.float_result(wide, target_slot~), r.id)
      return
    }
  }
  self.restore_stack_only(first, sig.results[:])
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
  if plan.results is [CallResultRegister(r)] {
    if r.class is Int {
      self.take(r.id)
      self.out.ret(plan.stack_size)
      return
    }
    if !(self.stack[0] is Vector(_)) {
      let val = self.pop()
      match val {
        FloatReg(src_fpr, _) => self.out.fp_mov(r.id, src_fpr)
        Const(bits) => self.load_const_fpr(r.id, bits, true)
        Slot(s) => self.out.fp_slot(r.id, s * 8, false)
        _ => {
          self.read(val, 0)
          self.out.gpr_to_fpr(r.id, 0, true)
        }
      }
      self.out.ret(plan.stack_size)
      return
    }
  }
  // Only the result homes survive a return.
  self.sync(keep_locals=true)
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
    out.load_vmctx_to(regs[0])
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
