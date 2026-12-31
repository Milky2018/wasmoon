///|
/// Stack operands are already in their homes. Branch directly when the
/// edge needs no moves, handler cleanup, or loop budget debit.
fn Compiler::direct_branch_label(self : Compiler, depth : Int32) -> Int32? {
  guard self.handlers == 0 else { return None }
  let dest = self.frames[self.frames.length() - 1 - depth]
  let height = self.cache.stack.length()
  if dest.header is Some((label, _, snap)) {
    guard self.budget is None &&
      (dest.params.is_empty() || dest.base + dest.params.length() == height) &&
      self.cache.matches_locals_snapshot(snap) else {
      return None
    }
    return Some(label)
  }
  guard dest.use_join_snap &&
    (dest.results.is_empty() || dest.base + dest.results.length() == height) else {
    return None
  }
  if !dest.return_join {
    match dest.join_snap {
      Some(snap) => if !self.cache.matches_locals_snapshot(snap) { return None }
      None => dest.join_snap = Some(self.cache.snapshot_locals())
    }
  }
  dest.incoming = true
  Some(dest.end_label)
}

///|
/// The unsigned range check uses the low 32 bits of the selector. Discard
/// any high bits when indexing the fixed-size branch instructions too.
fn Asm::jump_table(self : Asm, count : Int32, default_ : Int32) -> Unit {
  self.imm(1, count.to_int64())
  self.cmp(0, 1, wide=false)
  self.jump(default_, cond=RawHs)
  if self.arm {
    self.a.emit_word(0x10000061U) // adr x1, .+12
    self.a.emit_word(0x8b204821U) // add x1, x1, w0, uxtw #2
    self.a.emit_word(0xd61f0020U) // br x1
  } else {
    // Each jmp rel32 takes five bytes. LEA also zero-extends EAX.
    self.x.x86_emit_lea_indexed(R32, 0, 0, 0, 2, 0)
    self.x.emit_byte(0x48) // lea rcx, [rip + 5]
    self.x.emit_byte(0x8d)
    self.x.emit_byte(0x0d)
    @x64.emit_u32_le(self.x, 5)
    self.x.x86_emit_gpr(Add, R64, 0, 1)
    self.x.x86_emit_jmp_r64(0)
  }
}

///|
fn Compiler::branch_table(
  self : Compiler,
  targets : ReadOnlyArray[Int32],
  default_ : Int32,
) -> Unit raise Error {
  let out = self.cache.out
  self.cache.take(0)
  self.cache.sync(keep_locals=self.handlers == 0)
  // Repeated depths share one reconciliation sequence, including OSR.
  let labels : Map[Int32, Int32] = Map([])
  let stubs = []
  fn label(depth : Int32) -> Int32 {
    if labels.get(depth) is Some(id) {
      return id
    }
    let id = match self.direct_branch_label(depth) {
      Some(id) => id
      None => {
        let id = out.label()
        stubs.push((id, depth))
        id
      }
    }
    labels[depth] = id
    id
  }
  let other = label(default_)
  if targets.length() >= 12 {
    out.jump_table(targets.length(), other)
    for depth in targets {
      out.jump(label(depth))
    }
  } else {
    for i, depth in targets {
      if depth != default_ {
        out.imm(1, i.to_int64())
        out.cmp(0, 1, wide=false)
        out.jump(label(depth), cond=RawEq)
      }
    }
    out.jump(other)
  }
  for (id, depth) in stubs {
    out.bind(id)
    self.branch(depth)
  }
  self.live = false
}
