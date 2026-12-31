///|
#valtype
priv enum Location {
  Const(Int64)
  Reg(Int32)
  FloatReg(Int32, Bool)
  Slot(Int32)
  Vector(Int32)
  Root(Int32)
}

///|
/// Unboxed snapshot of local-to-register residency across up to 12 GPRs
/// and 12 FPRs (4 signed 16-bit slot indices per Int64, 0xffff = -1).
/// Zero heap allocation per Block, If, Loop, or OSR exit!
#valtype
priv struct LocalCacheSnapshot {
  g0 : Int64
  g1 : Int64
  g2 : Int64
  f0 : Int64
  f1 : Int64
  f2 : Int64
  gpr_mask : Int32
  fpr_mask : Int32
  gpr_dirty : Int32
  fpr_dirty : Int32
  fpr_wide_mask : Int32
}

///|
#inline
fn pack_slot16(slot : Int32) -> Int64 {
  (slot & 0xffff).to_int64()
}

///|
#inline
fn pack_slots4(a : Int32, b : Int32, c : Int32, d : Int32) -> Int64 {
  pack_slot16(a) |
  (pack_slot16(b) << 16) |
  (pack_slot16(c) << 32) |
  (pack_slot16(d) << 48)
}

///|
#inline
fn unpack_slot12(w0 : Int64, w1 : Int64, w2 : Int64, pid : Int32) -> Int32 {
  let word = if pid < 4 { w0 } else if pid < 8 { w1 } else { w2 }
  let raw = ((word >> ((pid & 3) * 16)) & 0xffffL).to_int()
  if raw == 0xffff {
    -1
  } else {
    raw
  }
}

///|
#inline
fn LocalCacheSnapshot::gpr_slot(
  self : LocalCacheSnapshot,
  pid : Int32,
) -> Int32 {
  unpack_slot12(self.g0, self.g1, self.g2, pid)
}

///|
#inline
fn LocalCacheSnapshot::fpr_slot(
  self : LocalCacheSnapshot,
  pid : Int32,
) -> Int32 {
  unpack_slot12(self.f0, self.f1, self.f2, pid)
}

///|
fn empty_locals_snapshot() -> LocalCacheSnapshot {
  {
    g0: -1L,
    g1: -1L,
    g2: -1L,
    f0: -1L,
    f1: -1L,
    f2: -1L,
    gpr_mask: 0,
    fpr_mask: 0,
    gpr_dirty: 0,
    fpr_dirty: 0,
    fpr_wide_mask: 0xfff,
  }
}

///|
/// Bounded deduplicated accumulator of loop-referenced local slots for one bank.
priv struct LoopSeedSet {
  slots : FixedArray[Int32]
  mut len : Int32
  mut written_mask : Int32
}

///|
fn LoopSeedSet::new() -> LoopSeedSet {
  { slots: FixedArray::make(16, -1), len: 0, written_mask: 0, }
}

///|
#inline
fn LoopSeedSet::reset(self : LoopSeedSet) -> Unit {
  self.len = 0
  self.written_mask = 0
}

///|
#inline
fn LoopSeedSet::contains(self : LoopSeedSet, slot : Int32) -> Bool {
  for idx in 0..<self.len {
    if self.slots[idx] == slot {
      return true
    }
  }
  false
}

///|
fn LoopSeedSet::record(
  self : LoopSeedSet,
  slot : Int32,
  is_write~ : Bool,
  allow_new~ : Bool,
) -> Unit {
  for idx in 0..<self.len {
    if self.slots[idx] == slot {
      if is_write {
        self.written_mask = self.written_mask | (1 << idx)
      }
      return
    }
  }
  if allow_new && self.len < 16 {
    self.slots[self.len] = slot
    if is_write {
      self.written_mask = self.written_mask | (1 << self.len)
    }
    self.len += 1
  }
}

///|
#valtype
#derive(Eq)
priv enum SlotKind {
  IntSlot
  F32Slot
  F64Slot
  V128Slot
  RefSlot
}

///|
const MAX_CACHEABLE_SLOT : Int32 = 32766

///|
let arm64_gpr_pool : ReadOnlyArray[Int32] = [
  3, 4, 5, 6, 7, 8, 9, 10, 12, 13, 14, 15,
]

///|
// Keep the first six local bindings across calls. X25 holds the target table.
let arm64_loop_gpr_pool : ReadOnlyArray[Int32] = [
  22, 23, 24, 26, 27, 28, 9, 10, 12, 13, 14, 15,
]

///|
let x64_gpr_pool_base : ReadOnlyArray[Int32] = [6, 8, 9, 10, 7]

///|
let x64_gpr_pool_extended : ReadOnlyArray[Int32] = [6, 8, 9, 10, 14, 15, 7]

///|
let arm64_fpr_pool : ReadOnlyArray[Int32] = [
  4, 5, 6, 7, 17, 18, 19, 20, 21, 22, 23, 24,
]

///|
let x64_fpr_pool : ReadOnlyArray[Int32] = [4, 5, 6, 7, 8, 9, 10, 11, 12, 13]

///|
fn build_reg_to_pid(pool : ReadOnlyArray[Int32]) -> ReadOnlyArray[Int32] {
  let map = FixedArray::make(32, -1)
  for pid, phys in pool {
    map[phys] = pid
  }
  ReadOnlyArray::from_array(map[:])
}

///|
let arm64_gpr_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(
  arm64_gpr_pool,
)

///|
let arm64_loop_gpr_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(
  arm64_loop_gpr_pool,
)

///|
let x64_gpr_base_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(
  x64_gpr_pool_base,
)

///|
let x64_gpr_ext_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(
  x64_gpr_pool_extended,
)

///|
let arm64_fpr_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(
  arm64_fpr_pool,
)

///|
let x64_fpr_to_pid_map : ReadOnlyArray[Int32] = build_reg_to_pid(x64_fpr_pool)

///|
/// Mutable state for one refcounted physical register bank (GPR or FPR).
/// Owned by `CompileScratch` and reset in place per function.
priv struct RegPool {
  bank : RegBank
  regs : ReadOnlyArray[Int32]
  to_pid : ReadOnlyArray[Int32]
  all_mask : Int32
  // local_mask tracks the single local owner independently. stack_mask holds
  // the first operand reference and extra_refs counts any further aliases.
  extra_refs : FixedArray[Int32]
  local_slot : FixedArray[Int32]
  mut stack_mask : Int32
  mut local_mask : Int32
  mut dirty : Int32
  mut clock : Int32
  loop_owner : FixedArray[Int32]
  mut loop_mask : Int32
}

///|
fn RegPool::new(
  bank : RegBank,
  regs : ReadOnlyArray[Int32],
  to_pid : ReadOnlyArray[Int32],
) -> RegPool {
  {
    bank,
    regs,
    to_pid,
    all_mask: (1 << regs.length()) - 1,
    extra_refs: FixedArray::make(12, 0),
    local_slot: FixedArray::make(12, -1),
    stack_mask: 0,
    local_mask: 0,
    dirty: 0,
    clock: 0,
    loop_owner: FixedArray::make(12, -1),
    loop_mask: 0,
  }
}

///|
fn RegPool::gprs(arm : Bool, saved : Bool) -> RegPool {
  if arm && saved {
    RegPool::new(GprBank, arm64_loop_gpr_pool, arm64_loop_gpr_to_pid_map)
  } else if arm {
    RegPool::new(GprBank, arm64_gpr_pool, arm64_gpr_to_pid_map)
  } else if saved {
    RegPool::new(GprBank, x64_gpr_pool_extended, x64_gpr_ext_to_pid_map)
  } else {
    RegPool::new(GprBank, x64_gpr_pool_base, x64_gpr_base_to_pid_map)
  }
}

///|
fn RegPool::fprs(arm : Bool) -> RegPool {
  if arm {
    RegPool::new(FprBank, arm64_fpr_pool, arm64_fpr_to_pid_map)
  } else {
    RegPool::new(FprBank, x64_fpr_pool, x64_fpr_to_pid_map)
  }
}

///|
fn RegPool::reset(self : RegPool) -> Unit {
  for i in 0..<12 {
    self.extra_refs[i] = 0
    self.local_slot[i] = -1
    self.loop_owner[i] = -1
  }
  self.stack_mask = 0
  self.local_mask = 0
  self.dirty = 0
  self.clock = 0
  self.loop_mask = 0
}

///|
#inline
fn RegPool::on_stack(self : RegPool, pid : Int32) -> Bool {
  (self.stack_mask & (1 << pid)) != 0
}

///|
#inline
fn RegPool::is_free(self : RegPool, pid : Int32) -> Bool {
  ((self.stack_mask | self.local_mask) & (1 << pid)) == 0
}

///|
/// The first operand reference only needs a bit. Only local reads and
/// local.tee can introduce another stack reference to the same register.
#inline
fn RegPool::claim(self : RegPool, pid : Int32) -> Unit {
  self.stack_mask = self.stack_mask | (1 << pid)
}

///|
#inline
fn RegPool::retain(self : RegPool, pid : Int32) -> Unit {
  if self.on_stack(pid) {
    self.extra_refs[pid] += 1
  } else {
    self.claim(pid)
  }
}

///|
#inline
fn RegPool::release(self : RegPool, pid : Int32) -> Unit {
  if self.extra_refs[pid] != 0 {
    self.extra_refs[pid] -= 1
  } else {
    self.stack_mask = self.stack_mask & (1 << pid).lnot()
  }
}

///|
#inline
fn RegPool::bind_local(
  self : RegPool,
  slot_reg : FixedArray[Int32],
  slot : Int32,
  pid : Int32,
  dirty~ : Bool,
) -> Unit {
  let bit = 1 << pid
  slot_reg[slot] = pid
  self.local_slot[pid] = slot
  self.local_mask = self.local_mask | bit
  if dirty {
    self.dirty = self.dirty | bit
  } else {
    self.dirty = self.dirty & bit.lnot()
  }
}

///|
/// Callers of detach_local and evict_local select a bound register via
/// local_mask or slot_reg, or after ruling out free registers.
#inline
fn RegPool::detach_local(
  self : RegPool,
  slot_reg : FixedArray[Int32],
  pid : Int32,
) -> Unit {
  let slot = self.local_slot[pid]
  let mask = (1 << pid).lnot()
  slot_reg[slot] = -1
  self.local_slot[pid] = -1
  self.local_mask = self.local_mask & mask
  self.dirty = self.dirty & mask
}

///|
#inline
fn RegPool::pin_bit(self : RegPool, phys : Int32) -> Int32 {
  if phys >= 0 {
    let pid = self.to_pid[phys]
    if pid >= 0 {
      1 << pid
    } else {
      0
    }
  } else {
    0
  }
}

///|
fn RegPool::evict_local(
  self : RegPool,
  out : Asm,
  slot_reg : FixedArray[Int32],
  pid : Int32,
) -> Unit {
  let slot = self.local_slot[pid]
  if (self.dirty & (1 << pid)) != 0 {
    out.bank_slot(self.bank, self.regs[pid], slot * 8, true)
  }
  self.detach_local(slot_reg, pid)
}

///|
fn RegPool::flush_all(
  self : RegPool,
  out : Asm,
  slot_reg : FixedArray[Int32],
  keep~ : Int32 = 0,
) -> Unit {
  let mut pending = self.local_mask & keep.lnot()
  let dirty = self.dirty
  while pending != 0 {
    let pid = pending.ctz()
    pending = pending & (pending - 1)
    let slot = self.local_slot[pid]
    if (dirty & (1 << pid)) != 0 {
      out.bank_slot(self.bank, self.regs[pid], slot * 8, true)
    }
    slot_reg[slot] = -1
    self.local_slot[pid] = -1
  }
  self.local_mask = self.local_mask & keep
  self.dirty = dirty & keep
}

///|
fn RegPool::clear_all(self : RegPool, slot_reg : FixedArray[Int32]) -> Unit {
  let mut m = self.local_mask
  while m != 0 {
    let pid = m.ctz()
    m = m & (m - 1)
    self.detach_local(slot_reg, pid)
  }
}

///|
/// Locals occupy slots 1..base, operands above them. A validated body
/// determines the width of each operation. Refcounted GPR and FPR pools
/// cache arbitrary local slots as well as in-flight expression operands.
priv struct CacheState {
  out : Asm
  direct_targets : Map[Int32, @obj.RelocationTarget]
  base : Int32
  locals : Array[Location]
  has_root_local : Bool
  single_slot_locals : Bool
  stack : Array[Location]
  // Prefix sum of operand widths, in words. The last item is the next home.
  homes : Array[Int32]
  mut peak : Int32
  slot_kind : FixedArray[SlotKind]
  slot_reg : FixedArray[Int32]
  gpr : RegPool
  saved_gpr_mask : Int32
  fpr : RegPool
  mut fpr_wide_mask : Int32
  reconcile_scratch : FixedArray[Int32]
}

///|
fn location(ty : @native.ValueType, slot : Int32) -> Location {
  match ty {
    V128 => Vector(slot)
    GcRef64 => Root(slot)
    _ => Slot(slot)
  }
}

///|
fn native_slot_kind(ty : @native.ValueType) -> SlotKind {
  match ty {
    F32 => F32Slot
    F64 => F64Slot
    V128 => V128Slot
    GcRef64 => RefSlot
    _ => IntSlot
  }
}

///|
fn wasm_slot_kind(ty : @types.ValueType) -> SlotKind {
  match ty {
    I32 | I64 => IntSlot
    F32 => F32Slot
    F64 => F64Slot
    V128 => V128Slot
    _ => RefSlot
  }
}

///|
fn Location::slot(self : Location) -> Int32 {
  match self {
    Slot(i) | Vector(i) | Root(i) => i
    _ => abort("expected a frame location")
  }
}

///|
fn Asm::fp_mov(self : Asm, dst : Int32, src : Int32) -> Unit {
  if dst == src {
    return
  }
  if self.arm {
    self.a.emit_word(
      0x1e604000U | (src.reinterpret_as_uint() << 5) | dst.reinterpret_as_uint(),
    )
  } else {
    self.x.x86_emit_xmm(Movaps, dst, src)
  }
}

///|
fn CacheState::new(
  out : Asm,
  params : Array[@native.ValueType],
  locals : ReadOnlyArray[@types.ValueType],
  result_area : Bool,
  saved_gprs~ : Bool = false,
  scratch? : CompileScratch,
) -> CacheState {
  let mut total_slots = 1 + (if result_area { 1 } else { 0 })
  for ty in params {
    total_slots += if ty is V128 { 2 } else { 1 }
  }
  for ty in locals {
    total_slots += if ty is V128 { 2 } else { 1 }
  }
  let (slots, stack, homes, slot_kind, slot_reg, gpr, fpr, reconcile_scratch) = match
    scratch {
    Some(s) => {
      s.locals_buf.clear()
      s.stack_buf.clear()
      s.homes_buf.clear()
      if s.slot_kind_buf.length() < total_slots {
        let cap = (total_slots * 2).max(256)
        s.slot_kind_buf = FixedArray::make(cap, IntSlot)
        s.slot_reg_buf = FixedArray::make(cap, -1)
      }
      s.slot_kind_buf[0] = IntSlot
      for i in 0..<total_slots {
        s.slot_reg_buf[i] = -1
      }
      let gpr = if saved_gprs { s.saved_gpr_pool } else { s.gpr_pool }
      gpr.reset()
      s.fpr_pool.reset()
      (
        s.locals_buf,
        s.stack_buf,
        s.homes_buf,
        s.slot_kind_buf,
        s.slot_reg_buf,
        gpr,
        s.fpr_pool,
        s.reconcile_scratch,
      )
    }
    None =>
      (
        Array(capacity=1 + params.length() + locals.length()),
        [],
        [],
        FixedArray::make(total_slots, IntSlot),
        FixedArray::make(total_slots, -1),
        RegPool::gprs(out.arm, saved_gprs),
        RegPool::fprs(out.arm),
        FixedArray::make(12, -1),
      )
  }
  slots.push(Slot(0))
  let mut has_root_local = false
  let mut next = 1
  for ty in params {
    slots.push(location(ty, next))
    let k = native_slot_kind(ty)
    if k == RefSlot {
      has_root_local = true
    }
    slot_kind[next] = k
    if ty is V128 {
      slot_kind[next + 1] = k
      next += 2
    } else {
      next += 1
    }
  }
  for ty in locals {
    slots.push(location(value_kind(ty), next))
    let k = wasm_slot_kind(ty)
    if k == RefSlot {
      has_root_local = true
    }
    slot_kind[next] = k
    if ty is V128 {
      slot_kind[next + 1] = k
      next += 2
    } else {
      next += 1
    }
  }
  let single_slot_locals = next == slots.length()
  if result_area {
    slot_kind[next] = IntSlot
    next += 1
  }
  homes.push(next)
  let mut saved_gpr_mask = 0
  for reg in out.saved_regs {
    saved_gpr_mask = saved_gpr_mask | gpr.pin_bit(reg)
  }
  {
    out,
    direct_targets: if scratch is Some(s) {
      s.direct_targets
    } else {
      {}
    },
    base: next,
    locals: slots,
    single_slot_locals,
    has_root_local,
    stack,
    homes,
    peak: next,
    slot_kind,
    slot_reg,
    gpr,
    saved_gpr_mask,
    fpr,
    fpr_wide_mask: 0xfff,
    reconcile_scratch,
  }
}

///|
/// With no v128 parameters or locals, the decoded index gives the frame slot.
#inline
fn CacheState::local_slot(self : CacheState, index : Int32) -> Int32 {
  if self.single_slot_locals {
    index + 1
  } else {
    self.locals[index + 1].slot()
  }
}

///|
fn CacheState::next(self : CacheState) -> Int32 {
  self.homes[self.stack.length()]
}

///|
fn CacheState::push(self : CacheState, loc : Location) -> Unit {
  let end = self.next() + (if loc is Vector(_) { 2 } else { 1 })
  self.homes.push(end)
  self.stack.push(loc)
  self.peak = self.peak.max(end)
}

///|
fn CacheState::push_home(self : CacheState, ty : @native.ValueType) -> Unit {
  self.push(location(ty, self.next()))
}

///|
#inline
fn CacheState::set_fpr_wide(
  self : CacheState,
  pid : Int32,
  wide : Bool,
) -> Unit {
  if wide {
    self.fpr_wide_mask = self.fpr_wide_mask | (1 << pid)
  } else {
    self.fpr_wide_mask = self.fpr_wide_mask & (1 << pid).lnot()
  }
}

///|
#inline
fn CacheState::pool(self : CacheState, bank : RegBank) -> RegPool {
  if bank == FprBank {
    self.fpr
  } else {
    self.gpr
  }
}

///|
#inline
fn CacheState::bind_local_bank(
  self : CacheState,
  bank : RegBank,
  slot : Int32,
  pid : Int32,
  wide : Bool,
  dirty~ : Bool,
) -> Unit {
  if bank == FprBank {
    self.set_fpr_wide(pid, wide)
    self.fpr.bind_local(self.slot_reg, slot, pid, dirty~)
  } else {
    self.gpr.bind_local(self.slot_reg, slot, pid, dirty~)
  }
}

///|
#inline
fn CacheState::push_bank_reg(
  self : CacheState,
  bank : RegBank,
  phys : Int32,
  wide : Bool,
) -> Unit {
  if bank == FprBank {
    self.push(FloatReg(phys, wide))
  } else {
    self.push(Reg(phys))
  }
}

///|
#inline
fn CacheState::gpr_pin_mask(
  self : CacheState,
  r0 : Int32,
  r1~ : Int32 = -1,
) -> Int32 {
  self.gpr.pin_bit(r0) | self.gpr.pin_bit(r1)
}

///|
#inline
fn CacheState::fpr_pin_mask(
  self : CacheState,
  r0 : Int32,
  r1~ : Int32 = -1,
) -> Int32 {
  self.fpr.pin_bit(r0) | self.fpr.pin_bit(r1)
}

///|
#inline
fn RegPool::pick_clock_bit(self : RegPool, cand : Int32) -> Int32 {
  let hi = cand & (-1 << self.clock)
  (if hi != 0 { hi } else { cand }).ctz()
}

///|
#inline
fn RegPool::advance_clock(self : RegPool, pid : Int32) -> Unit {
  // Past the last register, pick_clock_bit wraps on an empty high mask.
  self.clock = pid + 1
}

///|
#inline
fn RegPool::pick_available(self : RegPool, candidates : Int32) -> Int32 {
  let non_loop = candidates & self.loop_mask.lnot()
  let mask = if non_loop != 0 { non_loop } else { candidates }
  let pid = self.pick_clock_bit(mask)
  self.advance_clock(pid)
  pid
}

///|
/// Prefer free registers, then clean locals, then dirty locals. A stack
/// operand or a pinned input rules out all three choices.
fn CacheState::alloc_pool(
  self : CacheState,
  pool : RegPool,
  pinned_mask~ : Int32 = 0,
  target_slot~ : SlotHint = no_slot_hint,
) -> Int32 {
  let avail = pool.all_mask & (pinned_mask | pool.stack_mask).lnot()
  let free = avail & pool.local_mask.lnot()
  // After a call a local's loop register is often free again. Reload or
  // produce its next value there to avoid a move at the backedge.
  if target_slot.is_some() {
    let mut preferred = pool.loop_mask & free
    while preferred != 0 {
      let pid = preferred.ctz()
      if pool.loop_owner[pid] == target_slot.slot() {
        return pid
      }
      preferred = preferred & (preferred - 1)
    }
  }
  if free != 0 {
    return pool.pick_available(free)
  }
  self.evict_for_register(pool, avail, pinned_mask)
}

///|
fn CacheState::evict_for_register(
  self : CacheState,
  pool : RegPool,
  avail : Int32,
  pinned_mask : Int32,
) -> Int32 {
  let bank = pool.bank
  if avail != 0 {
    let clean = avail & pool.dirty.lnot()
    if clean != 0 {
      let pid = pool.pick_available(clean)
      pool.detach_local(self.slot_reg, pid)
      return pid
    }
    let pid = pool.pick_available(avail)
    pool.evict_local(self.out, self.slot_reg, pid)
    return pid
  }
  for i in 0..<self.stack.length() {
    let reg = match (bank, self.stack[i]) {
      (GprBank, Reg(r)) | (FprBank, FloatReg(r, _)) => r
      _ => -1
    }
    if reg >= 0 {
      let pid = pool.to_pid[reg]
      if pid >= 0 && (pinned_mask & (1 << pid)) == 0 {
        self.spill(i)
        if !pool.on_stack(pid) {
          if pool.local_slot[pid] >= 0 {
            pool.evict_local(self.out, self.slot_reg, pid)
          }
          pool.advance_clock(pid)
          return pid
        }
      }
    }
  }
  abort("exhausted register pool")
}

///|
#inline
fn CacheState::alloc_gpr(self : CacheState, pinned_mask~ : Int32 = 0) -> Int32 {
  self.alloc_pool(self.gpr, pinned_mask~)
}

///|
fn CacheState::local_slot_of(self : CacheState, value : Location) -> Int32 {
  match value {
    Reg(r) => {
      let pid = self.gpr.to_pid[r]
      if pid >= 0 {
        self.gpr.local_slot[pid]
      } else {
        -1
      }
    }
    Slot(i) if i < self.base => i
    _ => -1
  }
}

///|
fn CacheState::resident_reg(self : CacheState, value : Location) -> Int32 {
  match value {
    Reg(r) => r
    Slot(i) if i < self.base && self.slot_kind[i] == IntSlot => {
      let pid = self.slot_reg[i]
      if pid >= 0 {
        self.gpr.regs[pid]
      } else {
        -1
      }
    }
    _ => -1
  }
}

///|
fn CacheState::read(self : CacheState, loc : Location, dst : Int32) -> Unit {
  match loc {
    Reg(r) => if r != dst { self.out.mov(dst, r) }
    Const(n) => self.out.imm(dst, n)
    FloatReg(r, wide) => self.out.fpr_to_gpr(dst, r, wide)
    Slot(i) if i < self.base && self.slot_reg[i] >= 0 => {
      let pid = self.slot_reg[i]
      if self.slot_kind[i] == IntSlot {
        let src = self.gpr.regs[pid]
        if src != dst {
          self.out.mov(dst, src)
        }
      } else {
        self.out.fpr_to_gpr(
          dst,
          self.fpr.regs[pid],
          self.slot_kind[i] == F64Slot,
        )
      }
    }
    Slot(i) | Root(i) => self.out.load(dst, self.out.sp, i * 8)
    Vector(i) => self.out.vector_slot(dst, i * 8, false)
  }
}

///|
fn CacheState::pop(self : CacheState) -> Location {
  // Avoid boxing Location in Some on every pop. Homes has one extra end slot.
  let last = self.stack.length() - 1
  let v = self.stack[last]
  self.stack.truncate(last)
  self.homes.truncate(last + 1)
  self.release_operand(v) |> ignore
  v
}

///|
/// Release the stack reference and return the integer register for reuse.
#inline
fn CacheState::release_operand(self : CacheState, v : Location) -> Int32 {
  match v {
    Reg(r) => {
      let pid = self.gpr.to_pid[r]
      if pid >= 0 {
        self.gpr.release(pid)
      }
      return pid
    }
    FloatReg(r, _) => {
      let pid = self.fpr.to_pid[r]
      if pid >= 0 {
        self.fpr.release(pid)
      }
    }
    _ => ()
  }
  -1
}

///|
fn CacheState::take(self : CacheState, dst : Int32) -> Unit {
  self.read(self.pop(), dst)
}

///|
fn CacheState::spill(self : CacheState, i : Int32) -> Unit {
  let home = self.homes[i]
  match self.stack[i] {
    Slot(j) | Root(j) | Vector(j) if j == home => return
    Vector(j) => {
      let scratch = if self.out.arm { 16 } else { 15 }
      self.out.vector_slot(scratch, j * 8, false)
      self.out.vector_slot(scratch, home * 8, true)
      self.stack[i] = Vector(home)
      return
    }
    Root(j) => {
      self.out.load(2, self.out.sp, j * 8)
      self.out.store(2, home * 8)
      self.stack[i] = Root(home)
      return
    }
    FloatReg(r, _) => {
      self.out.fp_slot(r, home * 8, true)
      let pid = self.fpr.to_pid[r]
      if pid >= 0 {
        self.fpr.release(pid)
      }
    }
    Reg(r) => {
      self.out.store(r, home * 8)
      let pid = self.gpr.to_pid[r]
      if pid >= 0 {
        self.gpr.release(pid)
      }
    }
    loc => {
      self.read(loc, 2)
      self.out.store(2, home * 8)
    }
  }
  self.stack[i] = Slot(home)
}

///|
fn CacheState::flush_all_locals(
  self : CacheState,
  keep_gprs~ : Int32 = 0,
) -> Unit {
  if ((self.gpr.local_mask & keep_gprs.lnot()) | self.fpr.local_mask) == 0 {
    return
  }
  self.gpr.flush_all(self.out, self.slot_reg, keep=keep_gprs)
  self.fpr.flush_all(self.out, self.slot_reg)
}

///|
fn CacheState::clear_locals(self : CacheState) -> Unit {
  if (self.gpr.local_mask | self.fpr.local_mask) == 0 {
    return
  }
  self.gpr.clear_all(self.slot_reg)
  self.fpr.clear_all(self.slot_reg)
}

///|
fn CacheState::sync(
  self : CacheState,
  keep_locals~ : Bool = false,
  count~ : Int32 = self.stack.length(),
) -> Unit {
  if !keep_locals {
    self.flush_all_locals()
  }
  for i in 0..<count {
    self.spill(i)
  }
}

///|
fn CacheState::seed_incoming_param(
  self : CacheState,
  bank : RegBank,
  slot : Int32,
  src_reg : Int32,
  wide : Bool,
  incoming_mask : Int32,
) -> Int32 {
  let next_mask = incoming_mask & (1 << src_reg).lnot()
  let pool = self.pool(bank)
  let direct_pid = pool.to_pid[src_reg]
  if direct_pid >= 0 && pool.is_free(direct_pid) {
    self.bind_local_bank(bank, slot, direct_pid, wide, dirty=true)
    return next_mask
  }
  for pid, phys in pool.regs {
    if pool.is_free(pid) && (next_mask & (1 << phys)) == 0 {
      self.out.bank_mov(bank, phys, src_reg)
      self.bind_local_bank(bank, slot, pid, wide, dirty=true)
      return next_mask
    }
  }
  self.out.bank_slot(bank, src_reg, slot * 8, true)
  next_mask
}

///|
fn CacheState::reserve_result(
  self : CacheState,
  pinned_mask~ : Int32 = 0,
  target_slot~ : SlotHint = no_slot_hint,
) -> Int32 {
  if target_slot.is_some() {
    let slot = target_slot.slot()
    if slot < self.base && self.slot_kind[slot] == IntSlot {
      let pid = self.slot_reg[slot]
      if pid >= 0 && !self.gpr.on_stack(pid) && (pinned_mask & (1 << pid)) == 0 {
        self.gpr.claim(pid)
        let r = self.gpr.regs[pid]
        self.push(Reg(r))
        return r
      }
    }
  }
  let pid = self.alloc_pool(self.gpr, pinned_mask~, target_slot~)
  self.gpr.claim(pid)
  let r = self.gpr.regs[pid]
  self.push(Reg(r))
  r
}

///|
fn CacheState::result(
  self : CacheState,
  target_slot~ : SlotHint = no_slot_hint,
) -> Unit {
  self.out.mov(self.reserve_result(target_slot~), 0)
}

///|
fn CacheState::int_select_x64_dst(
  self : CacheState,
  lhs : Location,
  rreg : Int32,
  target_slot~ : SlotHint = no_slot_hint,
) -> Int32 {
  let l_reg = self.resident_reg(lhs)
  let l_pid = if l_reg >= 0 { self.gpr.to_pid[l_reg] } else { -1 }
  if l_pid >= 0 && self.gpr.is_free(l_pid) && l_reg != rreg {
    self.gpr.claim(l_pid)
    self.push(Reg(l_reg))
    l_reg
  } else {
    let d = self.reserve_result(
      pinned_mask=self.gpr.pin_bit(rreg),
      target_slot~,
    )
    self.read(lhs, d)
    d
  }
}

///|
fn CacheState::float_select_x64_dst(
  self : CacheState,
  wide : Bool,
  lreg : Int32,
  rreg : Int32,
  target_slot~ : SlotHint = no_slot_hint,
) -> Int32 {
  let l_pid = self.fpr.to_pid[lreg]
  if l_pid >= 0 && self.fpr.is_free(l_pid) && lreg != rreg {
    self.fpr.claim(l_pid)
    self.set_fpr_wide(l_pid, wide)
    self.push(FloatReg(lreg, wide))
    lreg
  } else {
    let d = self.float_result(
      wide,
      pinned_mask=self.fpr.pin_bit(rreg),
      target_slot~,
    )
    self.out.fp_mov(d, lreg)
    d
  }
}

///|
fn CacheState::float_unary_inplace_x64_dst(
  self : CacheState,
  wide : Bool,
  sreg : Int32,
  target_slot~ : SlotHint = no_slot_hint,
) -> Int32 {
  let s_pid = self.fpr.to_pid[sreg]
  if s_pid >= 0 && self.fpr.is_free(s_pid) {
    self.fpr.claim(s_pid)
    self.set_fpr_wide(s_pid, wide)
    self.push(FloatReg(sreg, wide))
    sreg
  } else {
    let d = self.float_result(
      wide,
      pinned_mask=self.fpr.pin_bit(sreg),
      target_slot~,
    )
    self.out.fp_mov(d, sreg)
    d
  }
}

///|
fn CacheState::emit_zero_extend_32(
  self : CacheState,
  top : Location,
  target_slot~ : SlotHint = no_slot_hint,
) -> Unit {
  if top is Const(n) {
    self.push(Const(n & 0xffffffffL))
    return
  }
  let out = self.out
  if top is Reg(r) {
    let pid = self.gpr.to_pid[r]
    if pid >= 0 && self.gpr.is_free(pid) {
      self.gpr.claim(pid)
      self.push(Reg(r))
      out.mov(r, r, wide=false)
      return
    }
    let dst = self.reserve_result(pinned_mask=self.gpr.pin_bit(r), target_slot~)
    out.mov(dst, r, wide=false)
    return
  }
  let src = self.resident_reg(top)
  if src >= 0 {
    let dst = self.reserve_result(
      pinned_mask=self.gpr.pin_bit(src),
      target_slot~,
    )
    out.mov(dst, src, wide=false)
    return
  }
  let dst = self.reserve_result(target_slot~)
  match top {
    Slot(i) if !out.arm || i < 2048 =>
      if out.arm {
        out.arm_mem(0xb9400000U, dst, out.sp, i * 2)
      } else {
        out.x.x86_emit_mov_r32_m32(dst, out.sp, i * 8)
      }
    _ => {
      self.read(top, dst)
      out.mov(dst, dst, wide=false)
    }
  }
}

///|
fn CacheState::try_add_local_counter_imm(
  self : CacheState,
  local_index : Int32,
  subtract : Bool,
) -> Bool {
  let n = self.stack.length()
  guard n >= 2 && self.stack[n - 1] is Const(k) && k >= -4095L && k <= 4095L else {
    return false
  }
  let slot = self.local_slot(local_index)
  guard self.slot_kind[slot] == IntSlot else { return false }
  let pid = self.slot_reg[slot]
  guard pid >= 0 &&
    self.stack[n - 2] is Reg(r) &&
    r == self.gpr.regs[pid] &&
    self.gpr.extra_refs[pid] == 0 else {
    return false
  }
  ignore(self.pop())
  ignore(self.pop())
  if self.out.checked_local is Some((_, checked_slot, _)) &&
    checked_slot == slot {
    self.out.checked_local = None
  }
  self.gpr.dirty = self.gpr.dirty | (1 << pid)
  self.out.add_immediate(
    if subtract {
      -k.to_int()
    } else {
      k.to_int()
    },
    false,
    dst=r,
    flags=true,
  )
  true
}

///|
fn CacheState::reload_local_bank(
  self : CacheState,
  pool : RegPool,
  slot : Int32,
  wide : Bool,
) -> Unit {
  let bank = pool.bank
  // Prefer a saved GPR when the local area exceeds the register pool.
  // Leave small frames and loop assignments to the normal allocator.
  let saved = self.saved_gpr_mask & (pool.local_mask | pool.stack_mask).lnot()
  let new_pid = if saved != 0 &&
    bank == GprBank &&
    pool.loop_mask == 0 &&
    self.base - 1 > pool.regs.length() {
    pool.pick_available(saved)
  } else {
    self.alloc_pool(pool, target_slot=SlotHint(slot))
  }
  let phys = pool.regs[new_pid]
  self.out.bank_slot(bank, phys, slot * 8, false)
  // When a cached local is already an operand, leave the last scratch GPR
  // reusable after the read. Keep loop bindings for the backedge.
  let bit = 1 << new_pid
  if self.saved_gpr_mask == 0 ||
    bank != GprBank ||
    pool.loop_mask == 0 ||
    (pool.stack_mask & pool.local_mask) == 0 ||
    (pool.loop_mask & bit) != 0 ||
    (pool.local_mask | pool.stack_mask | bit) != pool.all_mask {
    self.bind_local_bank(bank, slot, new_pid, wide, dirty=false)
  }
  pool.claim(new_pid)
  self.push_bank_reg(bank, phys, wide)
}

///|
#inline
fn CacheState::push_local_reg(self : CacheState, pid : Int32) -> Unit {
  self.gpr.retain(pid)
  self.push(Reg(self.gpr.regs[pid]))
}

///|
#inline
fn CacheState::local_get(self : CacheState, index : Int32) -> Unit {
  let slot = self.local_slot(index)
  if slot > MAX_CACHEABLE_SLOT {
    self.push(self.locals[index + 1])
    return
  }
  let kind = self.slot_kind[slot]
  let pid = self.slot_reg[slot]
  if pid >= 0 {
    if kind == IntSlot {
      self.push_local_reg(pid)
    } else {
      self.fpr.retain(pid)
      self.push(FloatReg(self.fpr.regs[pid], kind == F64Slot))
    }
  } else if kind == IntSlot {
    self.reload_local_bank(self.gpr, slot, true)
  } else if kind == F32Slot || kind == F64Slot {
    self.reload_local_bank(self.fpr, slot, kind == F64Slot)
  } else {
    self.push(self.locals[index + 1])
  }
}

///|
fn CacheState::load_const_fpr(
  self : CacheState,
  dst_fpr : Int32,
  bits : Int64,
  wide : Bool,
) -> Unit {
  let out = self.out
  if bits == 0L {
    if out.arm {
      out.a.emit_word(
        (if wide { 0x9e6703e0U } else { 0x1e2703e0U }) |
        dst_fpr.reinterpret_as_uint(),
      )
    } else {
      out.x.x86_emit_xmm(Xorps, dst_fpr, dst_fpr)
    }
    return
  }
  out.imm(0, bits)
  out.gpr_to_fpr(dst_fpr, 0, wide)
}

///|
fn CacheState::write_cached_local(
  self : CacheState,
  pool : RegPool,
  slot : Int32,
  wide : Bool,
  keep : Bool,
  value : Location,
) -> Unit {
  let bank = pool.bank
  let old_pid = self.slot_reg[slot]
  let reg_val = match (bank, value) {
    (GprBank, Reg(r)) | (FprBank, FloatReg(r, _)) => r
    _ => -1
  }
  if reg_val >= 0 {
    let val_pid = pool.to_pid[reg_val]
    if val_pid >= 0 && val_pid == old_pid {
      if bank == FprBank {
        self.set_fpr_wide(val_pid, wide)
      }
      pool.dirty = pool.dirty | (1 << val_pid)
      if keep {
        pool.retain(val_pid)
        self.push_bank_reg(bank, reg_val, wide)
      }
      return
    }
    if old_pid >= 0 &&
      !pool.on_stack(old_pid) &&
      pool.loop_owner[old_pid] == slot {
      let dst_phys = pool.regs[old_pid]
      self.out.bank_mov(bank, dst_phys, reg_val)
      if bank == FprBank {
        self.set_fpr_wide(old_pid, wide)
      }
      pool.dirty = pool.dirty | (1 << old_pid)
      if keep {
        pool.claim(old_pid)
        self.push_bank_reg(bank, dst_phys, wide)
      }
      return
    }
    if val_pid >= 0 && pool.is_free(val_pid) {
      if old_pid >= 0 {
        pool.detach_local(self.slot_reg, old_pid)
      }
      self.bind_local_bank(bank, slot, val_pid, wide, dirty=true)
      if keep {
        pool.claim(val_pid)
        self.push_bank_reg(bank, reg_val, wide)
      }
      return
    }
    let dst_pid = if old_pid >= 0 && !pool.on_stack(old_pid) {
      old_pid
    } else {
      if old_pid >= 0 {
        pool.detach_local(self.slot_reg, old_pid)
      }
      let p = self.alloc_pool(pool, pinned_mask=pool.pin_bit(reg_val))
      self.bind_local_bank(bank, slot, p, wide, dirty=true)
      p
    }
    let dst_phys = pool.regs[dst_pid]
    self.out.bank_mov(bank, dst_phys, reg_val)
    if bank == FprBank {
      self.set_fpr_wide(dst_pid, wide)
    }
    pool.dirty = pool.dirty | (1 << dst_pid)
    if keep {
      pool.claim(dst_pid)
      self.push_bank_reg(bank, dst_phys, wide)
    }
    return
  }

  let dst_pid = if old_pid >= 0 && !pool.on_stack(old_pid) {
    old_pid
  } else {
    if old_pid >= 0 {
      pool.detach_local(self.slot_reg, old_pid)
    }
    let p = self.alloc_pool(pool)
    self.bind_local_bank(bank, slot, p, wide, dirty=true)
    p
  }
  let dst_phys = pool.regs[dst_pid]
  if bank == FprBank {
    match value {
      Const(bits) => self.load_const_fpr(dst_phys, bits, wide)
      Slot(s) => self.out.fp_slot(dst_phys, s * 8, false)
      _ => {
        self.read(value, 0)
        self.out.gpr_to_fpr(dst_phys, 0, wide)
      }
    }
    self.set_fpr_wide(dst_pid, wide)
  } else {
    self.read(value, dst_phys)
  }
  pool.dirty = pool.dirty | (1 << dst_pid)
  if keep {
    pool.claim(dst_pid)
    self.push_bank_reg(bank, dst_phys, wide)
  }
}

///|
#inline
fn CacheState::invalidate_checked_local(
  self : CacheState,
  slot : Int32,
) -> Unit {
  if self.out.checked_local is Some((_, checked_slot, _)) &&
    checked_slot == slot {
    self.out.checked_local = None
  }
}

///|
fn CacheState::write_local(
  self : CacheState,
  index : Int32,
  keep : Bool,
) -> Unit {
  let slot = self.local_slot(index)
  self.invalidate_checked_local(slot)
  let kind = self.slot_kind[slot]
  if slot <= MAX_CACHEABLE_SLOT && kind == IntSlot {
    self.write_cached_local(self.gpr, slot, true, keep, self.pop())
    return
  }
  if slot <= MAX_CACHEABLE_SLOT && (kind == F32Slot || kind == F64Slot) {
    self.write_cached_local(self.fpr, slot, kind == F64Slot, keep, self.pop())
    return
  }

  let value = self.pop()
  self.spill_aliases(slot)
  if value is Vector(_) {
    self.read(value, 0)
    self.out.vector_slot(0, slot * 8, true)
  } else if value is Reg(r) {
    self.out.store(r, slot * 8)
  } else if value is FloatReg(r, _) {
    self.out.fp_slot(r, slot * 8, true)
  } else {
    self.read(value, 0)
    self.out.store(0, slot * 8)
  }
  if keep {
    self.push(self.locals[index + 1])
  }
}

///|
fn is_commutative_binary(op : Binary) -> Bool {
  op is (Add | Mul | And | Or | Xor)
}

///|
#inline
fn CacheState::binary_target(
  self : CacheState,
  target_slot : SlotHint,
) -> Int32 {
  if target_slot.is_some() &&
    target_slot.slot() < self.base &&
    self.slot_kind[target_slot.slot()] == IntSlot {
    self.slot_reg[target_slot.slot()]
  } else {
    -1
  }
}

///|
priv enum ImmediateResult {
  StackResult
  SetResult
  TeeResult
}

///|
/// A fused local.get borrows its register without taking a stack reference.
/// Pin it through allocation. A following local write can bind the result
/// directly. With a stacked left operand, reuse its one-word home.
fn CacheState::binary_const(
  self : CacheState,
  operation : Binary,
  wide : Bool,
  value : Int64,
  target_slot : SlotHint,
  cached_pid~ : Int32 = -1,
  result~ : ImmediateResult = StackResult,
) -> Unit {
  let mut op = operation
  let mut k = value
  if op is Mul {
    let bits = if wide { k } else { k & 0xffffffffL }
    if bits.popcnt() == 1 {
      op = Shl
      k = bits.ctz().to_int64()
    }
  }
  let top = self.stack.length() - 1
  let lhs_pid = if cached_pid >= 0 {
    cached_pid
  } else {
    self.release_operand(self.stack[top])
  }
  let tgt_pid = self.binary_target(target_slot)
  let dst_pid = if lhs_pid >= 0 && self.gpr.is_free(lhs_pid) {
    lhs_pid
  } else if tgt_pid >= 0 && !self.gpr.on_stack(tgt_pid) {
    tgt_pid
  } else {
    let pin = if lhs_pid >= 0 { 1 << lhs_pid } else { 0 }
    self.alloc_gpr(pinned_mask=pin)
  }
  let dst = self.gpr.regs[dst_pid]
  let left = if cached_pid >= 0 {
    if result is StackResult {
      self.gpr.claim(dst_pid)
      self.push(Reg(dst))
    } else {
      let slot = target_slot.slot()
      self.invalidate_checked_local(slot)
      // The input is still bound, so dst_pid is either the target's own
      // register or a free one. Binding it cannot emit a move.
      self.write_cached_local(
        self.gpr,
        slot,
        true,
        result is TeeResult,
        Reg(dst),
      )
    }
    self.gpr.regs[cached_pid]
  } else {
    self.gpr.claim(dst_pid)
    let lhs = self.stack[top]
    self.stack[top] = Reg(dst)
    self.read_reg(lhs, dst)
  }
  if self.out.arm {
    if !self.out.binary_immediate(op, wide, dst, left, k) {
      self.out.imm(1, k)
      self.out.binary(op, wide, dst~, left~)
    }
  } else {
    if op is Mul && (!wide || k == k.to_int().to_int64()) {
      self.out.x.x86_emit_imul_imm(
        if wide {
          R64
        } else {
          R32
        },
        dst,
        left,
        k.to_int(),
      )
      return
    }
    if left != dst &&
      (op is Add || op is Sub) &&
      k >= -2147483647L &&
      k <= 2147483647L {
      let delta = if op is Add { k.to_int() } else { -k.to_int() }
      self.out.x.x86_emit_lea_disp(
        if wide {
          R64
        } else {
          R32
        },
        dst,
        left,
        delta,
      )
      return
    }
    if left != dst {
      self.out.mov(dst, left)
    }
    if !self.out.binary_immediate(op, wide, dst, dst, k) {
      self.out.imm(1, k)
      self.out.binary(op, wide, dst~)
    }
  }
}

///|
fn CacheState::binary(
  self : CacheState,
  operation : Binary,
  wide : Bool,
  target_slot~ : SlotHint,
) -> Unit {
  let mut op = operation
  let mut rhs = self.pop()
  // Work at the Wasm width, including the unsigned high bit. Zero and
  // signed divisors must keep their trap and rounding semantics.
  if rhs is Const(k) && op is Div(false, _) {
    let bits = if wide { k } else { k & 0xffffffffL }
    if bits.popcnt() == 1 {
      if op is Div(false, true) {
        op = And
        rhs = Const(bits - 1L)
      } else {
        op = Shr
        rhs = Const(bits.ctz().to_int64())
      }
    }
  }
  if op is Div(_, _) {
    self.take(0)
    self.read(rhs, 1)
    self.out.binary(op, wide)
    self.result(target_slot~)
    return
  }
  if rhs is Const(k) {
    return self.binary_const(op, wide, k, target_slot)
  }
  // An integer result occupies the left operand's one-word home. Release
  // its register now and keep it pinned during allocation until read.
  let top = self.stack.length() - 1
  let lhs = self.stack[top]
  let lhs_pid = self.release_operand(lhs)
  let rhs_pid = if rhs is Reg(r) { self.gpr.to_pid[r] } else { -1 }
  let tgt_pid = self.binary_target(target_slot)

  if self.out.arm {
    let dst_pid = if tgt_pid >= 0 &&
      !self.gpr.on_stack(tgt_pid) &&
      !(op is Rol && rhs_pid == tgt_pid) {
      tgt_pid
    } else if lhs_pid >= 0 && self.gpr.is_free(lhs_pid) {
      lhs_pid
    } else if rhs_pid >= 0 && self.gpr.is_free(rhs_pid) && !(op is Rol) {
      rhs_pid
    } else {
      let pin = (if lhs_pid >= 0 { 1 << lhs_pid } else { 0 }) |
        (if rhs_pid >= 0 { 1 << rhs_pid } else { 0 })
      self.alloc_gpr(pinned_mask=pin)
    }
    let left = self.read_reg(lhs, 0)
    let src = if op is Rol {
      self.read(rhs, 1)
      1
    } else {
      self.read_reg(rhs, 1)
    }
    self.gpr.claim(dst_pid)
    let dst = self.gpr.regs[dst_pid]
    self.stack[top] = Reg(dst)
    self.out.binary(op, wide, dst~, left~, src~)
  } else {
    let can_overwrite_lhs = lhs_pid >= 0 &&
      (
        self.gpr.is_free(lhs_pid) ||
        (
          lhs_pid == tgt_pid &&
          !self.gpr.on_stack(lhs_pid) &&
          rhs_pid != lhs_pid
        )
      )
    let can_overwrite_rhs = is_commutative_binary(op) &&
      rhs_pid >= 0 &&
      (
        self.gpr.is_free(rhs_pid) ||
        (
          rhs_pid == tgt_pid &&
          !self.gpr.on_stack(rhs_pid) &&
          lhs_pid != rhs_pid
        )
      )
    if !can_overwrite_lhs && can_overwrite_rhs {
      let dst = self.gpr.regs[rhs_pid]
      let src = self.read_reg(lhs, 1)
      self.gpr.claim(rhs_pid)
      self.stack[top] = Reg(dst)
      self.out.binary(op, wide, dst~, src~)
      return
    }
    let dst_pid = if can_overwrite_lhs {
      lhs_pid
    } else if tgt_pid >= 0 && !self.gpr.on_stack(tgt_pid) && rhs_pid != tgt_pid {
      tgt_pid
    } else {
      let pin = (if lhs_pid >= 0 { 1 << lhs_pid } else { 0 }) |
        (if rhs_pid >= 0 { 1 << rhs_pid } else { 0 })
      self.alloc_gpr(pinned_mask=pin)
    }
    let dst = self.gpr.regs[dst_pid]
    let src = if op is (Add | Sub | Mul | And | Or | Xor) &&
      !(rhs is Reg(r) && r == dst) {
      self.read_reg(rhs, 1)
    } else {
      self.read(rhs, 1)
      1
    }
    self.read(lhs, dst)
    self.gpr.claim(dst_pid)
    self.stack[top] = Reg(dst)
    self.out.binary(op, wide, dst~, src~)
  }
}

///|
fn CacheState::transfer(self : CacheState, base : Int32, n : Int32) -> Unit {
  let first = self.stack.length() - n
  if first == base {
    return
  }
  let src = self.homes[first]
  let dst = self.homes[base]
  for i in 0..<(self.next() - src) {
    self.out.load(0, self.out.sp, (src + i) * 8)
    self.out.store(0, (dst + i) * 8)
  }
}

///|
fn CacheState::truncate(self : CacheState, base : Int32) -> Unit {
  if self.stack.length() <= base {
    return
  }
  for i in base..<self.stack.length() {
    self.release_operand(self.stack[i]) |> ignore
  }
  self.stack.truncate(base)
  self.homes.truncate(base + 1)
}

///|
fn CacheState::restore_stack_only(
  self : CacheState,
  base : Int32,
  types : ArrayView[@native.ValueType],
) -> Unit {
  self.truncate(base)
  for ty in types {
    self.push_home(ty)
  }
}

///|
fn CacheState::restore(
  self : CacheState,
  base : Int32,
  types : ArrayView[@native.ValueType],
) -> Unit {
  self.clear_locals()
  self.restore_stack_only(base, types)
}

///|
fn CacheState::root_result(self : CacheState) -> Unit {
  self.out.store(0, self.next() * 8)
  self.push_home(GcRef64)
}

///|
fn CacheState::spill_aliases(self : CacheState, dst : Int32) -> Unit {
  if self.out.checked_local is Some((_, slot, _)) && slot == dst {
    self.out.checked_local = None
  }
  for i, loc in self.stack {
    if loc is (Slot(_) | Root(_) | Vector(_)) && loc.slot() == dst {
      self.spill(i)
    }
  }
}

///|
#inline
fn LocalCacheSnapshot::bank_mask(
  self : LocalCacheSnapshot,
  bank : RegBank,
) -> Int32 {
  if bank == FprBank {
    self.fpr_mask
  } else {
    self.gpr_mask
  }
}

///|
#inline
fn LocalCacheSnapshot::bank_slot(
  self : LocalCacheSnapshot,
  bank : RegBank,
  pid : Int32,
) -> Int32 {
  if bank == FprBank {
    self.fpr_slot(pid)
  } else {
    self.gpr_slot(pid)
  }
}

///|
#inline
fn LocalCacheSnapshot::bank_dirty(
  self : LocalCacheSnapshot,
  bank : RegBank,
) -> Int32 {
  if bank == FprBank {
    self.fpr_dirty
  } else {
    self.gpr_dirty
  }
}

///|
fn CacheState::snapshot_locals(self : CacheState) -> LocalCacheSnapshot {
  if (self.gpr.local_mask | self.fpr.local_mask) == 0 {
    return empty_locals_snapshot()
  }
  let g = self.gpr.local_slot
  let (g0, g1, g2) = if self.gpr.local_mask == 0 {
    (-1L, -1L, -1L)
  } else {
    (
      pack_slots4(g[0], g[1], g[2], g[3]),
      pack_slots4(g[4], g[5], g[6], g[7]),
      pack_slots4(g[8], g[9], g[10], g[11]),
    )
  }
  let f = self.fpr.local_slot
  let (f0, f1, f2) = if self.fpr.local_mask == 0 {
    (-1L, -1L, -1L)
  } else {
    (
      pack_slots4(f[0], f[1], f[2], f[3]),
      pack_slots4(f[4], f[5], f[6], f[7]),
      pack_slots4(f[8], f[9], f[10], f[11]),
    )
  }
  {
    g0,
    g1,
    g2,
    f0,
    f1,
    f2,
    gpr_mask: self.gpr.local_mask,
    fpr_mask: self.fpr.local_mask,
    gpr_dirty: self.gpr.dirty,
    fpr_dirty: self.fpr.dirty,
    fpr_wide_mask: self.fpr_wide_mask,
  }
}

///|
fn CacheState::restore_pool_snapshot(
  self : CacheState,
  pool : RegPool,
  snap : LocalCacheSnapshot,
) -> Unit {
  let bank = pool.bank
  let mask = snap.bank_mask(bank)
  let mut remaining = mask | pool.local_mask
  let (w0, w1, w2) = if bank == GprBank {
    (snap.g0, snap.g1, snap.g2)
  } else {
    (snap.f0, snap.f1, snap.f2)
  }
  while remaining != 0 {
    let pid = remaining.ctz()
    remaining = remaining & (remaining - 1)
    // A forward join can discard a binding without repacking the slots.
    let slot = if (mask & (1 << pid)) != 0 {
      unpack_slot12(w0, w1, w2, pid)
    } else {
      -1
    }
    let old = pool.local_slot[pid]
    if old == slot {
      continue
    }
    // A preceding register may already have claimed the old slot in a swap.
    if old >= 0 && self.slot_reg[old] == pid {
      self.slot_reg[old] = -1
    }
    pool.local_slot[pid] = slot
    if slot >= 0 {
      self.slot_reg[slot] = pid
    }
  }
  pool.local_mask = mask
  pool.dirty = snap.bank_dirty(bank)
  if bank == FprBank {
    self.fpr_wide_mask = (self.fpr_wide_mask & mask.lnot()) |
      (snap.fpr_wide_mask & mask)
  }
}

///|
fn CacheState::restore_locals_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  if (self.gpr.local_mask | snap.gpr_mask) != 0 {
    self.restore_pool_snapshot(self.gpr, snap)
  }
  if (self.fpr.local_mask | snap.fpr_mask) != 0 {
    self.restore_pool_snapshot(self.fpr, snap)
  }
}

///|
#inline
fn CacheState::matches_locals_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Bool {
  if self.gpr.dirty != snap.gpr_dirty ||
    self.fpr.dirty != snap.fpr_dirty ||
    self.gpr.local_mask != snap.gpr_mask ||
    self.fpr.local_mask != snap.fpr_mask {
    return false
  }
  let cur = self.snapshot_locals()
  cur.g0 == snap.g0 &&
  cur.g1 == snap.g1 &&
  cur.g2 == snap.g2 &&
  cur.f0 == snap.f0 &&
  cur.f1 == snap.f1 &&
  cur.f2 == snap.f2
}

///|
/// Emit cycle-safe, flag-preserving register moves (using register 0 of the
/// corresponding GPR/FPR bank to break cycles) for `scratch[dst] = src`.
fn Asm::resolve_reg_moves(
  self : Asm,
  bank : RegBank,
  regs : ReadOnlyArray[Int32],
  scratch : FixedArray[Int32],
  destinations : Int32,
  sources : Int32,
) -> Unit {
  // Each cached local has one register in each snapshot. Once we move it,
  // its source is free. Keep the ascending pass order for independent chains.
  let mut pending = destinations
  let mut needed = sources
  while (pending & needed.lnot()) != 0 {
    let mut pass = pending
    while pass != 0 {
      let dst = pass.ctz()
      pass = pass & (pass - 1)
      if (needed & (1 << dst)) == 0 {
        let src = scratch[dst]
        self.bank_mov(bank, regs[dst], regs[src])
        pending = pending & (1 << dst).lnot()
        needed = needed & (1 << src).lnot()
      }
    }
  }
  while pending != 0 {
    let start = pending.ctz()
    self.bank_mov(bank, 0, regs[start])
    let mut cur = start
    while scratch[cur] != start {
      let next = scratch[cur]
      self.bank_mov(bank, regs[cur], regs[next])
      pending = pending & (1 << cur).lnot()
      cur = next
    }
    self.bank_mov(bank, regs[cur], 0)
    pending = pending & (1 << cur).lnot()
  }
}

///|
fn CacheState::reconcile_pool_to(
  self : CacheState,
  pool : RegPool,
  target : LocalCacheSnapshot,
  forward : Bool,
  dead_slots : UInt64,
) -> Int32 {
  let bank = pool.bank
  let mut targets = target.bank_mask(bank)
  let (w0, w1, w2) = if bank == GprBank {
    (target.g0, target.g1, target.g2)
  } else {
    (target.f0, target.f1, target.f2)
  }
  let out = self.out
  // Look up each target local's current register once. A dirty value can
  // stay off the stack even when the target keeps it in a different register.
  let mut stores = pool.dirty
  let mut loads = 0
  let scratch = self.reconcile_scratch
  let mut destinations = 0
  let mut sources = 0
  let target_dirty = target.bank_dirty(bank)
  // A forward edge can omit missing clean bindings except for loop
  // registers. Backedges must recreate the entire header snapshot.
  let required = if forward { target_dirty | pool.loop_mask } else { -1 }
  let mut dropped = 0
  while targets != 0 {
    let dst_pid = targets.ctz()
    targets = targets & (targets - 1)
    let slot = unpack_slot12(w0, w1, w2, dst_pid)
    let cur_pid = self.slot_reg[slot]
    if cur_pid < 0 {
      let bit = 1 << dst_pid
      if (required & bit) == 0 ||
        (slot < 64 && (dead_slots & (1UL << slot)) != 0UL) {
        dropped = dropped | bit
      } else {
        // Reloads and moves have disjoint destinations. Save the slot
        // until stores and moves have consumed the old register value.
        scratch[dst_pid] = slot
        loads = loads | bit
      }
      continue
    }
    if (target_dirty & (1 << dst_pid)) != 0 {
      stores = stores & (1 << cur_pid).lnot()
    }
    if cur_pid != dst_pid {
      scratch[dst_pid] = cur_pid
      destinations = destinations | (1 << dst_pid)
      sources = sources | (1 << cur_pid)
    }
  }
  while stores != 0 {
    let pid = stores.ctz()
    stores = stores & (stores - 1)
    let slot = pool.local_slot[pid]
    if slot >= 64 || (dead_slots & (1UL << slot)) == 0UL {
      out.bank_slot(bank, pool.regs[pid], slot * 8, true)
    }
  }
  if destinations != 0 {
    out.resolve_reg_moves(bank, pool.regs, scratch, destinations, sources)
  }
  while loads != 0 {
    let pid = loads.ctz()
    loads = loads & (loads - 1)
    out.bank_slot(bank, pool.regs[pid], scratch[pid] * 8, false)
  }
  dropped
}

///|
/// Drop missing clean or dead bindings from subsequent forward edges.
fn CacheState::reconcile_locals_to(
  self : CacheState,
  target : LocalCacheSnapshot,
  forward~ : Bool = false,
  dead_slots~ : UInt64 = 0UL,
) -> LocalCacheSnapshot? {
  let g = if (self.gpr.local_mask | target.gpr_mask) != 0 {
    self.reconcile_pool_to(self.gpr, target, forward, dead_slots)
  } else {
    0
  }
  let f = if (self.fpr.local_mask | target.fpr_mask) != 0 {
    self.reconcile_pool_to(self.fpr, target, forward, dead_slots)
  } else {
    0
  }
  if (g | f) == 0 {
    None
  } else {
    Some({
      ..target,
      gpr_dirty: target.gpr_dirty & g.lnot(),
      fpr_dirty: target.fpr_dirty & f.lnot(),
      gpr_mask: target.gpr_mask & g.lnot(),
      fpr_mask: target.fpr_mask & f.lnot(),
    })
  }
}

///|
fn CacheState::spill_dirty_pool_snapshot(
  self : CacheState,
  bank : RegBank,
  snap : LocalCacheSnapshot,
) -> Unit {
  let dirty = snap.bank_dirty(bank)
  if dirty == 0 {
    return
  }
  let regs = self.pool(bank).regs
  for pid in 0..<regs.length() {
    let slot = snap.bank_slot(bank, pid)
    if slot >= 0 && (dirty & (1 << pid)) != 0 {
      self.out.bank_slot(bank, regs[pid], slot * 8, true)
    }
  }
}

///|
fn CacheState::spill_dirty_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  self.spill_dirty_pool_snapshot(GprBank, snap)
  self.spill_dirty_pool_snapshot(FprBank, snap)
}

///|
fn CacheState::reload_pool_snapshot(
  self : CacheState,
  bank : RegBank,
  snap : LocalCacheSnapshot,
) -> Unit {
  let mut mask = snap.bank_mask(bank)
  let regs = self.pool(bank).regs
  while mask != 0 {
    let pid = mask.ctz()
    mask = mask & (mask - 1)
    self.out.bank_slot(bank, regs[pid], snap.bank_slot(bank, pid) * 8, false)
  }
}

///|
fn CacheState::reload_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  self.reload_pool_snapshot(GprBank, snap)
  self.reload_pool_snapshot(FprBank, snap)
}

///|
fn CacheState::clear_loop_affinity(self : CacheState) -> Unit {
  self.gpr.loop_mask = 0
  self.fpr.loop_mask = 0
  for i in 0..<12 {
    self.gpr.loop_owner[i] = -1
    self.fpr.loop_owner[i] = -1
  }
}

///|
fn CacheState::apply_pool_loop_affinity(
  self : CacheState,
  bank : RegBank,
  snap : LocalCacheSnapshot,
) -> Unit {
  let pool = self.pool(bank)
  pool.loop_mask = snap.bank_mask(bank)
  for pid in 0..<pool.regs.length() {
    pool.loop_owner[pid] = snap.bank_slot(bank, pid)
  }
}

///|
fn CacheState::apply_loop_affinity(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  self.apply_pool_loop_affinity(GprBank, snap)
  self.apply_pool_loop_affinity(FprBank, snap)
}

///|
fn CacheState::preseed_loop_pool(
  self : CacheState,
  bank : RegBank,
  seed : LoopSeedSet,
) -> Unit {
  if seed.len == 0 {
    return
  }
  let pool = self.pool(bank)
  let mut cur_regs = pool.local_mask.popcnt()
  let mut needed_new = 0
  for idx in 0..<seed.len {
    if self.slot_reg[seed.slots[idx]] < 0 {
      needed_new += 1
    }
  }
  // Leave room for two inputs and a result when filling a saved GPR
  // pool. Avoid an extra writeback if the loop already has its locals
  // and at least one scratch register.
  let reserve = if bank == GprBank &&
    self.saved_gpr_mask != 0 &&
    (needed_new != 0 || cur_regs == pool.regs.length()) {
    3
  } else {
    2
  }
  let max_regs = (pool.regs.length() - reserve).max(2)
  if cur_regs + needed_new > max_regs {
    let mut m = pool.local_mask
    while m != 0 && (cur_regs + needed_new > max_regs || cur_regs > max_regs) {
      let pid = m.ctz()
      m = m & (m - 1)
      if !seed.contains(pool.local_slot[pid]) {
        pool.evict_local(self.out, self.slot_reg, pid)
        cur_regs -= 1
      }
    }
  }
  for idx in 0..<seed.len {
    let slot = seed.slots[idx]
    let written = (seed.written_mask & (1 << idx)) != 0
    let wide = bank == GprBank || self.slot_kind[slot] == F64Slot
    let cur_pid = self.slot_reg[slot]
    if cur_pid >= 0 {
      if bank == FprBank {
        self.set_fpr_wide(cur_pid, wide)
      }
      if written {
        pool.dirty = pool.dirty | (1 << cur_pid)
      }
    } else if cur_regs < max_regs {
      let free = pool.all_mask & (pool.stack_mask | pool.local_mask).lnot()
      if free != 0 {
        let free_pid = free.ctz()
        self.out.bank_slot(bank, pool.regs[free_pid], slot * 8, false)
        self.bind_local_bank(bank, slot, free_pid, wide, dirty=written)
        cur_regs += 1
      }
    }
  }
}
