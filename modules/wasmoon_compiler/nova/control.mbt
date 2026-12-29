///|
let arm_saved_none : ReadOnlyArray[Int32] = []

///|
let arm_saved_19 : ReadOnlyArray[Int32] = [19]

///|
let arm_saved_20 : ReadOnlyArray[Int32] = [20]

///|
let arm_saved_19_20 : ReadOnlyArray[Int32] = [19, 20]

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
priv struct Control {
  mut body : ReadOnlyArray[@types.Instruction]
  mut cursor : Int32
  mut alternative : (Int32, ReadOnlyArray[@types.Instruction])?
  base : Int32
  params : ReadOnlyArray[@native.ValueType]
  results : ReadOnlyArray[@native.ValueType]
  header : (Int32, Int32, LocalCacheSnapshot)?
  entry_snap : LocalCacheSnapshot?
  mut join_snap : LocalCacheSnapshot?
  ordinal : Int32
  mut osr_label : Int32?
  handler : Int32?
  end_label : Int32
  mut incoming : Bool
}

///|
priv struct Compiler {
  ctx : Context
  cache : CacheState
  frames : Array[Control]
  index : Int32
  budget : Int32?
  incoming : Int32
  mut osr : Map[(Int32, Int32), @types.FuncType]?
  slow_paths : Array[OsrExit]
  osr_signatures : Map[Array[@types.ValueType], @types.FuncType?]
  mut condition : @x64.RawCondition?
  mut handlers : Int32
  mut live : Bool
  mut ordinal : Int32
  loop_g_slots : FixedArray[Int32]
  loop_f_slots : FixedArray[Int32]
}

///|
/// Refresh loop-register affinity from the innermost active loop header so
/// `alloc_gpr`/`alloc_fpr` and `write_local` keep loop variables in place.
fn Compiler::refresh_loop_affinity(self : Compiler) -> Unit {
  let cache = self.cache
  cache.loop_gpr_mask = 0
  cache.loop_fpr_mask = 0
  for i in 0..<cache.loop_gpr_owner.length() {
    cache.loop_gpr_owner[i] = -1
  }
  for i in 0..<cache.loop_fpr_owner.length() {
    cache.loop_fpr_owner[i] = -1
  }
  for i = self.frames.length() - 1; i >= 0; i = i - 1 {
    if self.frames[i].header is Some((_, _, snap)) {
      let mut g_mask = 0
      for pid in 0..<cache.gpr_regs.length() {
        let s = snap.gpr_slot(pid)
        cache.loop_gpr_owner[pid] = s
        if s >= 0 {
          g_mask = g_mask | (1 << pid)
        }
      }
      cache.loop_gpr_mask = g_mask
      let mut f_mask = 0
      for pid in 0..<cache.fpr_regs.length() {
        let s = snap.fpr_slot(pid)
        cache.loop_fpr_owner[pid] = s
        if s >= 0 {
          f_mask = f_mask | (1 << pid)
        }
      }
      cache.loop_fpr_mask = f_mask
      return
    }
  }
}

///|
/// Bounded O(1) scan (<= 64 instructions, zero per-loop heap allocations for
/// flat loops, independent of total local count) looking past leading `Block`
/// and `If` wrappers to pre-load hot loop locals into GPR/FPR registers before
/// binding the loop header, leaving 2 free operand registers per pool.
fn Compiler::preseed_loop_locals(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
) -> Unit {
  let cache = self.cache
  let max_gprs = (cache.gpr_regs.length() - 2).max(2)
  let max_fprs = (cache.fpr_regs.length() - 2).max(2)
  let g_slots = self.loop_g_slots
  let f_slots = self.loop_f_slots
  let mut g_len = 0
  let mut g_written_mask = 0
  let mut f_len = 0
  let mut f_written_mask = 0
  let mut budget = 64
  let mut top_call_seen = false

  fn visit_local(i : Int32, is_write : Bool, allow_new : Bool) -> Unit {
    let slot = cache.locals[i + 1].slot()
    if slot > MAX_CACHEABLE_SLOT {
      return
    }
    let kind = cache.slot_kind[slot]
    if kind == SLOT_KIND_INT {
      for idx in 0..<g_len {
        if g_slots[idx] == slot {
          if is_write {
            g_written_mask = g_written_mask | (1 << idx)
          }
          return
        }
      }
      if allow_new && g_len < 16 {
        g_slots[g_len] = slot
        if is_write {
          g_written_mask = g_written_mask | (1 << g_len)
        }
        g_len += 1
      }
    } else if kind == SLOT_KIND_F32 || kind == SLOT_KIND_F64 {
      for idx in 0..<f_len {
        if f_slots[idx] == slot {
          if is_write {
            f_written_mask = f_written_mask | (1 << idx)
          }
          return
        }
      }
      if allow_new && f_len < 16 {
        f_slots[f_len] = slot
        if is_write {
          f_written_mask = f_written_mask | (1 << f_len)
        }
        f_len += 1
      }
    }
  }

  let work = self.ctx.scratch.preseed_stack
  work.clear()
  for cur in 0..<body.length() {
    if budget <= 0 {
      break
    }
    budget -= 1
    let op = body[cur]
    match op {
      LocalGet(i) => visit_local(i, false, !top_call_seen)
      LocalSet(i) | LocalTee(i) => visit_local(i, true, !top_call_seen)
      Block(_, inner) | Loop(_, inner) => {
        if cur + 1 < body.length() {
          work.push((body, cur + 1, true))
        }
        work.push((inner, 0, true))
        break
      }
      If(_, yes, no) => {
        if cur + 1 < body.length() {
          work.push((body, cur + 1, true))
        }
        if !no.is_empty() {
          work.push((no, 0, false))
        }
        work.push((yes, 0, false))
        break
      }
      Call(_)
      | ReturnCall(_)
      | CallIndirect(_, _)
      | ReturnCallIndirect(_, _)
      | CallRef(_)
      | ReturnCallRef(_)
      | TryTable(_, _, _) => top_call_seen = true
      _ => ()
    }
  }

  while !work.is_empty() && budget > 0 {
    let top = work.length() - 1
    let (ops, cur, at_top) = work[top]
    if cur >= ops.length() {
      ignore(work.pop())
      continue
    }
    work[top] = (ops, cur + 1, at_top)
    budget -= 1
    let op = ops[cur]
    match op {
      LocalGet(i) => visit_local(i, false, !top_call_seen)
      LocalSet(i) | LocalTee(i) => visit_local(i, true, !top_call_seen)
      Block(_, inner) | Loop(_, inner) => work.push((inner, 0, at_top))
      If(_, yes, no) => {
        if !no.is_empty() {
          work.push((no, 0, false))
        }
        work.push((yes, 0, false))
      }
      Call(_)
      | ReturnCall(_)
      | CallIndirect(_, _)
      | ReturnCallIndirect(_, _)
      | CallRef(_)
      | ReturnCallRef(_)
      | TryTable(_, _, _) => if at_top { top_call_seen = true }
      _ => ()
    }
  }

  if g_len > 0 {
    let mut cur_gprs = cache.gpr_local_mask.popcnt()
    let mut needed_new_g = 0
    for idx in 0..<g_len {
      if cache.slot_reg[g_slots[idx]] < 0 {
        needed_new_g += 1
      }
    }
    if cur_gprs + needed_new_g > max_gprs {
      let mut m = cache.gpr_local_mask
      while m != 0 {
        if cur_gprs + needed_new_g <= max_gprs && cur_gprs <= max_gprs {
          break
        }
        let pid = m.ctz()
        m = m & (m - 1)
        let slot = cache.gpr_local[pid]
        let mut in_loop = false
        for idx in 0..<g_len {
          if g_slots[idx] == slot {
            in_loop = true
            break
          }
        }
        if !in_loop {
          cache.evict_local_gpr(pid)
          cur_gprs -= 1
        }
      }
    }
    for idx in 0..<g_len {
      let slot = g_slots[idx]
      let written = (g_written_mask & (1 << idx)) != 0
      let cur_pid = cache.slot_reg[slot]
      if cur_pid >= 0 {
        if written {
          cache.gpr_dirty = cache.gpr_dirty | (1 << cur_pid)
        }
      } else if cur_gprs < max_gprs {
        let free = cache.gpr_all_mask & cache.gpr_used_mask.lnot()
        if free != 0 {
          let free_pid = free.ctz()
          cache.out.load(cache.gpr_regs[free_pid], cache.out.sp, slot * 8)
          cache.bind_local_gpr(slot, free_pid, dirty=written)
          cur_gprs += 1
        }
      }
    }
  }

  if f_len > 0 {
    let mut cur_fprs = cache.fpr_local_mask.popcnt()
    let mut needed_new_f = 0
    for idx in 0..<f_len {
      if cache.slot_reg[f_slots[idx]] < 0 {
        needed_new_f += 1
      }
    }
    if cur_fprs + needed_new_f > max_fprs {
      let mut m = cache.fpr_local_mask
      while m != 0 {
        if cur_fprs + needed_new_f <= max_fprs && cur_fprs <= max_fprs {
          break
        }
        let pid = m.ctz()
        m = m & (m - 1)
        let slot = cache.fpr_local[pid]
        let mut in_loop = false
        for idx in 0..<f_len {
          if f_slots[idx] == slot {
            in_loop = true
            break
          }
        }
        if !in_loop {
          cache.evict_local_fpr(pid)
          cur_fprs -= 1
        }
      }
    }
    for idx in 0..<f_len {
      let slot = f_slots[idx]
      let written = (f_written_mask & (1 << idx)) != 0
      let wide = cache.slot_kind[slot] == SLOT_KIND_F64
      let cur_pid = cache.slot_reg[slot]
      if cur_pid >= 0 {
        cache.set_fpr_wide(cur_pid, wide)
        if written {
          cache.fpr_dirty = cache.fpr_dirty | (1 << cur_pid)
        }
      } else if cur_fprs < max_fprs {
        let free = cache.fpr_all_mask & cache.fpr_used_mask.lnot()
        if free != 0 {
          let free_pid = free.ctz()
          cache.out.fp_slot(cache.fpr_regs[free_pid], slot * 8, false)
          cache.bind_local_fpr(slot, free_pid, wide, dirty=written)
          cur_fprs += 1
        }
      }
    }
  }
}

///|
fn Compiler::enter(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
  params : ReadOnlyArray[@native.ValueType],
  results : ReadOnlyArray[@native.ValueType],
  handler? : Int32,
  loop_~ : Bool = false,
  else_? : ReadOnlyArray[@types.Instruction],
  root_frame~ : Bool = false,
) -> Unit {
  let cache = self.cache
  let out = cache.out
  let skip = if else_ is Some(_) { self.false_condition() } else { RawEq }
  let preserve_locals = self.handlers == 0 &&
    handler is None &&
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
  if self.handlers != 0 || f.handler is Some(_) {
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
    cache.out.bind_internal(f.end_label)
    ignore(self.frames.pop())
    if was_loop {
      self.refresh_loop_affinity()
    }
    return
  }
  if f.alternative is Some((label, no)) {
    if self.live {
      if self.handlers == 0 {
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
      if self.handlers == 0 {
        cache.sync(keep_locals=true)
        self.reconcile_to_join(f)
      } else {
        cache.sync()
      }
    }
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      if self.handlers == 0 && f.join_snap is Some(snap) {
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
  let keep = self.handlers == 0 && dest.handler is None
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
      if self.handlers == 0 && dest.handler is None {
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

///|
#inline
fn classify_pin_leaf(op : @types.Instruction, can_guard_mem0 : Bool) -> Int32 {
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
        2
      } else {
        1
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
    | TableCopy(_)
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
    | ThrowRef => 1
    _ => 0
  }
}

///|
fn Context::scan_pins(
  self : Context,
  body : ReadOnlyArray[@types.Instruction],
  has_budget : Bool,
  has_poll : Bool,
  total_locals : Int32,
) -> (Bool, Bool, Bool) {
  let can_guard_mem0 = self.use_guard_pages(0)
  let need_x64_loop_check = !self.arm && total_locals >= 4
  let mut vmctx_score = (if has_budget { 1 } else { 0 }) +
    (if has_poll { 1 } else { 0 })
  let mut mem0_score = 0
  let mut has_loop = false
  let mut visited = 0
  let stack = self.scratch.scan_stack
  stack.clear()

  for i in 0..<body.length() {
    if vmctx_score >= 2 &&
      (!can_guard_mem0 || mem0_score >= 2) &&
      (!need_x64_loop_check || has_loop || visited >= 20) {
      break
    }
    visited += 1
    let op = body[i]
    match op {
      Loop(_, inner) => {
        has_loop = true
        if has_budget || has_poll {
          vmctx_score += 4
        }
        if i + 1 < body.length() {
          stack.push((body, i + 1, 1))
        }
        stack.push((inner, 0, 4))
        break
      }
      Block(_, inner) => {
        if i + 1 < body.length() {
          stack.push((body, i + 1, 1))
        }
        stack.push((inner, 0, 1))
        break
      }
      TryTable(_, _, inner) => {
        vmctx_score += 1
        if i + 1 < body.length() {
          stack.push((body, i + 1, 1))
        }
        stack.push((inner, 0, 1))
        break
      }
      If(_, yes, no) => {
        if i + 1 < body.length() {
          stack.push((body, i + 1, 1))
        }
        if !no.is_empty() {
          stack.push((no, 0, 1))
        }
        stack.push((yes, 0, 1))
        break
      }
      _ =>
        match classify_pin_leaf(op, can_guard_mem0) {
          1 => vmctx_score += 1
          2 => mem0_score += 1
          _ => ()
        }
    }
  }

  while !stack.is_empty() {
    if vmctx_score >= 2 &&
      (!can_guard_mem0 || mem0_score >= 2) &&
      (!need_x64_loop_check || has_loop || visited >= 20) {
      break
    }
    let top = stack.length() - 1
    let (ops, cursor, weight) = stack[top]
    if cursor >= ops.length() {
      ignore(stack.pop())
      continue
    }
    stack[top] = (ops, cursor + 1, weight)
    visited += 1
    let op = ops[cursor]
    match op {
      Loop(_, inner) => {
        has_loop = true
        if has_budget || has_poll {
          vmctx_score += 4
        }
        stack.push((inner, 0, 4))
      }
      Block(_, inner) => stack.push((inner, 0, weight))
      TryTable(_, _, inner) => {
        vmctx_score += weight
        stack.push((inner, 0, weight))
      }
      If(_, yes, no) => {
        if !no.is_empty() {
          stack.push((no, 0, weight))
        }
        stack.push((yes, 0, weight))
      }
      _ =>
        match classify_pin_leaf(op, can_guard_mem0) {
          1 => vmctx_score += weight
          2 => mem0_score += weight
          _ => ()
        }
    }
  }
  let pin_mem0 = can_guard_mem0 && mem0_score >= 2
  let pin_vmctx = vmctx_score >= 2 || (self.arm && pin_mem0 && vmctx_score >= 1)
  let extra_x64_gprs = need_x64_loop_check && (has_loop || visited >= 20)
  (pin_vmctx, pin_mem0, extra_x64_gprs)
}

///|
pub fn Context::compile_function(
  self : Context,
  index : Int32,
  budget~ : Int32? = None,
  mutable_callee~ : ((Int32) -> Bool)? = None,
  sources~ : Array[@types.InstructionSource] = [],
  osr~ : Map[(Int32, Int32), @types.FuncType]? = None,
) -> (@obj.UnlinkedCodeObject, Int32) raise Error {
  guard index >= self.imports && index < self.signatures.length() else {
    raise CompileError("expected a defined function")
  }
  let code = self.module_.codes[index - self.imports]
  let (plan, sig) = self.plan(index)
  let (pin_vmctx, pin_mem0, extra_x64_gprs) = self.scan_pins(
    code.body,
    budget is Some(_),
    self.poll is Some(_),
    sig.params.length() + code.locals.length(),
  )
  let vmctx_reg = if pin_vmctx { if self.arm { 19 } else { 3 } } else { -1 }
  let mem0_reg = if pin_mem0 { if self.arm { 20 } else { 13 } } else { -1 }
  let saved_regs : ReadOnlyArray[Int32] = if self.arm {
    match (pin_vmctx, pin_mem0) {
      (true, true) => arm_saved_19_20
      (true, false) => arm_saved_19
      (false, true) => arm_saved_20
      (false, false) => arm_saved_none
    }
  } else {
    match (pin_vmctx, pin_mem0, extra_x64_gprs) {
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
  let out = Asm::new(
    self.arm,
    mutable_callee~,
    symbol="wasm.func.\{index}",
    vmctx_reg~,
    mem0_reg~,
    mem0_base_offset=self.memory0_base_offset,
    saved_regs~,
  )
  let scratch = self.scratch
  let cache = CacheState::new(
    out,
    sig.params,
    code.locals,
    plan.result_area_size > 0,
    extra_x64_gprs~,
    scratch~,
  )
  cache.enter(plan, poll_at_entry=self.poll is Some(_))
  if self.poll is Some(poll) {
    cache.poll(poll)
  }
  scratch.frames_buf.clear()
  scratch.slow_paths_buf.clear()
  if !scratch.osr_signatures_buf.is_empty() {
    scratch.osr_signatures_buf.clear()
  }
  let mut has_gc_root_local = false
  for loc in cache.locals {
    if loc is Root(_) {
      has_gc_root_local = true
      break
    }
  }
  let c : Compiler = {
    ctx: self,
    cache,
    frames: scratch.frames_buf,
    condition: None,
    handlers: 0,
    live: true,
    ordinal: 0,
    index,
    budget,
    incoming: plan.stack_size,
    osr: if budget is Some(_) && !has_gc_root_local {
      osr
    } else {
      None
    },
    slow_paths: scratch.slow_paths_buf,
    osr_signatures: scratch.osr_signatures_buf,
    loop_g_slots: scratch.loop_g_slots,
    loop_f_slots: scratch.loop_f_slots,
  }
  c.enter(
    code.body,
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
    let op = frame.body[frame.cursor]
    frame.cursor += 1
    c.ordinal += 1
    c.check_osr(op)
    if !c.live {
      match op {
        Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
          c.ordinal += c.count_dead(body)
        If(_, yes, no) => c.ordinal += c.count_dead(yes) + c.count_dead(no)
        _ => ()
      }
      continue
    }
    out.ordinal = c.ordinal
    out.byte_offset = if c.ordinal <= sources.length() {
      let offset = sources[c.ordinal - 1].byte_offset
      guard offset >= 0 else {
        raise CompileError("invalid instruction source offset")
      }
      offset
    } else {
      -1
    }
    let start = out.pc()
    c.emit(op) catch {
      ExperimentalInstruction(_, _) as e => raise e
      e => raise CompileError("instruction \{c.ordinal}: \{e}")
    }
    if out.pc() > start {
      out.sources.push({
        offset: start,
        length: out.pc() - start,
        byte_offset: out.byte_offset,
        line: out.ordinal,
      })
    }
  }
  if c.live {
    c.debit()
    cache.leave(plan)
  }
  c.emit_osr()
  out.finish(cache.peak)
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
