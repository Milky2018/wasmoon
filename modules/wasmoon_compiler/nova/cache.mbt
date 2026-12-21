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
/// Locals occupy slots 1..base, operands above them. A validated body
/// determines the width of each operation. Scalar slots hold raw bits.
priv struct CacheState {
  out : Asm
  base : Int32
  locals : Array[Location]
  stack : Array[Location]
  // Prefix sum of operand widths, in words. The last item is the next home.
  homes : Array[Int32]
  owners : FixedArray[Int32]
  mut peak : Int32
  mut dirty : Int32
  fp_owners : FixedArray[Int32]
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
fn Location::slot(self : Location) -> Int32 {
  match self {
    Slot(i) | Vector(i) | Root(i) => i
    _ => abort("expected a frame location")
  }
}

///|
fn CacheState::new(
  out : Asm,
  params : Array[@native.ValueType],
  locals : ReadOnlyArray[@types.ValueType],
  result_area : Bool,
) -> CacheState {
  let slots : Array[Location] = [Slot(0)]
  let mut next = 1
  for ty in params {
    slots.push(location(ty, next))
    next += if ty is V128 { 2 } else { 1 }
  }
  for ty in locals {
    slots.push(location(value_kind(ty), next))
    next += if ty is V128 { 2 } else { 1 }
  }
  if result_area {
    next += 1
  }
  {
    out,
    base: next,
    locals: slots,
    stack: [],
    homes: [next],
    owners: FixedArray::make(if out.arm { 7 } else { 3 }, -1),
    peak: next,
    dirty: 0,
    fp_owners: FixedArray::make(4, -1),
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
/// Return the current integer register, or -1 without emitting a load.
fn CacheState::resident_reg(self : CacheState, value : Location) -> Int32 {
  match value {
    Reg(r) => r
    Slot(i) if self.cached(i) => self.local_reg(i)
    _ => -1
  }
}

///|
fn CacheState::read(self : CacheState, loc : Location, dst : Int32) -> Unit {
  match loc {
    Reg(r) => if r != dst { self.out.mov(dst, r) }
    Const(n) => self.out.imm(dst, n)
    FloatReg(r, wide) =>
      if self.out.arm {
        self.out.a.emit_word(
          (if wide { 0x9e660000U } else { 0x1e260000U }) |
          (r * 32 + dst).reinterpret_as_uint(),
        )
      } else if wide {
        self.out.x.x86_emit_movq_r64_xmm(dst, r)
      } else {
        self.out.x.x86_emit_movd_r32_xmm(dst, r)
      }
    Slot(i) if self.cached(i) => {
      let src = self.local_reg(i)
      if src != dst {
        self.out.mov(dst, src)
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
  if v is FloatReg(r, _) {
    self.fp_owners[r - 4] = -1
  }
  if v is Reg(r) {
    self.owners[if r < 11 { r - 8 } else { r - 9 }] = -1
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
      // AAPCS64 preserves d8-d15. Nova has no callee-save area for them.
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
      self.fp_owners[r - 4] = -1
    }
    Reg(r) => {
      self.out.store(r, home * 8)
      self.owners[if r < 11 { r - 8 } else { r - 9 }] = -1
    }
    loc => {
      self.read(loc, 2)
      self.out.store(2, home * 8)
    }
  }
  self.stack[i] = Slot(home)
}

///|
fn CacheState::cached(self : CacheState, slot : Int32) -> Bool {
  slot < 6 && (self.dirty & (1 << slot)) != 0
}

///|
fn CacheState::can_cache(self : CacheState, slot : Int32) -> Bool {
  slot <= (if self.out.arm { 5 } else { 2 })
}

///|
fn CacheState::local_reg(self : CacheState, slot : Int32) -> Int32 {
  slot + (if self.out.arm { 2 } else { 5 })
}

///|
/// Each eligible scalar has a fixed register. Emit just the transfers
/// needed by the destination, without changing the fallthrough state.
fn CacheState::merge_locals(self : CacheState, target : Int32) -> Unit {
  let changed = self.dirty ^ target
  if changed == 0 {
    return
  }
  for slot in 1..<6 {
    if (changed & (1 << slot)) != 0 {
      if self.cached(slot) {
        self.out.store(self.local_reg(slot), slot * 8)
      } else {
        self.out.load(self.local_reg(slot), self.out.sp, slot * 8)
      }
    }
  }
}

///|
fn CacheState::sync(
  self : CacheState,
  keep_locals~ : Bool = false,
  count~ : Int32 = self.stack.length(),
) -> Unit {
  if !keep_locals {
    self.merge_locals(0)
    self.dirty = 0
  }
  for i in 0..<count {
    self.spill(i)
  }
}

///|
fn CacheState::reserve_result(self : CacheState) -> Int32 {
  let slot = self.stack.length()
  let mut id = slot % self.owners.length()
  for i in 0..<self.owners.length() {
    if self.owners[i] < 0 {
      id = i
      break
    }
  }
  if self.owners[id] >= 0 {
    self.spill(self.owners[id])
  }
  self.owners[id] = slot
  let r = if id < 3 { 8 + id } else { 9 + id }
  self.push(Reg(r))
  r
}

///|
fn CacheState::result(self : CacheState) -> Unit {
  self.out.mov(self.reserve_result(), 0)
}

///|
fn CacheState::write_local(
  self : CacheState,
  index : Int32,
  keep : Bool,
) -> Unit {
  let target = self.locals[index + 1]
  let dst = target.slot()
  // An uncached local needs a store, but local.tee can leave its result
  // in the original operand register, with the same owner and home.
  if keep && !self.can_cache(dst) && self.stack.last() is Some(Reg(r)) {
    self.spill_aliases(dst)
    self.out.store(r, dst * 8)
    return
  }
  let value = self.pop()
  self.spill_aliases(dst)
  if target is Slot(_) && self.can_cache(dst) {
    self.read(value, self.local_reg(dst))
    self.dirty = self.dirty | (1 << dst)
  } else if value is Vector(_) {
    self.read(value, 0)
    self.out.vector_slot(0, dst * 8, true)
  } else if value is Reg(r) {
    self.out.store(r, dst * 8)
  } else {
    self.read(value, 0)
    self.out.store(0, dst * 8)
  }
  if keep {
    self.push(target)
  }
}

///|
fn CacheState::binary(self : CacheState, op : Binary, wide : Bool) -> Unit {
  let rhs = self.pop()
  if op is Div(_, _) {
    self.take(0)
    self.read(rhs, 1)
    self.out.binary(op, wide)
    self.result()
    return
  }
  // A register on the operand stack already owns the result slot.
  let lhs = self.stack[self.stack.length() - 1]
  let dst = if lhs is Reg(r) {
    r
  } else {
    ignore(self.pop())
    self.reserve_result()
  }
  if rhs is Const(k) {
    let left = if self.out.arm {
      self.read_reg(lhs, dst)
    } else {
      self.read(lhs, dst)
      dst
    }
    if !self.out.binary_immediate(op, wide, dst, left, k) {
      self.out.imm(1, k)
      self.out.binary(op, wide, dst~, left~)
    }
  } else if self.out.arm {
    // The destination may alias the right operand. Use distinct scratch
    // registers for uncached inputs. ROL negates its count in place.
    let left = self.read_reg(lhs, 0)
    let src = if op is Rol {
      self.read(rhs, 1)
      1
    } else {
      self.read_reg(rhs, 1)
    }
    self.out.binary(op, wide, dst~, left~, src~)
  } else {
    // x64 overwrites the left input, and shifts require CL.
    let src = if op is (Add | Sub | Mul | And | Or | Xor) &&
      !(rhs is Reg(r) && r == dst) {
      self.read_reg(rhs, 1)
    } else {
      self.read(rhs, 1)
      1
    }
    self.read(lhs, dst)
    self.out.binary(op, wide, dst~, src~)
  }
}

///|
/// All incoming values have canonical homes. A branch can only move
/// arguments downwards, so copying in increasing order breaks no cycles.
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
fn CacheState::restore(
  self : CacheState,
  base : Int32,
  types : Array[@native.ValueType],
) -> Unit {
  self.dirty = 0
  self.truncate(base)
  for ty in types {
    self.push_home(ty)
  }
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
  // A preceding local.get can still name this home across a local.set.
  for i, loc in self.stack {
    if loc is (Slot(_) | Root(_) | Vector(_)) && loc.slot() == dst {
      self.spill(i)
    }
  }
}
