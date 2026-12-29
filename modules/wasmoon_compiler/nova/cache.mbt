///|
priv enum Location {
  Const(Int64)
  Reg(Int32)
  FloatReg(Int32, Bool)
  Slot(Int32)
  Vector(Int32)
  Root(Int32)
}

///|
/// Unboxed 44-byte snapshot of local-to-register residency across up to 12 GPRs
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
#inline
fn LocalCacheSnapshot::fpr_is_wide(
  self : LocalCacheSnapshot,
  pid : Int32,
) -> Bool {
  (self.fpr_wide_mask & (1 << pid)) != 0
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
    gpr_dirty: 0,
    fpr_dirty: 0,
    fpr_wide_mask: 0xfff,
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
  mut regs : ReadOnlyArray[Int32]
  mut to_pid : ReadOnlyArray[Int32]
  mut all_mask : Int32
  use_count : FixedArray[Int32]
  local_slot : FixedArray[Int32]
  mut used_mask : Int32
  mut local_mask : Int32
  mut dirty : Int32
  mut clock : Int32
  loop_owner : FixedArray[Int32]
  mut loop_mask : Int32
}

///|
fn RegPool::new(
  regs~ : ReadOnlyArray[Int32] = arm64_gpr_pool,
  to_pid~ : ReadOnlyArray[Int32] = arm64_gpr_to_pid_map,
) -> RegPool {
  {
    regs,
    to_pid,
    all_mask: (1 << regs.length()) - 1,
    use_count: FixedArray::make(12, 0),
    local_slot: FixedArray::make(12, -1),
    used_mask: 0,
    local_mask: 0,
    dirty: 0,
    clock: 0,
    loop_owner: FixedArray::make(12, -1),
    loop_mask: 0,
  }
}

///|
fn RegPool::reset(
  self : RegPool,
  regs : ReadOnlyArray[Int32],
  to_pid : ReadOnlyArray[Int32],
) -> Unit {
  self.regs = regs
  self.to_pid = to_pid
  self.all_mask = (1 << regs.length()) - 1
  for i in 0..<12 {
    self.use_count[i] = 0
    self.local_slot[i] = -1
    self.loop_owner[i] = -1
  }
  self.used_mask = 0
  self.local_mask = 0
  self.dirty = 0
  self.clock = 0
  self.loop_mask = 0
}

///|
#inline
fn RegPool::inc(self : RegPool, pid : Int32) -> Unit {
  self.use_count[pid] += 1
  self.used_mask = self.used_mask | (1 << pid)
}

///|
#inline
fn RegPool::dec(self : RegPool, pid : Int32) -> Unit {
  let u = self.use_count[pid] - 1
  self.use_count[pid] = u
  if u == 0 {
    self.used_mask = self.used_mask & (1 << pid).lnot()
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
  self.inc(pid)
  if dirty {
    self.dirty = self.dirty | bit
  } else {
    self.dirty = self.dirty & bit.lnot()
  }
}

///|
#inline
fn RegPool::detach_local(
  self : RegPool,
  slot_reg : FixedArray[Int32],
  pid : Int32,
) -> Unit {
  let slot = self.local_slot[pid]
  if slot >= 0 {
    let mask = (1 << pid).lnot()
    slot_reg[slot] = -1
    self.local_slot[pid] = -1
    self.local_mask = self.local_mask & mask
    self.dirty = self.dirty & mask
    self.dec(pid)
  }
}

///|
/// Locals occupy slots 1..base, operands above them. A validated body
/// determines the width of each operation. Refcounted GPR and FPR pools
/// cache arbitrary local slots as well as in-flight expression operands.
priv struct CacheState {
  out : Asm
  base : Int32
  locals : Array[Location]
  stack : Array[Location]
  // Prefix sum of operand widths, in words. The last item is the next home.
  homes : Array[Int32]
  mut peak : Int32
  slot_kind : FixedArray[SlotKind]
  slot_reg : FixedArray[Int32]
  gpr : RegPool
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
  extra_x64_gprs~ : Bool = false,
  scratch? : CompileScratch,
) -> CacheState {
  let mut total_slots = 1 + (if result_area { 1 } else { 0 })
  for ty in params {
    total_slots += if ty is V128 { 2 } else { 1 }
  }
  for ty in locals {
    total_slots += if ty is V128 { 2 } else { 1 }
  }
  let (gpr_regs, gpr_to_pid) = if out.arm {
    (arm64_gpr_pool, arm64_gpr_to_pid_map)
  } else if extra_x64_gprs {
    (x64_gpr_pool_extended, x64_gpr_ext_to_pid_map)
  } else {
    (x64_gpr_pool_base, x64_gpr_base_to_pid_map)
  }
  let (fpr_regs, fpr_to_pid) = if out.arm {
    (arm64_fpr_pool, arm64_fpr_to_pid_map)
  } else {
    (x64_fpr_pool, x64_fpr_to_pid_map)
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
      s.gpr_pool.reset(gpr_regs, gpr_to_pid)
      s.fpr_pool.reset(fpr_regs, fpr_to_pid)
      (
        s.locals_buf,
        s.stack_buf,
        s.homes_buf,
        s.slot_kind_buf,
        s.slot_reg_buf,
        s.gpr_pool,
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
        RegPool::new(regs=gpr_regs, to_pid=gpr_to_pid),
        RegPool::new(regs=fpr_regs, to_pid=fpr_to_pid),
        FixedArray::make(12, -1),
      )
  }
  slots.push(Slot(0))
  let mut next = 1
  for ty in params {
    slots.push(location(ty, next))
    let k = native_slot_kind(ty)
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
    slot_kind[next] = k
    if ty is V128 {
      slot_kind[next + 1] = k
      next += 2
    } else {
      next += 1
    }
  }
  if result_area {
    slot_kind[next] = IntSlot
    next += 1
  }
  homes.push(next)
  {
    out,
    base: next,
    locals: slots,
    stack,
    homes,
    peak: next,
    slot_kind,
    slot_reg,
    gpr,
    fpr,
    fpr_wide_mask: 0xfff,
    reconcile_scratch,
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
fn CacheState::bind_local_gpr(
  self : CacheState,
  slot : Int32,
  pid : Int32,
  dirty~ : Bool,
) -> Unit {
  self.gpr.bind_local(self.slot_reg, slot, pid, dirty~)
}

///|
#inline
fn CacheState::detach_local_gpr(self : CacheState, pid : Int32) -> Unit {
  self.gpr.detach_local(self.slot_reg, pid)
}

///|
fn CacheState::evict_local_gpr(self : CacheState, pid : Int32) -> Unit {
  let slot = self.gpr.local_slot[pid]
  if slot >= 0 {
    if (self.gpr.dirty & (1 << pid)) != 0 {
      self.out.store(self.gpr.regs[pid], slot * 8)
    }
    self.detach_local_gpr(pid)
  }
}

///|
#inline
fn CacheState::bind_local_fpr(
  self : CacheState,
  slot : Int32,
  pid : Int32,
  wide : Bool,
  dirty~ : Bool,
) -> Unit {
  self.set_fpr_wide(pid, wide)
  self.fpr.bind_local(self.slot_reg, slot, pid, dirty~)
}

///|
#inline
fn CacheState::detach_local_fpr(self : CacheState, pid : Int32) -> Unit {
  self.fpr.detach_local(self.slot_reg, pid)
}

///|
fn CacheState::evict_local_fpr(self : CacheState, pid : Int32) -> Unit {
  let slot = self.fpr.local_slot[pid]
  if slot >= 0 {
    if (self.fpr.dirty & (1 << pid)) != 0 {
      self.out.fp_slot(self.fpr.regs[pid], slot * 8, true)
    }
    self.detach_local_fpr(pid)
  }
}

///|
#inline
fn pick_clock_bit(cand : Int32, clock : Int32, len : Int32) -> (Int32, Int32) {
  let hi = cand & (-1 << clock)
  let pid = (if hi != 0 { hi } else { cand }).ctz()
  let next_clock = if pid + 1 >= len { 0 } else { pid + 1 }
  (pid, next_clock)
}

///|
/// Shared fast-path allocation stages 1 & 2 (free register or clean local-only
/// register) for both GPR and FPR pools.
fn RegPool::try_alloc_free_or_clean(
  self : RegPool,
  pinned_mask : Int32,
  slot_reg : FixedArray[Int32],
) -> Int32 {
  let n = self.regs.length()
  let avail = self.all_mask & pinned_mask.lnot()
  let free = avail & self.used_mask.lnot()
  if free != 0 {
    let non_loop = free & self.loop_mask.lnot()
    let cand = if non_loop != 0 { non_loop } else { free }
    let (pid, next_clock) = pick_clock_bit(cand, self.clock, n)
    self.clock = next_clock
    return pid
  }
  let clean_locals = avail & self.local_mask & self.dirty.lnot()
  if clean_locals != 0 {
    for pass in 0..<2 {
      let mut m = if pass == 0 {
        clean_locals & self.loop_mask.lnot()
      } else {
        clean_locals
      }
      while m != 0 {
        let (pid, next_clock) = pick_clock_bit(m, self.clock, n)
        if self.use_count[pid] == 1 {
          self.detach_local(slot_reg, pid)
          self.clock = next_clock
          return pid
        }
        m = m & (1 << pid).lnot()
      }
    }
  }
  -1
}

///|
/// Shared stage-3 victim selection for dirty local-only registers (`use_count == 1`).
fn RegPool::pick_dirty_local_victim(
  self : RegPool,
  pinned_mask : Int32,
) -> Int32 {
  let n = self.regs.length()
  let dirty_locals = self.all_mask &
    pinned_mask.lnot() &
    self.local_mask &
    self.dirty
  if dirty_locals != 0 {
    for pass in 0..<2 {
      let mut m = if pass == 0 {
        dirty_locals & self.loop_mask.lnot()
      } else {
        dirty_locals
      }
      while m != 0 {
        let (pid, next_clock) = pick_clock_bit(m, self.clock, n)
        if self.use_count[pid] == 1 {
          self.clock = next_clock
          return pid
        }
        m = m & (1 << pid).lnot()
      }
    }
  }
  -1
}

///|
fn CacheState::alloc_gpr(self : CacheState, pinned_mask~ : Int32 = 0) -> Int32 {
  let fast = self.gpr.try_alloc_free_or_clean(pinned_mask, self.slot_reg)
  if fast >= 0 {
    return fast
  }
  let dirty_pid = self.gpr.pick_dirty_local_victim(pinned_mask)
  if dirty_pid >= 0 {
    self.evict_local_gpr(dirty_pid)
    return dirty_pid
  }
  let n = self.gpr.regs.length()
  for i in 0..<self.stack.length() {
    if self.stack[i] is Reg(r) {
      let pid = self.gpr.to_pid[r]
      if pid >= 0 && (pinned_mask & (1 << pid)) == 0 {
        self.spill(i)
        if self.gpr.use_count[pid] == 0 {
          self.gpr.clock = if pid + 1 >= n { 0 } else { pid + 1 }
          return pid
        }
        if self.gpr.use_count[pid] == 1 && self.gpr.local_slot[pid] >= 0 {
          self.evict_local_gpr(pid)
          self.gpr.clock = if pid + 1 >= n { 0 } else { pid + 1 }
          return pid
        }
      }
    }
  }
  abort("exhausted GPR pool")
}

///|
fn CacheState::alloc_fpr(self : CacheState, pinned_mask~ : Int32 = 0) -> Int32 {
  let fast = self.fpr.try_alloc_free_or_clean(pinned_mask, self.slot_reg)
  if fast >= 0 {
    return fast
  }
  let dirty_pid = self.fpr.pick_dirty_local_victim(pinned_mask)
  if dirty_pid >= 0 {
    self.evict_local_fpr(dirty_pid)
    return dirty_pid
  }
  let n = self.fpr.regs.length()
  for i in 0..<self.stack.length() {
    if self.stack[i] is FloatReg(r, _) {
      let pid = self.fpr.to_pid[r]
      if pid >= 0 && (pinned_mask & (1 << pid)) == 0 {
        self.spill(i)
        if self.fpr.use_count[pid] == 0 {
          self.fpr.clock = if pid + 1 >= n { 0 } else { pid + 1 }
          return pid
        }
        if self.fpr.use_count[pid] == 1 && self.fpr.local_slot[pid] >= 0 {
          self.evict_local_fpr(pid)
          self.fpr.clock = if pid + 1 >= n { 0 } else { pid + 1 }
          return pid
        }
      }
    }
  }
  abort("exhausted FPR pool")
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
  ignore(self.homes.pop())
  let v = self.stack.pop().unwrap()
  match v {
    Reg(r) => {
      let pid = self.gpr.to_pid[r]
      if pid >= 0 {
        self.gpr.dec(pid)
      }
    }
    FloatReg(r, _) => {
      let pid = self.fpr.to_pid[r]
      if pid >= 0 {
        self.fpr.dec(pid)
      }
    }
    _ => ()
  }
  v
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
        self.fpr.dec(pid)
      }
    }
    Reg(r) => {
      self.out.store(r, home * 8)
      let pid = self.gpr.to_pid[r]
      if pid >= 0 {
        self.gpr.dec(pid)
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
fn CacheState::flush_all_locals(self : CacheState) -> Unit {
  if (self.gpr.local_mask | self.fpr.local_mask) == 0 {
    return
  }
  let mut gm = self.gpr.local_mask
  while gm != 0 {
    let pid = gm.ctz()
    gm = gm & (gm - 1)
    self.evict_local_gpr(pid)
  }
  let mut fm = self.fpr.local_mask
  while fm != 0 {
    let pid = fm.ctz()
    fm = fm & (fm - 1)
    self.evict_local_fpr(pid)
  }
}

///|
fn CacheState::clear_locals(self : CacheState) -> Unit {
  if (self.gpr.local_mask | self.fpr.local_mask) == 0 {
    return
  }
  let mut gm = self.gpr.local_mask
  while gm != 0 {
    let pid = gm.ctz()
    gm = gm & (gm - 1)
    self.detach_local_gpr(pid)
  }
  let mut fm = self.fpr.local_mask
  while fm != 0 {
    let pid = fm.ctz()
    fm = fm & (fm - 1)
    self.detach_local_fpr(pid)
  }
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
fn CacheState::reserve_result(
  self : CacheState,
  pinned_mask~ : Int32 = 0,
  target_slot~ : Int32 = -1,
) -> Int32 {
  if target_slot > 0 &&
    target_slot < self.base &&
    self.slot_kind[target_slot] == IntSlot {
    let pid = self.slot_reg[target_slot]
    if pid >= 0 &&
      self.gpr.use_count[pid] == 1 &&
      (pinned_mask & (1 << pid)) == 0 {
      self.gpr.inc(pid)
      let r = self.gpr.regs[pid]
      self.push(Reg(r))
      return r
    }
  }
  let pid = self.alloc_gpr(pinned_mask~)
  self.gpr.inc(pid)
  let r = self.gpr.regs[pid]
  self.push(Reg(r))
  r
}

///|
fn CacheState::result(self : CacheState, target_slot~ : Int32 = -1) -> Unit {
  self.out.mov(self.reserve_result(target_slot~), 0)
}

///|
fn CacheState::local_get(self : CacheState, index : Int32) -> Unit {
  let target = self.locals[index + 1]
  let slot = target.slot()
  if slot > MAX_CACHEABLE_SLOT {
    self.push(target)
    return
  }
  let kind = self.slot_kind[slot]
  if kind == IntSlot {
    let pid = self.slot_reg[slot]
    if pid >= 0 {
      self.gpr.inc(pid)
      self.push(Reg(self.gpr.regs[pid]))
      return
    }
    let new_pid = self.alloc_gpr()
    let phys = self.gpr.regs[new_pid]
    self.out.load(phys, self.out.sp, slot * 8)
    self.bind_local_gpr(slot, new_pid, dirty=false)
    self.gpr.inc(new_pid)
    self.push(Reg(phys))
  } else if kind == F32Slot || kind == F64Slot {
    let wide = kind == F64Slot
    let pid = self.slot_reg[slot]
    if pid >= 0 {
      self.fpr.inc(pid)
      self.push(FloatReg(self.fpr.regs[pid], wide))
      return
    }
    let new_pid = self.alloc_fpr()
    let phys = self.fpr.regs[new_pid]
    self.out.fp_slot(phys, slot * 8, false)
    self.bind_local_fpr(slot, new_pid, wide, dirty=false)
    self.fpr.inc(new_pid)
    self.push(FloatReg(phys, wide))
  } else {
    self.push(target)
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
fn CacheState::write_local(
  self : CacheState,
  index : Int32,
  keep : Bool,
) -> Unit {
  let target = self.locals[index + 1]
  let slot = target.slot()
  if self.out.checked_local is Some((_, checked_slot, _)) &&
    checked_slot == slot {
    self.out.checked_local = None
  }
  let kind = self.slot_kind[slot]
  if slot <= MAX_CACHEABLE_SLOT && kind == IntSlot {
    let value = self.pop()
    let old_pid = self.slot_reg[slot]
    if value is Reg(r_val) {
      let val_pid = self.gpr.to_pid[r_val]
      if val_pid >= 0 && val_pid == old_pid {
        self.gpr.dirty = self.gpr.dirty | (1 << val_pid)
        if keep {
          self.gpr.inc(val_pid)
          self.push(Reg(r_val))
        }
        return
      }
      if old_pid >= 0 &&
        self.gpr.use_count[old_pid] == 1 &&
        self.gpr.loop_owner[old_pid] == slot {
        self.out.mov(self.gpr.regs[old_pid], r_val)
        self.gpr.dirty = self.gpr.dirty | (1 << old_pid)
        if keep {
          self.gpr.inc(old_pid)
          self.push(Reg(self.gpr.regs[old_pid]))
        }
        return
      }
      if val_pid >= 0 && self.gpr.use_count[val_pid] == 0 {
        if old_pid >= 0 {
          self.detach_local_gpr(old_pid)
        }
        self.bind_local_gpr(slot, val_pid, dirty=true)
        if keep {
          self.gpr.inc(val_pid)
          self.push(Reg(r_val))
        }
        return
      }
      let dst_pid = if old_pid >= 0 && self.gpr.use_count[old_pid] == 1 {
        old_pid
      } else {
        if old_pid >= 0 {
          self.detach_local_gpr(old_pid)
        }
        let pin = if val_pid >= 0 { 1 << val_pid } else { 0 }
        let p = self.alloc_gpr(pinned_mask=pin)
        self.bind_local_gpr(slot, p, dirty=true)
        p
      }
      self.out.mov(self.gpr.regs[dst_pid], r_val)
      self.gpr.dirty = self.gpr.dirty | (1 << dst_pid)
      if keep {
        self.gpr.inc(dst_pid)
        self.push(Reg(self.gpr.regs[dst_pid]))
      }
      return
    }
    let dst_pid = if old_pid >= 0 && self.gpr.use_count[old_pid] == 1 {
      old_pid
    } else {
      if old_pid >= 0 {
        self.detach_local_gpr(old_pid)
      }
      let p = self.alloc_gpr()
      self.bind_local_gpr(slot, p, dirty=true)
      p
    }
    let dst_phys = self.gpr.regs[dst_pid]
    self.read(value, dst_phys)
    self.gpr.dirty = self.gpr.dirty | (1 << dst_pid)
    if keep {
      self.gpr.inc(dst_pid)
      self.push(Reg(dst_phys))
    }
    return
  }

  if slot <= MAX_CACHEABLE_SLOT && (kind == F32Slot || kind == F64Slot) {
    let wide = kind == F64Slot
    let value = self.pop()
    let old_pid = self.slot_reg[slot]
    if value is FloatReg(r_val, _) {
      let val_pid = self.fpr.to_pid[r_val]
      if val_pid >= 0 && val_pid == old_pid {
        self.set_fpr_wide(val_pid, wide)
        self.fpr.dirty = self.fpr.dirty | (1 << val_pid)
        if keep {
          self.fpr.inc(val_pid)
          self.push(FloatReg(r_val, wide))
        }
        return
      }
      if old_pid >= 0 &&
        self.fpr.use_count[old_pid] == 1 &&
        self.fpr.loop_owner[old_pid] == slot {
        self.out.fp_mov(self.fpr.regs[old_pid], r_val)
        self.set_fpr_wide(old_pid, wide)
        self.fpr.dirty = self.fpr.dirty | (1 << old_pid)
        if keep {
          self.fpr.inc(old_pid)
          self.push(FloatReg(self.fpr.regs[old_pid], wide))
        }
        return
      }
      if val_pid >= 0 && self.fpr.use_count[val_pid] == 0 {
        if old_pid >= 0 {
          self.detach_local_fpr(old_pid)
        }
        self.bind_local_fpr(slot, val_pid, wide, dirty=true)
        if keep {
          self.fpr.inc(val_pid)
          self.push(FloatReg(r_val, wide))
        }
        return
      }
      let dst_pid = if old_pid >= 0 && self.fpr.use_count[old_pid] == 1 {
        old_pid
      } else {
        if old_pid >= 0 {
          self.detach_local_fpr(old_pid)
        }
        let pin = if val_pid >= 0 { 1 << val_pid } else { 0 }
        let p = self.alloc_fpr(pinned_mask=pin)
        self.bind_local_fpr(slot, p, wide, dirty=true)
        p
      }
      self.out.fp_mov(self.fpr.regs[dst_pid], r_val)
      self.set_fpr_wide(dst_pid, wide)
      self.fpr.dirty = self.fpr.dirty | (1 << dst_pid)
      if keep {
        self.fpr.inc(dst_pid)
        self.push(FloatReg(self.fpr.regs[dst_pid], wide))
      }
      return
    }
    let dst_pid = if old_pid >= 0 && self.fpr.use_count[old_pid] == 1 {
      old_pid
    } else {
      if old_pid >= 0 {
        self.detach_local_fpr(old_pid)
      }
      let p = self.alloc_fpr()
      self.bind_local_fpr(slot, p, wide, dirty=true)
      p
    }
    let dst_phys = self.fpr.regs[dst_pid]
    match value {
      Const(bits) => self.load_const_fpr(dst_phys, bits, wide)
      Slot(s) => self.out.fp_slot(dst_phys, s * 8, false)
      _ => {
        self.read(value, 0)
        self.out.gpr_to_fpr(dst_phys, 0, wide)
      }
    }
    self.set_fpr_wide(dst_pid, wide)
    self.fpr.dirty = self.fpr.dirty | (1 << dst_pid)
    if keep {
      self.fpr.inc(dst_pid)
      self.push(FloatReg(dst_phys, wide))
    }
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
    self.push(target)
  }
}

///|
fn is_commutative_binary(op : Binary) -> Bool {
  op is (Add | Mul | And | Or | Xor)
}

///|
fn CacheState::binary(
  self : CacheState,
  op : Binary,
  wide : Bool,
  target_slot~ : Int32 = -1,
) -> Unit {
  let rhs = self.pop()
  if op is Div(_, _) {
    self.take(0)
    self.read(rhs, 1)
    self.out.binary(op, wide)
    self.result(target_slot~)
    return
  }
  let lhs = self.pop()
  let lhs_pid = if lhs is Reg(r) { self.gpr.to_pid[r] } else { -1 }
  let rhs_pid = if rhs is Reg(r) { self.gpr.to_pid[r] } else { -1 }
  let tgt_pid = if target_slot > 0 &&
    target_slot < self.base &&
    self.slot_kind[target_slot] == IntSlot {
    self.slot_reg[target_slot]
  } else {
    -1
  }

  if rhs is Const(k) {
    let dst_pid = if lhs_pid >= 0 &&
      (
        self.gpr.use_count[lhs_pid] == 0 ||
        (lhs_pid == tgt_pid && self.gpr.use_count[lhs_pid] == 1)
      ) {
      lhs_pid
    } else if tgt_pid >= 0 && self.gpr.use_count[tgt_pid] == 1 {
      tgt_pid
    } else {
      let pin = if lhs_pid >= 0 { 1 << lhs_pid } else { 0 }
      self.alloc_gpr(pinned_mask=pin)
    }
    self.gpr.inc(dst_pid)
    let dst = self.gpr.regs[dst_pid]
    self.push(Reg(dst))
    if self.out.arm {
      let left = self.read_reg(lhs, dst)
      if !self.out.binary_immediate(op, wide, dst, left, k) {
        self.out.imm(1, k)
        self.out.binary(op, wide, dst~, left~)
      }
    } else {
      let left = self.resident_reg(lhs)
      if left >= 0 &&
        left != dst &&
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
      self.read(lhs, dst)
      if !self.out.binary_immediate(op, wide, dst, dst, k) {
        self.out.imm(1, k)
        self.out.binary(op, wide, dst~)
      }
    }
    return
  }

  if self.out.arm {
    let dst_pid = if tgt_pid >= 0 &&
      (
        self.gpr.use_count[tgt_pid] == 1 ||
        (
          lhs_pid == tgt_pid &&
          rhs_pid == tgt_pid &&
          self.gpr.use_count[tgt_pid] == 1
        )
      ) &&
      !(op is Rol && rhs_pid == tgt_pid) {
      tgt_pid
    } else if lhs_pid >= 0 && self.gpr.use_count[lhs_pid] == 0 {
      lhs_pid
    } else if rhs_pid >= 0 && self.gpr.use_count[rhs_pid] == 0 && !(op is Rol) {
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
    self.gpr.inc(dst_pid)
    let dst = self.gpr.regs[dst_pid]
    self.push(Reg(dst))
    self.out.binary(op, wide, dst~, left~, src~)
  } else {
    let can_overwrite_lhs = lhs_pid >= 0 &&
      (
        self.gpr.use_count[lhs_pid] == 0 ||
        (
          lhs_pid == tgt_pid &&
          self.gpr.use_count[lhs_pid] == 1 &&
          rhs_pid != lhs_pid
        )
      )
    let can_overwrite_rhs = is_commutative_binary(op) &&
      rhs_pid >= 0 &&
      (
        self.gpr.use_count[rhs_pid] == 0 ||
        (
          rhs_pid == tgt_pid &&
          self.gpr.use_count[rhs_pid] == 1 &&
          lhs_pid != rhs_pid
        )
      )
    if !can_overwrite_lhs && can_overwrite_rhs {
      let dst = self.gpr.regs[rhs_pid]
      let src = self.read_reg(lhs, 1)
      self.gpr.inc(rhs_pid)
      self.push(Reg(dst))
      self.out.binary(op, wide, dst~, src~)
      return
    }
    let dst_pid = if can_overwrite_lhs {
      lhs_pid
    } else if tgt_pid >= 0 &&
      self.gpr.use_count[tgt_pid] == 1 &&
      rhs_pid != tgt_pid {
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
    self.gpr.inc(dst_pid)
    self.push(Reg(dst))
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
  while self.stack.length() > base {
    ignore(self.pop())
  }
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
fn LocalCacheSnapshot::has_gprs(self : LocalCacheSnapshot) -> Bool {
  (self.g0 & self.g1 & self.g2) != -1L
}

///|
#inline
fn LocalCacheSnapshot::has_fprs(self : LocalCacheSnapshot) -> Bool {
  (self.f0 & self.f1 & self.f2) != -1L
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
    gpr_dirty: self.gpr.dirty,
    fpr_dirty: self.fpr.dirty,
    fpr_wide_mask: self.fpr_wide_mask,
  }
}

///|
fn CacheState::restore_locals_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  self.clear_locals()
  if snap.has_gprs() {
    for pid in 0..<self.gpr.regs.length() {
      let slot = snap.gpr_slot(pid)
      if slot >= 0 {
        self.bind_local_gpr(slot, pid, dirty=(snap.gpr_dirty & (1 << pid)) != 0)
      }
    }
  }
  if snap.has_fprs() {
    for pid in 0..<self.fpr.regs.length() {
      let slot = snap.fpr_slot(pid)
      if slot >= 0 {
        self.bind_local_fpr(
          slot,
          pid,
          snap.fpr_is_wide(pid),
          dirty=(snap.fpr_dirty & (1 << pid)) != 0,
        )
      }
    }
  }
}

///|
#inline
fn CacheState::matches_locals_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Bool {
  let cur = self.snapshot_locals()
  cur.g0 == snap.g0 &&
  cur.g1 == snap.g1 &&
  cur.g2 == snap.g2 &&
  cur.f0 == snap.f0 &&
  cur.f1 == snap.f1 &&
  cur.f2 == snap.f2 &&
  cur.gpr_dirty == snap.gpr_dirty &&
  cur.fpr_dirty == snap.fpr_dirty
}

///|
/// Emit cycle-safe, flag-preserving register moves (using register 0 of the
/// corresponding GPR/FPR bank to break cycles) for `scratch[dst] = src`.
fn Asm::resolve_reg_moves(
  self : Asm,
  regs : ReadOnlyArray[Int32],
  scratch : FixedArray[Int32],
  n : Int32,
  is_fp : Bool,
) -> Unit {
  let mut progress = true
  while progress {
    progress = false
    for dst_pid in 0..<n {
      let src_pid = scratch[dst_pid]
      if src_pid >= 0 {
        let mut needed_as_src = false
        for other in 0..<n {
          if scratch[other] == dst_pid {
            needed_as_src = true
            break
          }
        }
        if !needed_as_src {
          if is_fp {
            self.fp_mov(regs[dst_pid], regs[src_pid])
          } else {
            self.mov(regs[dst_pid], regs[src_pid])
          }
          scratch[dst_pid] = -1
          progress = true
        }
      }
    }
  }
  for start in 0..<n {
    if scratch[start] >= 0 {
      if is_fp {
        self.fp_mov(0, regs[start])
      } else {
        self.mov(0, regs[start])
      }
      let mut cur = start
      while scratch[cur] != start {
        let next = scratch[cur]
        if is_fp {
          self.fp_mov(regs[cur], regs[next])
        } else {
          self.mov(regs[cur], regs[next])
        }
        scratch[cur] = -1
        cur = next
      }
      if is_fp {
        self.fp_mov(regs[cur], 0)
      } else {
        self.mov(regs[cur], 0)
      }
      scratch[cur] = -1
    }
  }
}

///|
fn CacheState::reconcile_locals_to(
  self : CacheState,
  target : LocalCacheSnapshot,
) -> Unit {
  if self.matches_locals_snapshot(target) {
    return
  }
  let out = self.out
  let scratch = self.reconcile_scratch
  let gn = self.gpr.regs.length()

  if self.gpr.local_mask != 0 || target.has_gprs() {
    if self.gpr.dirty != 0 {
      for cur_pid in 0..<gn {
        let slot = self.gpr.local_slot[cur_pid]
        if slot >= 0 && (self.gpr.dirty & (1 << cur_pid)) != 0 {
          let mut keep_dirty = false
          for tgt_pid in 0..<gn {
            if target.gpr_slot(tgt_pid) == slot {
              keep_dirty = (target.gpr_dirty & (1 << tgt_pid)) != 0
              break
            }
          }
          if !keep_dirty {
            out.store(self.gpr.regs[cur_pid], slot * 8)
          }
        }
      }
    }

    if target.has_gprs() {
      let mut has_gmove = false
      for dst_pid in 0..<gn {
        let slot = target.gpr_slot(dst_pid)
        let mut s = -1
        if slot >= 0 {
          let cur_pid = self.slot_reg[slot]
          if cur_pid >= 0 && cur_pid != dst_pid {
            s = cur_pid
            has_gmove = true
          }
        }
        scratch[dst_pid] = s
      }
      if has_gmove {
        out.resolve_reg_moves(self.gpr.regs, scratch, gn, false)
      }
      for dst_pid in 0..<gn {
        let slot = target.gpr_slot(dst_pid)
        if slot >= 0 && self.slot_reg[slot] < 0 {
          out.load(self.gpr.regs[dst_pid], out.sp, slot * 8)
        }
      }
    }
  }

  let fn_ = self.fpr.regs.length()
  if self.fpr.local_mask != 0 || target.has_fprs() {
    if self.fpr.dirty != 0 {
      for cur_pid in 0..<fn_ {
        let slot = self.fpr.local_slot[cur_pid]
        if slot >= 0 && (self.fpr.dirty & (1 << cur_pid)) != 0 {
          let mut keep_dirty = false
          for tgt_pid in 0..<fn_ {
            if target.fpr_slot(tgt_pid) == slot {
              keep_dirty = (target.fpr_dirty & (1 << tgt_pid)) != 0
              break
            }
          }
          if !keep_dirty {
            out.fp_slot(self.fpr.regs[cur_pid], slot * 8, true)
          }
        }
      }
    }

    if target.has_fprs() {
      let mut has_fmove = false
      for dst_pid in 0..<fn_ {
        let slot = target.fpr_slot(dst_pid)
        let mut s = -1
        if slot >= 0 {
          let cur_pid = self.slot_reg[slot]
          if cur_pid >= 0 && cur_pid != dst_pid {
            s = cur_pid
            has_fmove = true
          }
        }
        scratch[dst_pid] = s
      }
      if has_fmove {
        out.resolve_reg_moves(self.fpr.regs, scratch, fn_, true)
      }
      for dst_pid in 0..<fn_ {
        let slot = target.fpr_slot(dst_pid)
        if slot >= 0 && self.slot_reg[slot] < 0 {
          out.fp_slot(self.fpr.regs[dst_pid], slot * 8, false)
        }
      }
    }
  }
}

///|
fn CacheState::spill_dirty_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  if snap.gpr_dirty != 0 {
    for pid in 0..<self.gpr.regs.length() {
      let slot = snap.gpr_slot(pid)
      if slot >= 0 && (snap.gpr_dirty & (1 << pid)) != 0 {
        self.out.store(self.gpr.regs[pid], slot * 8)
      }
    }
  }
  if snap.fpr_dirty != 0 {
    for pid in 0..<self.fpr.regs.length() {
      let slot = snap.fpr_slot(pid)
      if slot >= 0 && (snap.fpr_dirty & (1 << pid)) != 0 {
        self.out.fp_slot(self.fpr.regs[pid], slot * 8, true)
      }
    }
  }
}

///|
fn CacheState::reload_snapshot(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  if snap.has_gprs() {
    for pid in 0..<self.gpr.regs.length() {
      let slot = snap.gpr_slot(pid)
      if slot >= 0 {
        self.out.load(self.gpr.regs[pid], self.out.sp, slot * 8)
      }
    }
  }
  if snap.has_fprs() {
    for pid in 0..<self.fpr.regs.length() {
      let slot = snap.fpr_slot(pid)
      if slot >= 0 {
        self.out.fp_slot(self.fpr.regs[pid], slot * 8, false)
      }
    }
  }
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
fn CacheState::apply_loop_affinity(
  self : CacheState,
  snap : LocalCacheSnapshot,
) -> Unit {
  let mut g_mask = 0
  for pid in 0..<self.gpr.regs.length() {
    let s = snap.gpr_slot(pid)
    self.gpr.loop_owner[pid] = s
    if s >= 0 {
      g_mask = g_mask | (1 << pid)
    }
  }
  self.gpr.loop_mask = g_mask
  let mut f_mask = 0
  for pid in 0..<self.fpr.regs.length() {
    let s = snap.fpr_slot(pid)
    self.fpr.loop_owner[pid] = s
    if s >= 0 {
      f_mask = f_mask | (1 << pid)
    }
  }
  self.fpr.loop_mask = f_mask
}

///|
fn CacheState::preseed_loop_pools(
  self : CacheState,
  g_slots : FixedArray[Int32],
  g_len : Int32,
  g_written_mask : Int32,
  f_slots : FixedArray[Int32],
  f_len : Int32,
  f_written_mask : Int32,
) -> Unit {
  if g_len > 0 {
    let max_gprs = (self.gpr.regs.length() - 2).max(2)
    let mut cur_gprs = self.gpr.local_mask.popcnt()
    let mut needed_new = 0
    for idx in 0..<g_len {
      if self.slot_reg[g_slots[idx]] < 0 {
        needed_new += 1
      }
    }
    if cur_gprs + needed_new > max_gprs {
      let mut m = self.gpr.local_mask
      while m != 0 && (cur_gprs + needed_new > max_gprs || cur_gprs > max_gprs) {
        let pid = m.ctz()
        m = m & (m - 1)
        let slot = self.gpr.local_slot[pid]
        let mut in_loop = false
        for idx in 0..<g_len {
          if g_slots[idx] == slot {
            in_loop = true
            break
          }
        }
        if !in_loop {
          self.evict_local_gpr(pid)
          cur_gprs -= 1
        }
      }
    }
    for idx in 0..<g_len {
      let slot = g_slots[idx]
      let written = (g_written_mask & (1 << idx)) != 0
      let cur_pid = self.slot_reg[slot]
      if cur_pid >= 0 {
        if written {
          self.gpr.dirty = self.gpr.dirty | (1 << cur_pid)
        }
      } else if cur_gprs < max_gprs {
        let free = self.gpr.all_mask & self.gpr.used_mask.lnot()
        if free != 0 {
          let free_pid = free.ctz()
          self.out.load(self.gpr.regs[free_pid], self.out.sp, slot * 8)
          self.bind_local_gpr(slot, free_pid, dirty=written)
          cur_gprs += 1
        }
      }
    }
  }

  if f_len > 0 {
    let max_fprs = (self.fpr.regs.length() - 2).max(2)
    let mut cur_fprs = self.fpr.local_mask.popcnt()
    let mut needed_new = 0
    for idx in 0..<f_len {
      if self.slot_reg[f_slots[idx]] < 0 {
        needed_new += 1
      }
    }
    if cur_fprs + needed_new > max_fprs {
      let mut m = self.fpr.local_mask
      while m != 0 && (cur_fprs + needed_new > max_fprs || cur_fprs > max_fprs) {
        let pid = m.ctz()
        m = m & (m - 1)
        let slot = self.fpr.local_slot[pid]
        let mut in_loop = false
        for idx in 0..<f_len {
          if f_slots[idx] == slot {
            in_loop = true
            break
          }
        }
        if !in_loop {
          self.evict_local_fpr(pid)
          cur_fprs -= 1
        }
      }
    }
    for idx in 0..<f_len {
      let slot = f_slots[idx]
      let written = (f_written_mask & (1 << idx)) != 0
      let wide = self.slot_kind[slot] == F64Slot
      let cur_pid = self.slot_reg[slot]
      if cur_pid >= 0 {
        self.set_fpr_wide(cur_pid, wide)
        if written {
          self.fpr.dirty = self.fpr.dirty | (1 << cur_pid)
        }
      } else if cur_fprs < max_fprs {
        let free = self.fpr.all_mask & self.fpr.used_mask.lnot()
        if free != 0 {
          let free_pid = free.ctz()
          self.out.fp_slot(self.fpr.regs[free_pid], slot * 8, false)
          self.bind_local_fpr(slot, free_pid, wide, dirty=written)
          cur_fprs += 1
        }
      }
    }
  }
}
