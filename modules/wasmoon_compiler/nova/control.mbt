///|
let arm_saved_none : ReadOnlyArray[Int32] = []

///|
let arm_saved_19 : ReadOnlyArray[Int32] = [19]

///|
let arm_saved_20 : ReadOnlyArray[Int32] = [20]

///|
let arm_saved_19_20 : ReadOnlyArray[Int32] = [19, 20]

///|
let arm_saved_loop : ReadOnlyArray[Int32] = [19, 22, 23, 24]

///|
let arm_saved_loop_mem : ReadOnlyArray[Int32] = [19, 20, 22, 23, 24]

///|
let arm_saved_loop_targets : ReadOnlyArray[Int32] = [19, 22, 23, 24, 25]

///|
let arm_saved_loop_mem_targets : ReadOnlyArray[Int32] = [19, 20, 22, 23, 24, 25]

///|
let x64_saved_none : ReadOnlyArray[Int32] = []

///|
let x64_saved_3 : ReadOnlyArray[Int32] = [3]

///|
let x64_saved_13 : ReadOnlyArray[Int32] = [13]

///|
let x64_saved_3_13 : ReadOnlyArray[Int32] = [3, 13]

///|
let x64_saved_14_15 : ReadOnlyArray[Int32] = [14, 15]

///|
let x64_saved_3_14_15 : ReadOnlyArray[Int32] = [3, 14, 15]

///|
let x64_saved_13_14_15 : ReadOnlyArray[Int32] = [13, 14, 15]

///|
let x64_saved_3_13_14_15 : ReadOnlyArray[Int32] = [3, 13, 14, 15]

///|
let arity_empty : ReadOnlyArray[@native.ValueType] = []

///|
let arity_single_i64 : ReadOnlyArray[@native.ValueType] = [I64]

///|
let arity_single_v128 : ReadOnlyArray[@native.ValueType] = [V128]

///|
let arity_single_ref : ReadOnlyArray[@native.ValueType] = [GcRef64]

///|
priv struct ScanFrame[T] {
  ops : ArrayView[@types.Instruction]
  mut cursor : Int32
  state : T
}

///|
fn[T] ScanFrame::child(
  self : ScanFrame[T],
  flat : @parser.FlatBody?,
  inner : ReadOnlyArray[@types.Instruction],
) -> ArrayView[@types.Instruction] {
  guard flat is Some(b) else { return inner[:] }
  let start = self.ops.start_offset() + self.cursor
  let (_, end) = b.bounds(start - 1)
  self.cursor += end - start
  b.instructions()[start:end]
}

///|
fn[T] ScanFrame::arms(
  self : ScanFrame[T],
  flat : @parser.FlatBody?,
  yes : ReadOnlyArray[@types.Instruction],
  no : ReadOnlyArray[@types.Instruction],
) -> (ArrayView[@types.Instruction], ArrayView[@types.Instruction]) {
  guard flat is Some(b) else { return (yes[:], no[:]) }
  let start = self.ops.start_offset() + self.cursor
  let (split, end) = b.bounds(start - 1)
  self.cursor += end - start
  let ops = b.instructions()
  (ops[start:split], ops[split:end])
}

///|
priv struct Control {
  mut body : ArrayView[@types.Instruction]
  mut cursor : Int32
  mut alternative : (Int32, ArrayView[@types.Instruction])?
  base : Int32
  params : ReadOnlyArray[@native.ValueType]
  results : ReadOnlyArray[@native.ValueType]
  header : (Int32, Int32, LocalCacheSnapshot)?
  entry_snap : LocalCacheSnapshot?
  mut join_snap : LocalCacheSnapshot?
  use_join_snap : Bool
  ordinal : Int32
  mut osr_label : Int32?
  handler : Int32?
  end_label : Int32
  mut incoming : Bool
}

///|
priv struct Compiler {
  ctx : Context
  flat : @parser.FlatBody?
  locals : ReadOnlyArray[@types.ValueType]
  cache : CacheState
  frames : Array[Control]
  preseed_stack : Array[ScanFrame[Bool]]
  index : Int32
  budget : Int32?
  plan : @abi.InternalCallPlan
  unread_locals : Int32
  mut osr : Map[(Int32, Int32), @types.FuncType]?
  slow_paths : Array[OsrExit]
  osr_signatures : Map[Array[@types.ValueType], @types.FuncType?]
  mut condition : @x64.RawCondition?
  mut handlers : Int32
  mut live : Bool
  mut ordinal : Int32
  mut conditional_paths : Int32
  loop_g_seed : LoopSeedSet
  loop_f_seed : LoopSeedSet
}

///|
/// Refresh loop-register affinity from the innermost active loop header so
/// `alloc_pool` and `write_local` keep loop variables in place.
fn Compiler::refresh_loop_affinity(self : Compiler) -> Unit {
  self.cache.clear_loop_affinity()
  for i = self.frames.length() - 1; i >= 0; i = i - 1 {
    if self.frames[i].header is Some((_, _, snap)) {
      self.cache.apply_loop_affinity(snap)
      return
    }
  }
}

///|
/// Scan up to 64 instructions through leading blocks and conditionals to
/// pre-load hot loop locals before binding the loop header.
fn Compiler::preseed_loop_locals(
  self : Compiler,
  body : ArrayView[@types.Instruction],
) -> Unit {
  let cache = self.cache
  let g_seed = self.loop_g_seed
  let f_seed = self.loop_f_seed
  g_seed.reset()
  f_seed.reset()
  let mut budget = 64
  let mut top_call_seen = false
  let work = self.preseed_stack
  work.clear()
  work.push({ ops: body, cursor: 0, state: true, })

  while !work.is_empty() && budget > 0 {
    let frame = work[work.length() - 1]
    if frame.cursor >= frame.ops.length() {
      ignore(work.pop())
      continue
    }
    let op = frame.ops[frame.cursor]
    frame.cursor += 1
    let at_top = frame.state
    budget -= 1
    match op {
      LocalGet(i) | LocalSet(i) | LocalTee(i) => {
        let is_write = !(op is LocalGet(_))
        let allow_new = !top_call_seen
        let slot = cache.locals[i + 1].slot()
        if slot <= MAX_CACHEABLE_SLOT {
          match cache.slot_kind[slot] {
            IntSlot => g_seed.record(slot, is_write~, allow_new~)
            F32Slot | F64Slot => f_seed.record(slot, is_write~, allow_new~)
            _ => ()
          }
        }
      }
      Block(_, inner) | Loop(_, inner) => {
        let ops = frame.child(self.flat, inner)
        work.push({ ops, cursor: 0, state: at_top, })
      }
      If(_, yes, no) => {
        let (yes, no) = frame.arms(self.flat, yes, no)
        if !no.is_empty() {
          work.push({ ops: no, cursor: 0, state: false, })
        }
        work.push({ ops: yes, cursor: 0, state: false, })
      }
      Call(_)
      | ReturnCall(_)
      | CallIndirect(_, _)
      | ReturnCallIndirect(_, _)
      | CallRef(_)
      | ReturnCallRef(_) => if at_top { top_call_seen = true }
      TryTable(_, _, inner) => {
        frame.child(self.flat, inner) |> ignore
        if at_top {
          top_call_seen = true
        }
      }
      _ => ()
    }
  }
  cache.preseed_loop_pool(GprBank, g_seed)
  cache.preseed_loop_pool(FprBank, f_seed)
}

///|
fn Compiler::enter(
  self : Compiler,
  body : ArrayView[@types.Instruction],
  params : ReadOnlyArray[@native.ValueType],
  results : ReadOnlyArray[@native.ValueType],
  handler? : Int32,
  loop_~ : Bool = false,
  else_? : ArrayView[@types.Instruction],
  root_frame~ : Bool = false,
) -> Unit {
  let (body, else_) = if !root_frame && self.flat is Some(flat) {
    // The parent resumes after both arms. Keep lookahead within each arm.
    let (split, end) = flat.bounds(self.ordinal - 1)
    let parent = self.frames[self.frames.length() - 1]
    parent.cursor = end - parent.body.start_offset()
    let ops = flat.instructions()
    (
      ops[self.ordinal:split],
      if else_ is Some(_) {
        Some(ops[split:end])
      } else {
        None
      },
    )
  } else {
    (body, else_)
  }
  let cache = self.cache
  let out = cache.out
  let skip = if else_ is Some(_) { self.false_condition() } else { RawEq }
  let use_join_snap = self.handlers == 0 && handler is None
  let preserve_locals = use_join_snap &&
    !root_frame &&
    (!loop_ || self.ctx.poll is None)
  if loop_ || else_ is Some(_) {
    cache.sync(keep_locals=preserve_locals)
  }
  let end_label = out.label()
  let mut incoming = false
  let mut entry_snap : LocalCacheSnapshot? = None
  let mut join_snap : LocalCacheSnapshot? = if root_frame {
    Some(empty_locals_snapshot())
  } else {
    None
  }
  let alternative = match else_ {
    Some(no) =>
      if no.is_empty() {
        if preserve_locals {
          join_snap = Some(cache.snapshot_locals())
        }
        out.jump(end_label, cond=skip)
        incoming = true
        None
      } else {
        if preserve_locals {
          entry_snap = Some(cache.snapshot_locals())
        }
        let label = out.label()
        out.jump(label, cond=skip)
        Some((label, no))
      }
    None => None
  }
  let header = if loop_ {
    if self.ctx.poll is None && self.handlers == 0 {
      self.preseed_loop_locals(body)
    }
    let snap = cache.snapshot_locals()
    let label = out.label()
    out.bind(label)
    let start = out.pc()
    if self.ctx.poll is Some(poll) {
      cache.poll(poll)
    }
    Some((label, start, snap))
  } else {
    None
  }
  if handler is Some(_) {
    self.handlers += 1
  }
  self.frames.push({
    body,
    cursor: 0,
    alternative,
    base: cache.stack.length() - params.length(),
    params,
    results,
    header,
    entry_snap,
    join_snap,
    use_join_snap,
    ordinal: self.ordinal,
    osr_label: None,
    handler,
    end_label,
    incoming,
  })
  if loop_ {
    self.refresh_loop_affinity()
  }
}

///|
fn Compiler::reconcile_to_join(self : Compiler, f : Control) -> Unit {
  if !f.use_join_snap {
    self.cache.sync()
    return
  }
  match f.join_snap {
    Some(snap) => self.cache.reconcile_locals_to(snap)
    None => f.join_snap = Some(self.cache.snapshot_locals())
  }
}

///|
fn Compiler::end_block(self : Compiler, f : Control) -> Unit {
  let cache = self.cache
  let was_loop = f.header is Some(_)
  if f.handler is Some(id) {
    self.handlers -= 1
    if self.live {
      cache.sync()
    }
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      cache.restore(f.base, f.results[:])
      self.helper(ExceptionTryEnd, [Imm(id)])
    }
    ignore(self.frames.pop())
    if was_loop {
      self.refresh_loop_affinity()
    }
    return
  }
  if f.alternative is None && !f.incoming {
    cache.out.bind_preserving_cache(f.end_label)
    ignore(self.frames.pop())
    if was_loop {
      self.refresh_loop_affinity()
    }
    return
  }
  if f.alternative is Some((label, no)) {
    if self.live {
      if f.use_join_snap {
        cache.sync(keep_locals=true)
        self.reconcile_to_join(f)
      } else {
        cache.sync()
      }
      cache.out.jump(f.end_label)
      f.incoming = true
    }
    cache.out.bind(label)
    f.alternative = None
    f.body = no
    f.cursor = 0
    self.live = true
    if f.entry_snap is Some(snap) {
      cache.restore_stack_only(f.base, f.params[:])
      cache.restore_locals_snapshot(snap)
    } else {
      cache.restore(f.base, f.params[:])
    }
  } else {
    if self.live {
      if f.use_join_snap {
        cache.sync(keep_locals=true)
        self.reconcile_to_join(f)
      } else {
        cache.sync()
      }
    }
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      if f.use_join_snap && f.join_snap is Some(snap) {
        cache.restore_stack_only(f.base, f.results[:])
        cache.restore_locals_snapshot(snap)
      } else {
        cache.restore(f.base, f.results[:])
      }
    }
    self.frames.pop() |> ignore
    if was_loop {
      self.refresh_loop_affinity()
    }
  }
}

///|
fn Compiler::sync_branch(self : Compiler, depth : Int32) -> Unit {
  let dest = self.frames[self.frames.length() - 1 - depth]
  let keep = self.handlers == 0 &&
    (dest.use_join_snap || dest.header is Some(_))
  self.cache.sync(keep_locals=keep)
}

///|
fn Compiler::branch(self : Compiler, depth : Int32) -> Unit raise Error {
  self.close_handlers(depth)
  let dest = self.frames[self.frames.length() - 1 - depth]
  match dest.header {
    Some((loop_, start, snap)) => {
      self.cache.reconcile_locals_to(snap)
      self.cache.transfer(dest.base, dest.params.length())
      self.debit(
        loop_header=start,
        osr=self.osr_label(depth, dest, loop_, snap),
      )
      self.cache.out.jump(loop_)
    }
    None => {
      if dest.use_join_snap {
        self.reconcile_to_join(dest)
      }
      self.cache.transfer(dest.base, dest.results.length())
      dest.incoming = true
      self.cache.out.jump(dest.end_label)
    }
  }
}

///|
fn value_kind(ty : @types.ValueType) -> @native.ValueType {
  match ty {
    I32 | I64 | F32 | F64 => I64
    V128 => V128
    _ => GcRef64
  }
}

///|
fn single_arity(ty : @types.ValueType) -> ReadOnlyArray[@native.ValueType] {
  match ty {
    I32 | I64 | F32 | F64 => arity_single_i64
    V128 => arity_single_v128
    _ => arity_single_ref
  }
}

///|
fn Context::arity(
  self : Context,
  ty : @types.BlockType,
) -> (ReadOnlyArray[@native.ValueType], ReadOnlyArray[@native.ValueType]) {
  match ty {
    Empty => (arity_empty, arity_empty)
    Value(t) => (arity_empty, single_arity(t))
    MultiValue(ts) =>
      (arity_empty, ReadOnlyArray::from_array(ts[:].map(value_kind)))
    InlineType(p, r) =>
      (
        ReadOnlyArray::from_array(p[:].map(value_kind)),
        ReadOnlyArray::from_array(r[:].map(value_kind)),
      )
    TypeIndex(i) => {
      let ft = self.module_.validated_func_type_at(i)
      (
        ReadOnlyArray::from_array(ft.params[:].map(value_kind)),
        ReadOnlyArray::from_array(ft.results[:].map(value_kind)),
      )
    }
  }
}

///|
#valtype
priv enum PinEffect {
  PinNone
  PinVmctx
  PinMem0
}

///|
#inline
fn classify_pin_leaf(
  op : @types.Instruction,
  can_guard_mem0 : Bool,
) -> PinEffect {
  match op {
    I32Load(m, _, _)
    | I64Load(m, _, _)
    | F32Load(m, _, _)
    | F64Load(m, _, _)
    | I32Load8S(m, _, _)
    | I32Load8U(m, _, _)
    | I32Load16S(m, _, _)
    | I32Load16U(m, _, _)
    | I64Load8S(m, _, _)
    | I64Load8U(m, _, _)
    | I64Load16S(m, _, _)
    | I64Load16U(m, _, _)
    | I64Load32S(m, _, _)
    | I64Load32U(m, _, _)
    | I32Store(m, _, _)
    | I64Store(m, _, _)
    | F32Store(m, _, _)
    | F64Store(m, _, _)
    | I32Store8(m, _, _)
    | I32Store16(m, _, _)
    | I64Store8(m, _, _)
    | I64Store16(m, _, _)
    | I64Store32(m, _, _)
    | V128Load(m, _, _)
    | V128Load8x8S(m, _, _)
    | V128Load8x8U(m, _, _)
    | V128Load16x4S(m, _, _)
    | V128Load16x4U(m, _, _)
    | V128Load32x2S(m, _, _)
    | V128Load32x2U(m, _, _)
    | V128Load8Splat(m, _, _)
    | V128Load16Splat(m, _, _)
    | V128Load32Splat(m, _, _)
    | V128Load64Splat(m, _, _)
    | V128Load32Zero(m, _, _)
    | V128Load64Zero(m, _, _)
    | V128Store(m, _, _)
    | V128Load8Lane(m, _, _, _)
    | V128Load16Lane(m, _, _, _)
    | V128Load32Lane(m, _, _, _)
    | V128Load64Lane(m, _, _, _)
    | V128Store8Lane(m, _, _, _)
    | V128Store16Lane(m, _, _, _)
    | V128Store32Lane(m, _, _, _)
    | V128Store64Lane(m, _, _, _) =>
      if m == 0 && can_guard_mem0 {
        PinMem0
      } else {
        PinVmctx
      }
    Atomic(_, _, _, _)
    | Call(_)
    | ReturnCall(_)
    | CallIndirect(_, _)
    | ReturnCallIndirect(_, _)
    | CallRef(_)
    | ReturnCallRef(_)
    | GlobalGet(_)
    | GlobalSet(_)
    | MemoryGrow(_)
    | MemorySize(_)
    | MemoryCopy(_, _)
    | MemoryFill(_)
    | MemoryInit(_, _)
    | DataDrop(_)
    | TableGet(_)
    | TableSet(_)
    | TableSize(_)
    | TableGrow(_)
    | TableCopy(_, _)
    | TableFill(_)
    | TableInit(_)
    | ElemDrop(_)
    | RefFunc(_)
    | RefTest(_)
    | RefTestNull(_)
    | RefCast(_)
    | RefCastNull(_)
    | BrOnCast(_, _, _)
    | BrOnCastFail(_, _, _)
    | StructNew(_)
    | StructNewDefault(_)
    | ArrayNew(_)
    | ArrayNewDefault(_)
    | ArrayNewFixed(_, _)
    | ArrayNewData(_, _)
    | ArrayNewElem(_)
    | ArrayInitData(_, _)
    | ArrayInitElem(_)
    | Throw(_)
    | ThrowRef => PinVmctx
    _ => PinNone
  }
}

///|
fn Context::scan_pins(
  self : Context,
  body : ArrayView[@types.Instruction],
  flat : @parser.FlatBody?,
  has_budget : Bool,
  has_poll : Bool,
  total_locals : Int32,
) -> (Bool, Bool, Bool, Int32) {
  let can_guard_mem0 = self.use_guard_pages(0)
  let need_x64_loop_check = !self.arm && total_locals >= 4
  let mut vmctx_score = (if has_budget { 1 } else { 0 }) +
    (if has_poll { 1 } else { 0 })
  let mut mem0_score = 0
  let mut has_loop = false
  let mut loop_call = false
  let mut visited = 0
  // Reuse this walk to prove which of the first 32 locals are never read.
  // An OSR transfer can consume locals independently of local.get.
  let mut unread = if has_budget || total_locals == 0 { 0 } else { -1 }
  let stack : Array[ScanFrame[Int32]] = Array(capacity=8)
  stack.push({ ops: body, cursor: 0, state: 1, })

  while !stack.is_empty() {
    if vmctx_score >= 2 &&
      (!can_guard_mem0 || mem0_score >= 2) &&
      (!need_x64_loop_check || has_loop || visited >= 20) &&
      (unread == 0 || visited >= 64) {
      unread = 0
      break
    }
    let frame = stack[stack.length() - 1]
    if frame.cursor >= frame.ops.length() {
      ignore(stack.pop())
      continue
    }
    let op = frame.ops[frame.cursor]
    frame.cursor += 1
    let weight = frame.state
    visited += 1
    match op {
      LocalGet(i) => if i < 32 { unread = unread & (1 << i).lnot() }
      Call(_) if weight == 4 => {
        vmctx_score += weight
        loop_call = true
      }
      Loop(_, inner) => {
        has_loop = true
        if has_budget || has_poll {
          vmctx_score += 4
        }
        stack.push({ ops: frame.child(flat, inner), cursor: 0, state: 4, })
      }
      Block(_, inner) =>
        stack.push({ ops: frame.child(flat, inner), cursor: 0, state: weight, })
      TryTable(_, _, inner) => {
        vmctx_score += weight
        stack.push({ ops: frame.child(flat, inner), cursor: 0, state: weight, })
      }
      If(_, yes, no) => {
        let (yes, no) = frame.arms(flat, yes, no)
        if !no.is_empty() {
          stack.push({ ops: no, cursor: 0, state: weight, })
        }
        stack.push({ ops: yes, cursor: 0, state: weight, })
      }
      _ =>
        match classify_pin_leaf(op, can_guard_mem0) {
          PinVmctx => vmctx_score += weight
          PinMem0 => mem0_score += weight
          PinNone => ()
        }
    }
  }
  let pin_mem0 = can_guard_mem0 && mem0_score >= 2
  let pin_vmctx = vmctx_score >= 2 || (self.arm && pin_mem0 && vmctx_score >= 1)
  let saved_gprs = if self.arm {
    loop_call && total_locals > 0 && !has_poll
  } else {
    need_x64_loop_check && (has_loop || visited >= 20)
  }
  (pin_vmctx, pin_mem0, saved_gprs, unread)
}

///|
pub fn Context::compile_function(
  self : Context,
  index : Int32,
  budget~ : Int32? = None,
  mutable_callee~ : ((Int32) -> Bool)? = None,
  sources~ : Array[@types.InstructionSource] = [],
  flat~ : @parser.FlatBody? = None,
  osr~ : Map[(Int32, Int32), @types.FuncType]? = None,
) -> (@obj.UnlinkedCodeObject, Int32) raise Error {
  self.compile_body(index, budget~, mutable_callee~, sources~, flat~, osr~).0
}

///|
/// Count live conditional paths during emission, before lazy bodies are discarded.
pub fn Context::compile_body(
  self : Context,
  index : Int32,
  budget~ : Int32?,
  mutable_callee~ : ((Int32) -> Bool)?,
  sources~ : Array[@types.InstructionSource],
  flat~ : @parser.FlatBody? = None,
  osr~ : Map[(Int32, Int32), @types.FuncType]?,
) -> ((@obj.UnlinkedCodeObject, Int32), Int32) raise Error {
  guard index >= self.imports && index < self.signatures.length() else {
    raise CompileError("expected a defined function")
  }
  let (locals, body) = if flat is Some(b) {
    (b.locals, b.instructions())
  } else {
    let code = self.module_.codes[index - self.imports]
    (code.locals, code.body[:])
  }
  let (plan, sig) = self.plan(index)
  let (pin_vmctx, pin_mem0, saved_gprs, unread_locals) = self.scan_pins(
    body,
    flat,
    budget is Some(_),
    self.poll is Some(_),
    sig.params.length() + locals.length(),
  )
  let vmctx_reg = phys_reg_if(pin_vmctx, if self.arm { 19 } else { 3 })
  let mem0_reg = phys_reg_if(pin_mem0, if self.arm { 20 } else { 13 })
  let pin_targets = self.arm && saved_gprs && mutable_callee is Some(_)
  let saved_regs : ReadOnlyArray[Int32] = if self.arm && saved_gprs {
    match (pin_mem0, pin_targets) {
      (true, true) => arm_saved_loop_mem_targets
      (true, false) => arm_saved_loop_mem
      (false, true) => arm_saved_loop_targets
      (false, false) => arm_saved_loop
    }
  } else if self.arm {
    match (pin_vmctx, pin_mem0) {
      (true, true) => arm_saved_19_20
      (true, false) => arm_saved_19
      (false, true) => arm_saved_20
      (false, false) => arm_saved_none
    }
  } else {
    match (pin_vmctx, pin_mem0, saved_gprs) {
      (true, true, true) => x64_saved_3_13_14_15
      (true, true, false) => x64_saved_3_13
      (true, false, true) => x64_saved_3_14_15
      (true, false, false) => x64_saved_3
      (false, true, true) => x64_saved_13_14_15
      (false, true, false) => x64_saved_13
      (false, false, true) => x64_saved_14_15
      (false, false, false) => x64_saved_none
    }
  }
  let scratch = self.scratch
  // finish copies the body and source sites into the returned code object.
  scratch.code_buf.clear()
  scratch.source_buf.clear()
  let out = Asm::new(
    self.arm,
    code=scratch.code_buf,
    sources=scratch.source_buf,
    mutable_callee~,
    symbol="wasm.func.\{index}",
    vmctx_reg~,
    targets_reg=phys_reg_if(pin_targets, 25),
    mem0_reg~,
    mem0_base_offset=self.memory0_base_offset,
    saved_regs~,
  )
  let cache = CacheState::new(
    out,
    sig.params,
    locals,
    plan.result_area_size > 0,
    saved_gprs~,
    scratch~,
  )
  cache.enter(plan, body, poll_at_entry=self.poll is Some(_))
  if self.poll is Some(poll) {
    cache.poll(poll)
  }
  scratch.slow_paths_buf.clear()
  if !scratch.osr_signatures_buf.is_empty() {
    scratch.osr_signatures_buf.clear()
  }
  let c : Compiler = {
    ctx: self,
    flat,
    locals,
    cache,
    frames: Array(capacity=16),
    preseed_stack: [],
    condition: None,
    handlers: 0,
    live: true,
    ordinal: 0,
    conditional_paths: 0,
    index,
    budget,
    plan,
    unread_locals,
    osr: if budget is Some(_) && !cache.has_root_local {
      osr
    } else {
      None
    },
    slow_paths: scratch.slow_paths_buf,
    osr_signatures: scratch.osr_signatures_buf,
    loop_g_seed: scratch.loop_g_seed,
    loop_f_seed: scratch.loop_f_seed,
  }
  c.enter(
    body,
    arity_empty,
    ReadOnlyArray::from_array(sig.results[:]),
    root_frame=true,
  )
  while !c.frames.is_empty() {
    let frame = c.frames[c.frames.length() - 1]
    if frame.cursor == frame.body.length() {
      c.end_block(frame)
      continue
    }
    // Stay on this arm until a structured instruction opens a child frame.
    // Some instructions also advance the cursor over a fused operation.
    let depth = c.frames.length()
    let ops = frame.body
    while frame.cursor < ops.length() && c.frames.length() == depth {
      let op = ops[frame.cursor]
      frame.cursor += 1
      c.ordinal += 1
      if !c.live {
        c.skip_dead(op)
        continue
      }
      out.ordinal = c.ordinal
      out.byte_offset = if flat is Some(b) {
        b.byte_offset(c.ordinal - 1)
      } else if c.ordinal <= sources.length() {
        let offset = sources[c.ordinal - 1].byte_offset
        guard offset >= 0 else {
          raise CompileError("invalid instruction source offset")
        }
        offset
      } else {
        -1
      }
      let start = out.pc()
      match op {
        LocalGet(i) => cache.local_get(i)
        LocalSet(i) => cache.write_local(i, false)
        LocalTee(i) => cache.write_local(i, true)
        I32Const(n) => c.integer_constant(frame, n.to_int64(), false)
        I64Const(n) => c.integer_constant(frame, n, true)
        _ =>
          c.emit_other(op) catch {
            ExperimentalInstruction(_, _) as e => raise e
            e => raise CompileError("instruction \{c.ordinal}: \{e}")
          }
      }
      let length = out.pc() - start
      if length > 0 {
        out.sources.push({
          offset: start,
          length,
          byte_offset: out.byte_offset,
          line: out.ordinal,
        })
      }
    }
  }
  if c.live {
    c.debit()
    cache.leave(plan)
  }
  c.emit_osr()
  (out.finish(cache.peak), c.conditional_paths)
}

///|
fn Compiler::skip_dead(self : Compiler, op : @types.Instruction) -> Unit {
  self.check_osr(op)
  // Flat children are already visited in order, including OSR exclusions.
  if self.flat is Some(_) {
    return
  }
  match op {
    Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
      self.ordinal += self.count_dead(body)
    If(_, yes, no) => self.ordinal += self.count_dead(yes) + self.count_dead(no)
    _ => ()
  }
}

///|
fn Compiler::count_dead(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
) -> Int32 {
  let pending = [body]
  let mut n = 0
  while pending.pop() is Some(ops) {
    n += ops.length()
    for op in ops {
      self.check_osr(op)
      match op {
        Loop(_, b) | Block(_, b) | TryTable(_, _, b) => pending.push(b)
        If(_, yes, no) => {
          pending.push(yes)
          pending.push(no)
        }
        _ => ()
      }
    }
  }
  n
}

///|
pub(all) suberror ExperimentalInstruction {
  ExperimentalInstruction(Int32, @types.Instruction)
}

///|
priv suberror CompileError {
  CompileError(String)
}

///|
impl Show for CompileError with fn output(self, logger) {
  let CompileError(message) = self
  logger.write_string(message)
}
