///|
test "Nova forwards x64 arguments before overwriting their sources or VMContext" {
  let abi = @abi.InternalAbi::new(7, 12, [6, 2, 1, 8, 9], [], [0], [])
  let plan = abi.call_plan(Signature([Ptr64, I64, I64, I64, I64], []))
  let out = Asm::new(false)
  let cache = CacheState::new(out, [], [], false)
  // Both reads of rsi must precede its overwrite from rdi.
  cache.push(Reg(7))
  cache.push(Reg(6))
  cache.push(Reg(6))
  cache.push(Const(42))
  assert_true(cache.pass_integer_arguments(plan, 0))
  let expected = Asm::new(false)
  expected.imm(8, 42)
  expected.mov(1, 6)
  expected.mov(2, 6)
  expected.mov(6, 7)
  expected.load_vmctx_to(7)
  assert_eq(out.code(), expected.code())
  // A swap needs the spill path. The fast path must emit nothing first.
  cache.stack[0] = Reg(8)
  cache.stack[3] = Reg(6)
  assert_false(cache.pass_integer_arguments(plan, 0))
  assert_eq(out.code(), expected.code())
}

///|
test "Nova flush preserves kept locals and live argument aliases" {
  let out = Asm::new(true)
  let cache = CacheState::new(out, [I64, I64, I64], [], false)
  cache.gpr.bind_local(cache.slot_reg, 1, 0, dirty=true)
  cache.gpr.bind_local(cache.slot_reg, 2, 1, dirty=true)
  cache.gpr.bind_local(cache.slot_reg, 3, 2, dirty=false)
  cache.local_get(0)
  cache.local_get(0)
  cache.flush_all_locals(keep_gprs=2)
  let expected = Asm::new(true)
  expected.store(3, 8)
  assert_eq(out.code(), expected.code())
  assert_eq(cache.gpr.local_mask, 2)
  assert_eq(cache.gpr.dirty, 2)
  assert_eq(cache.slot_reg[1], -1)
  assert_eq(cache.slot_reg[2], 1)
  assert_eq(cache.slot_reg[3], -1)
  cache.truncate(1)
  assert_true(cache.gpr.on_stack(0))
  ignore(cache.pop())
  assert_true(cache.gpr.is_free(0))
}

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
      assert_true(cache.reconcile_locals_to(target) is None)
      let expected = Asm::new(arm)
      expected.bank_slot(bank, regs[2], 3 * 8, true)
      expected.bank_slot(bank, regs[3], 4 * 8, true)
      expected.bank_mov(bank, 0, regs[0])
      expected.bank_mov(bank, regs[0], regs[1])
      expected.bank_mov(bank, regs[1], 0)
      expected.bank_slot(bank, regs[3], 5 * 8, false)
      assert_eq(out.code(), expected.code())
      cache.restore_locals_snapshot(target)
      assert_true(cache.matches_locals_snapshot(target))
      for pid, slot in [2, 1, 3, 5] {
        assert_eq(cache.slot_reg[slot], pid)
      }
      assert_eq(cache.slot_reg[4], -1)
      assert_eq(cache.pool(bank).dirty, 2)
    }
  }
}

///|
test "Nova joins drain a register chain before a cycle and restore sparse bindings" {
  for arm in [true, false] {
    let out = Asm::new(arm)
    let cache = CacheState::new(out, [F32, F64, F32, F64, F32], [], false)
    let regs = cache.fpr.regs
    for (pid, slot) in [(0, 2), (1, 1), (3, 3), (4, 4)] {
      cache.bind_local_bank(FprBank, slot, pid, slot % 2 == 0, dirty=false)
    }
    let target = cache.snapshot_locals()
    cache.clear_locals()
    for pid in 0..<5 {
      cache.bind_local_bank(FprBank, pid + 1, pid, pid % 2 == 1, dirty=false)
    }
    // A previous join may leave data outside the active destination mask.
    cache.reconcile_scratch[2] = 0
    assert_true(cache.reconcile_locals_to(target) is None)
    let expected = Asm::new(arm)
    expected.bank_mov(FprBank, regs[4], regs[3])
    expected.bank_mov(FprBank, regs[3], regs[2])
    expected.bank_mov(FprBank, 0, regs[0])
    expected.bank_mov(FprBank, regs[0], regs[1])
    expected.bank_mov(FprBank, regs[1], 0)
    assert_eq(out.code(), expected.code())
    cache.restore_locals_snapshot(target)
    assert_eq(cache.fpr.local_mask, 0b11011)
    assert_eq(cache.fpr_wide_mask & cache.fpr.local_mask, 0b10001)
    assert_eq(cache.fpr.local_slot[2], -1)
    assert_eq(cache.slot_reg[3], 3)
    assert_eq(cache.slot_reg[4], 4)
    assert_eq(cache.slot_reg[5], -1)
    cache.restore_locals_snapshot(empty_locals_snapshot())
    assert_eq(cache.fpr.local_mask, 0)
    for slot in 1..<6 {
      assert_eq(cache.slot_reg[slot], -1)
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

///|
test "Nova consumes the last loop scratch register without evicting a dirty local" {
  for arm in [true, false] {
    let saved_regs = if arm { arm_saved_loop } else { x64_saved_14_15 }
    let cache = CacheState::new(
      Asm::new(arm, saved_regs~),
      Array::make(12, I64),
      [],
      false,
      saved_gprs=true,
    )
    let pool = cache.gpr
    let last = pool.regs.length() - 1
    for pid in 0..<last {
      pool.bind_local(cache.slot_reg, pid + 1, pid, dirty=true)
    }
    cache.apply_loop_affinity(cache.snapshot_locals())
    let dirty = pool.dirty
    cache.local_get(0)
    cache.local_get(last)
    assert_eq(cache.slot_reg[last + 1], -1)
    cache.binary(Add, true, target_slot=no_slot_hint)
    assert_true(cache.pop() is Reg(r) && r == pool.regs[last])
    assert_true(pool.is_free(last))
    assert_eq(pool.dirty, dirty)
    // A loop binding must still return to its own free register.
    pool.evict_local(cache.out, cache.slot_reg, 0)
    cache.local_get(last)
    cache.local_get(0)
    assert_eq(cache.slot_reg[1], 0)
  }
}

///|
test "Nova leaves room for two inputs and a result in saved GPR loops" {
  for saved in [false, true] {
    let saved_regs = if saved { arm_saved_loop } else { arm_saved_none }
    let cache = CacheState::new(
      Asm::new(true, saved_regs~),
      Array::make(12, I64),
      [],
      false,
      saved_gprs=saved,
    )
    let pool = cache.gpr
    let seed = LoopSeedSet::new()
    // A resident seed should not displace another dirty local just
    // to increase the scratch budget.
    for pid in 0..<(pool.regs.length() - 2) {
      pool.bind_local(cache.slot_reg, pid + 1, pid, dirty=true)
    }
    seed.record(1, is_write=true, allow_new=true)
    cache.preseed_loop_pool(GprBank, seed)
    assert_eq(pool.regs.length() - pool.local_mask.popcnt(), 2)
    pool.clear_all(cache.slot_reg)
    for slot in 2..<=12 {
      seed.record(slot, is_write=true, allow_new=true)
    }
    cache.preseed_loop_pool(GprBank, seed)
    let reserve = if saved { 3 } else { 2 }
    assert_eq(pool.regs.length() - pool.local_mask.popcnt(), reserve)
  }
}

///|
test "Nova forward joins defer missing clean locals but reload dirty ones" {
  for arm in [true, false] {
    for bank in [GprBank, FprBank] {
      let out = Asm::new(arm)
      let ty : @native.ValueType = if bank == GprBank { I64 } else { F64 }
      let cache = CacheState::new(out, Array::make(3, ty), [], false)
      let pool = cache.pool(bank)
      cache.bind_local_bank(bank, 1, 0, true, dirty=false)
      cache.bind_local_bank(bank, 2, 1, true, dirty=true)
      let target = cache.snapshot_locals()
      cache.clear_locals()
      cache.bind_local_bank(bank, 3, 0, true, dirty=true)
      guard cache.reconcile_locals_to(target, forward=true) is Some(join) else {
        fail("expected a reduced join")
      }
      let expected = Asm::new(arm)
      expected.bank_slot(bank, pool.regs[0], 24, true)
      expected.bank_slot(bank, pool.regs[1], 16, false)
      assert_eq(out.code(), expected.code())
      cache.restore_locals_snapshot(join)
      assert_eq(pool.local_mask, 2)
      assert_eq(pool.local_slot[0], -1)
      assert_eq(cache.slot_reg[3], -1)
      assert_eq(cache.slot_reg[1], -1)
      assert_eq(cache.slot_reg[2], 1)
      // A later edge that changed the dropped local must write it back.
      cache.bind_local_bank(bank, 1, 0, true, dirty=true)
      assert_true(cache.reconcile_locals_to(join, forward=true) is None)
      expected.bank_slot(bank, pool.regs[0], 8, true)
      assert_eq(out.code(), expected.code())
      // Inside a loop the clean binding is still needed at the backedge.
      cache.clear_locals()
      cache.apply_loop_affinity(target)
      assert_true(cache.reconcile_locals_to(target, forward=true) is None)
      expected.bank_slot(bank, pool.regs[0], 8, false)
      expected.bank_slot(bank, pool.regs[1], 16, false)
      assert_eq(out.code(), expected.code())
    }
  }
}

///|
test "Nova moves a join source before reloading its register" {
  for arm in [true, false] {
    for bank in [GprBank, FprBank] {
      let out = Asm::new(arm)
      let ty : @native.ValueType = if bank == GprBank { I64 } else { F64 }
      let cache = CacheState::new(out, Array::make(6, ty), [], false)
      let pool = cache.pool(bank)
      for pid, slot in [5, 2, 3, 4] {
        cache.bind_local_bank(bank, slot, pid, true, dirty=slot != 3)
      }
      let target = cache.snapshot_locals()
      cache.clear_locals()
      cache.bind_local_bank(bank, 2, 0, true, dirty=true)
      cache.bind_local_bank(bank, 6, 1, true, dirty=true)
      // Drop the missing clean slot 3 and dead slot 4. Register 0 supplies
      // slot 2 to register 1 before receiving slot 5 from the stack.
      guard cache.reconcile_locals_to(target, forward=true, dead_slots=1UL << 4)
        is Some(join) else {
        fail("expected two dropped bindings")
      }
      let expected = Asm::new(arm)
      expected.bank_slot(bank, pool.regs[1], 6 * 8, true)
      expected.bank_mov(bank, pool.regs[1], pool.regs[0])
      expected.bank_slot(bank, pool.regs[0], 5 * 8, false)
      assert_eq(out.code(), expected.code())
      cache.restore_locals_snapshot(join)
      assert_eq(pool.local_mask, 3)
      assert_eq(cache.slot_reg[5], 0)
      assert_eq(cache.slot_reg[2], 1)
    }
  }
}

///|
test "Nova reloads large frames into a free saved GPR outside loop bindings" {
  for arm in [true, false] {
    let saved_regs = if arm { arm_saved_loop } else { x64_saved_14_15 }
    let cache = CacheState::new(
      Asm::new(arm, saved_regs~),
      Array::make(13, I64),
      [],
      false,
      saved_gprs=true,
    )
    let pool = cache.gpr
    pool.clock = (pool.all_mask & cache.saved_gpr_mask.lnot()).ctz()
    cache.local_get(0)
    let pid = cache.slot_reg[1]
    assert_true(pid >= 0 && (cache.saved_gpr_mask & (1 << pid)) != 0)
    let pc = cache.out.pc()
    cache.flush_all_locals(keep_gprs=cache.saved_gpr_mask)
    cache.local_get(0)
    assert_eq(cache.out.pc(), pc)
    assert_eq(pool.extra_refs[pid], 1)
  }
}

///|
test "Nova removes dead join transfers without aliasing higher frame slots" {
  for arm in [true, false] {
    for bank in [GprBank, FprBank] {
      let out = Asm::new(arm)
      let ty : @native.ValueType = if bank == GprBank { I64 } else { F64 }
      let cache = CacheState::new(out, Array::make(66, ty), [], false)
      let pool = cache.pool(bank)
      cache.bind_local_bank(bank, 1, 0, true, dirty=true)
      cache.bind_local_bank(bank, 65, 1, true, dirty=true)
      let target = cache.snapshot_locals()
      cache.clear_locals()
      cache.bind_local_bank(bank, 2, 0, true, dirty=true)
      cache.bind_local_bank(bank, 66, 1, true, dirty=true)
      guard cache.reconcile_locals_to(target, forward=true, dead_slots=6UL)
        is Some(join) else {
        fail("expected the dead binding to be removed")
      }
      let expected = Asm::new(arm)
      expected.bank_slot(bank, pool.regs[1], 66 * 8, true)
      expected.bank_slot(bank, pool.regs[1], 65 * 8, false)
      assert_eq(out.code(), expected.code())
      cache.restore_locals_snapshot(join)
      assert_eq(pool.local_mask, 2)
      assert_eq(pool.dirty, 2)
      assert_eq(cache.slot_reg[1], -1)
      assert_eq(cache.slot_reg[65], 1)
    }
  }
}

///|
test "Nova local slots exclude the result pointer and account for vector widths" {
  for result_area in [false, true] {
    let out = Asm::new(true)
    let scalar = CacheState::new(out, [I32, GcRef64], [F64], result_area)
    assert_true(scalar.single_slot_locals)
    for i in 0..<3 {
      assert_eq(scalar.local_slot(i), i + 1)
    }
    let mixed = CacheState::new(out, [V128, I32], [V128, F64], result_area)
    assert_false(mixed.single_slot_locals)
    for i, slot in [1, 3, 4, 6] {
      assert_eq(mixed.local_slot(i), slot)
    }
  }
}
