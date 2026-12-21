///|
test "Nova accounts for alignment and saved registers at the Int32 frame limit" {
  let slots_at_2gib = 1 << 28
  for
    (arm, max_slots) in [(true, slots_at_2gib - 4), (false, slots_at_2gib - 2)] {
    let (bytes, total) = frame_sizes(max_slots, arm~)
    assert_eq(bytes, max_slots * 8)
    assert_eq(total, if arm { 0x7ffffff0 } else { 0x7ffffff8 })
    for slots in [max_slots + 1, slots_at_2gib] {
      try frame_sizes(slots, arm~) catch {
        CompileError("frame too large") => ()
        e => fail("unexpected error \{e}")
      } noraise {
        _ => fail("accepted an overflowing frame of \{slots} slots")
      }
    }
  }
}
