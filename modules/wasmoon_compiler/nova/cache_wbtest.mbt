///|
test "Nova joins preserve dirty locals across register cycles and reload after stores" {
  for arm in [true, false] {
    for bank in [GprBank, FprBank] {
      let out = Asm::new(arm)
      let ty : @native.ValueType = if bank == GprBank { I64 } else { F64 }
      let cache = CacheState::new(out, Array::make(5, ty), [], false)
      let regs = cache.pool(bank).regs
      // The join swaps slots 1 and 2, expects 3 clean and replaces 4 with 5.
      for pid, slot in [2, 1, 3, 5] {
        cache.bind_local_bank(bank, slot, pid, true, dirty=slot == 1)
      }
      let target = cache.snapshot_locals()
      cache.clear_locals()
      for pid, slot in [1, 2, 3, 4] {
        cache.bind_local_bank(bank, slot, pid, true, dirty=slot != 2)
      }
      cache.reconcile_locals_to(target)
      let expected = Asm::new(arm)
      expected.bank_slot(bank, regs[2], 3 * 8, true)
      expected.bank_slot(bank, regs[3], 4 * 8, true)
      expected.bank_mov(bank, 0, regs[0])
      expected.bank_mov(bank, regs[0], regs[1])
      expected.bank_mov(bank, regs[1], 0)
      expected.bank_slot(bank, regs[3], 5 * 8, false)
      assert_eq(out.code, expected.code)
    }
  }
}
