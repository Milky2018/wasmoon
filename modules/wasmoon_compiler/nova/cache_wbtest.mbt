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
      assert_eq(out.code(), expected.code())
    }
  }
}

///|
test "Nova reuses the left home without spilling its aliased register" {
  for arm in [true, false] {
    let cache = CacheState::new(Asm::new(arm), [], [], false)
    cache.push_home(V128)
    let regs = cache.gpr.regs
    for pid, reg in regs {
      cache.gpr.claim(pid)
      cache.push(Reg(reg))
    }
    // With no spare register, the allocator must spill past the pinned left input.
    cache.gpr.retain(0)
    cache.push(Reg(regs[0]))
    let end = cache.next()
    cache.push(Const(9))
    cache.binary(Add, false, target_slot=no_slot_hint)
    assert_eq(cache.next(), end)
    assert_eq(cache.peak, end + 1)
    assert_true(cache.stack[1] is Reg(r) && r == regs[0])
    assert_true(cache.stack[2] is Slot(s) && s == cache.homes[2])
    assert_true(cache.pop() is Reg(r) && r == regs[1])
    assert_true(cache.gpr.on_stack(0))
    assert_true(cache.gpr.is_free(1))
    cache.truncate(1)
    assert_eq(cache.next(), cache.base + 2)
    assert_eq(cache.gpr.stack_mask, 0)
  }
}

///|
test "Nova keeps aliased operands live after detaching the local" {
  for arm in [true, false] {
    for bank in [GprBank, FprBank] {
      let ty : @native.ValueType = if bank == GprBank { I64 } else { F64 }
      let cache = CacheState::new(Asm::new(arm), [ty], [], false)
      let pool = cache.pool(bank)
      cache.local_get(0)
      let pid = cache.slot_reg[1]
      cache.local_get(0)
      cache.local_get(0)
      cache.write_local(0, true)
      cache.clear_locals()
      cache.spill(0)
      ignore(cache.pop())
      assert_true(pool.on_stack(pid))
      let pinned = pool.all_mask & (1 << pid).lnot()
      assert_eq(cache.alloc_pool(pool, pinned_mask=pinned), pid)
      assert_true(cache.stack[1] is Slot(_))
      assert_true(pool.is_free(pid))
    }
  }
}

///|
test "Nova skips pinned and stacked locals when choosing an eviction victim" {
  for arm in [true, false] {
    let cache = CacheState::new(Asm::new(arm), Array::make(12, I64), [], false)
    let pool = cache.gpr
    for pid in 0..<pool.regs.length() {
      pool.bind_local(cache.slot_reg, pid + 1, pid, dirty=pid >= 2)
    }
    cache.local_get(0)
    let victim = cache.alloc_pool(pool, pinned_mask=1 << 1)
    assert_eq(victim, 2)
    assert_eq(cache.slot_reg[3], -1)
    assert_eq(cache.slot_reg[1], 0)
    assert_eq(cache.slot_reg[2], 1)
    pool.bind_local(cache.slot_reg, 3, victim, dirty=true)
    assert_eq(cache.alloc_pool(pool), 1)
    assert_true(pool.on_stack(0))
    ignore(cache.pop())
    assert_false(pool.is_free(0))
    cache.clear_locals()
    assert_true(pool.is_free(0))
  }
}
