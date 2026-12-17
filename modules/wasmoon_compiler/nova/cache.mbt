///|
priv enum Location {
  Const(Int64)
  Reg(Int32)
  Slot(Int32)
}

///|
/// Locals occupy slots 1..base, operands above them. A validated body
/// determines the width of each operation. Scalar slots hold raw bits.
priv struct CacheState {
  out : Asm
  base : Int32
  stack : Array[Location]
  owners : FixedArray[Int32]
  mut peak : Int32
}

///|
fn CacheState::new(out : Asm, locals : Int32) -> CacheState {
  {
    out,
    base: locals + 1,
    stack: [],
    owners: FixedArray::make(3, -1),
    peak: locals + 1,
  }
}

///|
fn CacheState::push(self : CacheState, loc : Location) -> Unit {
  self.stack.push(loc)
  self.peak = self.peak.max(self.base + self.stack.length())
}

///|
fn CacheState::read(self : CacheState, loc : Location, dst : Int32) -> Unit {
  match loc {
    Reg(r) => if r != dst { self.out.mov(dst, r) }
    Const(n) => self.out.imm(dst, n)
    Slot(i) => self.out.load(dst, self.out.sp, i * 8)
  }
}

///|
fn CacheState::pop(self : CacheState) -> Location {
  let v = self.stack.pop().unwrap()
  if v is Reg(r) {
    self.owners[r - 8] = -1
  }
  v
}

///|
fn CacheState::take(self : CacheState, dst : Int32) -> Unit {
  self.read(self.pop(), dst)
}

///|
fn CacheState::spill(self : CacheState, i : Int32) -> Unit {
  let home = self.base + i
  match self.stack[i] {
    Slot(j) if j == home => return
    Reg(r) => {
      self.out.store(r, home * 8)
      self.owners[r - 8] = -1
    }
    loc => {
      self.read(loc, 2)
      self.out.store(2, home * 8)
    }
  }
  self.stack[i] = Slot(home)
}

///|
fn CacheState::sync(self : CacheState) -> Unit {
  for i in 0..<self.stack.length() {
    self.spill(i)
  }
}

///|
fn CacheState::reserve_result(self : CacheState) -> Int32 {
  let slot = self.stack.length()
  let mut id = slot % 3
  for i in 0..<3 {
    if self.owners[i] < 0 {
      id = i
      break
    }
  }
  if self.owners[id] >= 0 {
    self.spill(self.owners[id])
  }
  self.owners[id] = slot
  self.push(Reg(8 + id))
  8 + id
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
  let value = self.pop()
  // A preceding local.get can still name this home across a local.set.
  for i, loc in self.stack {
    if loc is Slot(j) && j == index + 1 {
      self.spill(i)
    }
  }
  let src = if value is Reg(r) {
    r
  } else {
    self.read(value, 0)
    0
  }
  self.out.store(src, 8 * (index + 1))
  if keep {
    self.push(Slot(index + 1))
  }
}

///|
fn CacheState::binary(self : CacheState, op : Binary, wide : Bool) -> Unit {
  let rhs = self.pop()
  if op is Div(_, _) || op is Compare(_) {
    self.take(0)
    self.read(rhs, 1)
    self.out.binary(op, wide)
    self.result()
    return
  }
  // A cached left operand already owns the result slot. Otherwise the
  // destination may reuse the right register, so read the right side first.
  let lhs = self.stack[self.stack.length() - 1]
  let dst = if lhs is Reg(r) {
    r
  } else {
    ignore(self.pop())
    self.reserve_result()
  }
  if rhs is Const(k) && (op is Add || op is Sub) && k >= -4095L && k <= 4095L {
    self.read(lhs, dst)
    self.out.add_immediate(
      if op is Add {
        k.to_int()
      } else {
        -k.to_int()
      },
      wide,
      dst~,
    )
  } else {
    let src = if rhs is Reg(r) &&
      r != dst &&
      (self.out.arm || op is (Add | Sub | Mul | And | Or | Xor)) {
      r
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
  for i in 0..<n {
    self.out.load(0, self.out.sp, (self.base + first + i) * 8)
    self.out.store(0, (self.base + base + i) * 8)
  }
}

///|
fn CacheState::restore(self : CacheState, size : Int32) -> Unit {
  self.owners.fill(-1)
  self.stack.clear()
  for i in 0..<size {
    self.push(Slot(self.base + i))
  }
}
