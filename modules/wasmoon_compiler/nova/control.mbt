///|
let arm_saved_none : ReadOnlyArray[Int32] = []

///|
let arm_saved_19 : ReadOnlyArray[Int32] = [19]

///|
let arm_saved_20 : ReadOnlyArray[Int32] = [20]

///|
let arm_saved_19_20 : ReadOnlyArray[Int32] = [19, 20]

///|
let arm_saved_loop : ReadOnlyArray[Int32] = [19, 22, 23, 24, 26, 27, 28]

///|
let arm_saved_loop_mem : ReadOnlyArray[Int32] = [19, 20, 22, 23, 24, 26, 27, 28]

///|
let arm_saved_loop_targets : ReadOnlyArray[Int32] = [
  19, 22, 23, 24, 25, 26, 27, 28,
]

///|
let arm_saved_loop_mem_targets : ReadOnlyArray[Int32] = [
  19, 20, 22, 23, 24, 25, 26, 27, 28,
]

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
// Only the eager AST needs a stack of suspended instruction ranges.
#valtype
priv struct ScanFrame {
  ops : ArrayView[@types.Instruction]
  cursor : Int32
  nested_end : Int32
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
  return_join : Bool
  mut dead_slots : UInt64
  // A positive index identifies an unscanned forward join. Return joins,
  // loop headers and exception handlers start with a known mask.
  mut pending_join_index : Int32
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
  preseed_stack : Array[ScanFrame]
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
  for i = self.frames.length() - 1; i >= 0; i = i - 1 {
    if self.frames[i].header is Some((_, _, snap)) {
      self.cache.apply_loop_affinity(snap)
      return
    }
  }
  self.cache.clear_loop_affinity()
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
  // In preorder only the outermost conditional changes the call policy.
  // The stack is needed only for nested AST bodies.
  let mut if_end = 0
  let mut ops = body
  let mut cursor = 0
  while budget > 0 {
    if cursor >= ops.length() {
      guard work.pop() is Some(next) else { break }
      ops = next.ops
      cursor = next.cursor
      if_end = next.nested_end
      continue
    }
    let op = ops[cursor]
    let at_top = cursor >= if_end
    cursor += 1
    budget -= 1
    match op {
      LocalGet(i) | LocalSet(i) | LocalTee(i) => {
        let is_write = !(op is LocalGet(_))
        let allow_new = !top_call_seen
        let slot = cache.local_slot(i)
        if slot <= MAX_CACHEABLE_SLOT {
          match cache.slot_kind[slot] {
            IntSlot => g_seed.record(slot, is_write~, allow_new~)
            F32Slot | F64Slot => f_seed.record(slot, is_write~, allow_new~)
            _ => ()
          }
        }
      }
      Block(_, inner) | Loop(_, inner) =>
        if self.flat is None {
          work.push({ ops, cursor, nested_end: if_end, })
          ops = inner[:]
          cursor = 0
          if_end = if at_top { 0 } else { ops.length() }
        }
      If(_, yes, no) =>
        if self.flat is Some(b) {
          if at_top {
            let start = body.start_offset()
            if_end = b.bounds(start + cursor - 1).1 - start
          }
        } else {
          work.push({ ops, cursor, nested_end: if_end, })
          if !no.is_empty() {
            work.push({ ops: no[:], cursor: 0, nested_end: no.length(), })
          }
          ops = yes[:]
          cursor = 0
          if_end = ops.length()
        }
      Call(_)
      | ReturnCall(_)
      | CallIndirect(_, _)
      | ReturnCallIndirect(_, _)
      | CallRef(_)
      | ReturnCallRef(_) => if at_top { top_call_seen = true }
      TryTable(_, _, _) => {
        if self.flat is Some(b) {
          let start = body.start_offset()
          cursor = b.bounds(start + cursor - 1).1 - start
        }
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
/// Prove that an incoming value is overwritten or dies before its first read.
/// Track stack slots (a v128 local occupies two), and stop at unknown paths.
fn Compiler::join_dead_slots(
  self : Compiler,
  f : Control,
  limit : Int32,
) -> UInt64 {
  // An inner continuation can branch to an outer join before its own
  // edges need reconciliation. Bound recursion on deeply nested Wasm.
  let index = f.pending_join_index
  if index == 0 {
    return f.dead_slots
  }
  if limit == 0 {
    return 0UL
  }
  f.dead_slots = self.dead_after_join(index, limit - 1)
  f.pending_join_index = 0
  f.dead_slots
}

///|
fn Compiler::dead_after_join(
  self : Compiler,
  index : Int32,
  limit : Int32,
) -> UInt64 {
  // The parent cursor stays at the continuation while this frame is active.
  // Branch depths here are relative to that parent, even on a nested edge.
  let parent = self.frames[index - 1]
  // Only slots 1..base-1 can hold locals. Cache the whole proof since
  // later edges and nested joins can need different bindings.
  let base = self.cache.base
  let mut pending = if base < 64 { (1UL << base) - 2UL } else { 1UL.lnot() }
  let mut dead = 0UL
  let ops = parent.body
  // Bound lookahead even for large functions with many nested blocks.
  let end = (parent.cursor + 16).min(ops.length())
  for i in parent.cursor..<end {
    match ops[i] {
      LocalGet(n) => {
        let slot = self.cache.local_slot(n)
        if slot < 64 {
          pending = pending & (1UL << slot).lnot()
          if pending == 0UL {
            return dead
          }
        }
      }
      LocalSet(n) | LocalTee(n) => {
        let slot = self.cache.local_slot(n)
        if slot < 64 {
          let bit = 1UL << slot
          dead = dead | (bit & pending)
          pending = pending & bit.lnot()
          if pending == 0UL {
            return dead
          }
        }
      }
      Br(d) => {
        let target = self.join_dead_slots(self.frames[index - 1 - d], limit)
        return dead | (target & pending)
      }
      BrIf(d) => {
        let target = self.join_dead_slots(self.frames[index - 1 - d], limit)
        // Both successors must kill the incoming local.
        pending = pending & target
        if pending == 0UL {
          return dead
        }
      }
      Return
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | Unreachable => return dead | pending
      Block(_, _)
      | Loop(_, _)
      | If(_, _, _)
      | TryTable(_, _, _)
      | BrTable(_, _)
      | BrOnCast(_, _, _)
      | BrOnCastFail(_, _, _)
      | BrOnNull(_)
      | BrOnNonNull(_)
      | Throw(_)
      | ThrowRef => return dead
      _ => ()
    }
  }
  if end == ops.length() {
    dead | (self.join_dead_slots(parent, limit) & pending)
  } else {
    dead
  }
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
  // At a return join only the stack results survive, even on the first edge.
  let forward = preserve_locals && !loop_
  let return_join = if forward {
    let parent = self.frames[self.frames.length() - 1]
    parent.return_join && parent.cursor == parent.body.length()
  } else {
    root_frame
  }
  let mut join_snap : LocalCacheSnapshot? = None
  let alternative = match else_ {
    Some(no) =>
      if no.is_empty() {
        if preserve_locals && !return_join {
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
    cache.apply_loop_affinity(snap)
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
    return_join,
    dead_slots: if return_join {
      0UL.lnot()
    } else {
      0UL
    },
    pending_join_index: if forward && !return_join {
      self.frames.length()
    } else {
      0
    },
    ordinal: self.ordinal,
    osr_label: None,
    handler,
    end_label,
    incoming,
  })
}

///|
fn Compiler::reconcile_to_join(self : Compiler, f : Control) -> Unit {
  if f.return_join {
    return
  }
  if !f.use_join_snap {
    self.cache.sync()
    return
  }
  match f.join_snap {
    Some(snap) => {
      let cache = self.cache
      if cache.matches_locals_snapshot(snap) {
        return
      }
      // Clean missing bindings are dropped without a reload, except for
      // loop registers. Either side of the join can have dirty bindings.
      let dirty = cache.gpr.dirty |
        cache.fpr.dirty |
        snap.gpr_dirty |
        snap.fpr_dirty
      let pinned = cache.gpr.loop_mask | cache.fpr.loop_mask
      let dead = if f.pending_join_index != 0 && (dirty | pinned) != 0 {
        self.join_dead_slots(f, 32)
      } else {
        f.dead_slots
      }
      let reduced = cache.reconcile_locals_to(
        snap,
        forward=true,
        dead_slots=dead,
      )
      if reduced is Some(_) {
        f.join_snap = reduced
      }
    }
    None => f.join_snap = Some(self.cache.snapshot_locals())
  }
}

///|
fn Compiler::end_block(self : Compiler, f : Control) -> Unit {
  let cache = self.cache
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
  } else if f.alternative is None && !f.incoming {
    cache.out.bind_preserving_cache(f.end_label)
  } else {
    if self.live {
      if f.use_join_snap {
        if !cache.stack.is_empty() {
          cache.sync(keep_locals=true)
        }
        self.reconcile_to_join(f)
      } else {
        cache.sync()
      }
    }
    if f.alternative is Some((label, no)) {
      if self.live {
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
      return
    }
    // Only a join with an incoming edge remains. A void block already at
    // its entry height has no operand state to rebuild.
    cache.out.bind(f.end_label)
    self.live = true
    if f.use_join_snap && f.join_snap is Some(snap) {
      if !f.results.is_empty() || cache.stack.length() != f.base {
        cache.restore_stack_only(f.base, f.results[:])
      }
      cache.restore_locals_snapshot(snap)
    } else {
      cache.restore(f.base, f.results[:])
    }
  }
  ignore(self.frames.pop())
  if f.header is Some(_) {
    self.refresh_loop_affinity()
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
      if !self.cache.matches_locals_snapshot(snap) {
        ignore(self.cache.reconcile_locals_to(snap))
      }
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
fn Context::scan_pins(
  self : Context,
  body : ArrayView[@types.Instruction],
  flat : @parser.FlatBody?,
  has_budget : Bool,
  has_poll : Bool,
  total_locals : Int32,
) -> (Bool, Bool, Bool, Int32) {
  let can_guard_mem0 = self.use_guard_pages(0)
  let scan_more_calls = self.arm && total_locals >= 4 && !has_poll
  let need_x64_loop_check = !self.arm && total_locals >= 4
  let mut vmctx_score = (if has_budget { 1 } else { 0 }) +
    (if has_poll { 1 } else { 0 })
  let mut mem0_score = 0
  let mut has_loop = false
  // A loop call can amortize the saves over many iterations. For straight-line
  // calls require several locals as well, to avoid pushing a full register
  // bank for a small wrapper.
  let mut call_score = 0
  let mut visited = 0
  // Reuse this walk to prove which of the first 32 locals are never read.
  // An OSR transfer can consume locals independently of local.get.
  let mut unread = if has_budget || total_locals == 0 { 0 } else { -1 }
  // Nested loops all have the same weight. In preorder the outermost
  // loop's exclusive end suffices, even across blocks and both if arms.
  let mut loop_end = 0
  let stack : Array[ScanFrame] = []
  let mut ops = body
  let mut cursor = 0
  while true {
    if vmctx_score >= 2 &&
      (!can_guard_mem0 || mem0_score >= 2) &&
      (!need_x64_loop_check || has_loop || visited >= 20) &&
      (unread == 0 || visited >= 64) {
      unread = 0
      if !scan_more_calls || call_score >= 3 || visited >= 256 {
        break
      }
      // Only call frequency is still unknown. Flat bodies can skip the
      // full classifier. Tree bodies continue through the frame stack.
      if flat is Some(b) {
        for i in cursor..<ops.length().min(256) {
          match ops[i] {
            Call(_) => {
              call_score += if i < loop_end { 4 } else { 1 }
              if call_score >= 3 {
                break
              }
            }
            Loop(_, _) if i >= loop_end => loop_end = b.bounds(i).1
            _ => ()
          }
        }
        break
      }
    }
    if cursor >= ops.length() {
      if flat is Some(_) {
        break
      }
      guard stack.pop() is Some(next) else { break }
      ops = next.ops
      cursor = next.cursor
      loop_end = next.nested_end
      continue
    }
    let weight = if cursor < loop_end { 4 } else { 1 }
    cursor += 1
    visited += 1
    // Classify pins in the same dispatch as local reads and control flow.
    match ops[cursor - 1] {
      LocalGet(i) => if i < 32 { unread = unread & (1 << i).lnot() }
      Call(_) => {
        vmctx_score += weight
        if weight == 4 || scan_more_calls {
          call_score += weight
        }
      }
      Loop(_, inner) => {
        has_loop = true
        if has_budget || has_poll {
          vmctx_score += 4
        }
        if flat is Some(b) {
          if weight == 1 {
            loop_end = b.bounds(cursor - 1).1
          }
        } else {
          stack.push({ ops, cursor, nested_end: loop_end, })
          ops = inner[:]
          cursor = 0
          loop_end = ops.length()
        }
      }
      Block(_, inner) | TryTable(_, _, inner) => {
        if ops[cursor - 1] is TryTable(_, _, _) {
          vmctx_score += weight
        }
        if flat is None {
          stack.push({ ops, cursor, nested_end: loop_end, })
          ops = inner[:]
          cursor = 0
          loop_end = if weight == 4 { ops.length() } else { 0 }
        }
      }
      If(_, yes, no) =>
        if flat is None {
          stack.push({ ops, cursor, nested_end: loop_end, })
          if !no.is_empty() {
            stack.push({
              ops: no[:],
              cursor: 0,
              nested_end: if weight == 4 {
                no.length()
              } else {
                0
              },
            })
          }
          ops = yes[:]
          cursor = 0
          loop_end = if weight == 4 { ops.length() } else { 0 }
        }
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
          mem0_score += weight
        } else {
          vmctx_score += weight
        }
      Atomic(_, _, _, _)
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
      | ThrowRef => vmctx_score += weight
      _ => ()
    }
  }
  let pin_mem0 = can_guard_mem0 && mem0_score >= 2
  let pin_vmctx = vmctx_score >= 2 || (self.arm && pin_mem0 && vmctx_score >= 1)
  let saved_gprs = if self.arm {
    call_score >= 3 && total_locals > 0 && !has_poll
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
  scratch.code_buf.reset()
  scratch.source_buf.clear()
  let out = Asm::new(
    self.arm,
    buffer=scratch.code_buf,
    sources=scratch.source_buf,
    mutable_callee~,
    flat~,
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
      if flat is None {
        out.byte_offset = if c.ordinal <= sources.length() {
          let offset = sources[c.ordinal - 1].byte_offset
          guard offset >= 0 else {
            raise CompileError("invalid instruction source offset")
          }
          offset
        } else {
          -1
        }
      }
      let start = out.pc()
      match op {
        LocalGet(i) => {
          // A resident integer needs no load or source site. Delay taking a
          // stack reference until we know whether the next constant folds.
          let slot = cache.local_slot(i)
          if slot <= MAX_CACHEABLE_SLOT &&
            cache.slot_reg[slot] >= 0 &&
            cache.slot_kind[slot] == IntSlot {
            let pid = cache.slot_reg[slot]
            guard flat is Some(_) && frame.cursor < ops.length() else {
              cache.push_local_reg(pid)
              continue
            }
            match ops[frame.cursor] {
              I32Const(k) =>
                c.integer_constant(frame, k.to_int64(), false, cached_pid=pid)
              I64Const(k) => c.integer_constant(frame, k, true, cached_pid=pid)
              _ => {
                cache.push_local_reg(pid)
                continue
              }
            }
          } else {
            cache.local_get(i)
          }
        }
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
          byte_offset: out.source_offset(),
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
