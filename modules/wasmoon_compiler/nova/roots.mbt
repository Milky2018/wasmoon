///|
/// Publish only reference homes across collecting calls. The runtime reads
/// this mask synchronously and restores the chain on exceptional exits.
fn CacheState::enter_roots(
  self : CacheState,
  reserved : Int32,
  indirect~ : Bool = false,
) -> Int32? {
  if !self.locals.iter().any(loc => loc is Root(_)) &&
    !self.stack.iter().any(loc => loc is Root(_)) {
    return None
  }
  // Publishing the frame calls the runtime and clobbers argument registers.
  self.sync()
  let out = self.out
  let count = self.next()
  let frame = count.max(reserved)
  let mask = frame + 4
  let bits = FixedArray::make((count + 63) / 64, 0L)
  for locations in [self.locals, self.stack] {
    for loc in locations {
      if loc is Root(i) {
        bits[i / 64] = bits[i / 64] | (1L << (i % 64))
      }
    }
  }
  let saved = mask + bits.length()
  self.peak = self.peak.max(saved + (if indirect { 1 } else { 0 }))
  let target = if out.arm { 16 } else { 0 }
  if indirect {
    out.store(target, saved * 8)
  }
  for i, word in bits {
    out.imm(0, word)
    out.store(0, (mask + i) * 8)
  }
  self.runtime_call("wasmoon.runtime.gc.function_frame_enter", [
    Address(frame),
    Address(0),
    Address(mask),
    Imm(count),
  ])
  if indirect {
    out.load(target, out.sp, saved * 8)
  }
  Some(frame)
}

///|
fn CacheState::leave_roots(self : CacheState, slot : Int32) -> Unit {
  self.runtime_call("wasmoon.runtime.gc.function_frame_leave", [Address(slot)])
}
