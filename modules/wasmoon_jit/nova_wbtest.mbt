///|
test "Nova refill excludes small or straight-line bodies and bounds large ones" {
  let budget = Some(32_000_000)
  assert_eq(nova_refill_budget(None, 65536, 64), 0L)
  assert_eq(nova_refill_budget(Some(1), 65536, 64), 0L)
  assert_eq(nova_refill_budget(budget, 12 * 1024, 64), 0L)
  assert_eq(nova_refill_budget(budget, 65536, 1), 0L)
  assert_eq(nova_refill_budget(budget, 65536, 12), 0L)
  let extra = nova_refill_budget(budget, 65536, 13)
  assert_true(extra > 0L)
  assert_eq(extra, nova_refill_budget(budget, 13 * 1024, 64))
  let largest = nova_refill_budget(budget, 0x7fffffff, 0x7fffffff)
  assert_true(largest > extra && largest < 64_000_000L)
  assert_eq(largest & 1L, 0L)
}
