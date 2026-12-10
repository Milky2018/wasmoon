///|
#cfg(platform="windows")
fn cpu_clock_always_sub_ms() -> Bool {
  false
}

///|
#cfg(not(platform="windows"))
fn cpu_clock_always_sub_ms() -> Bool {
  true
}

///|
test "CPU clocks expose positive resolution and monotonic consumed CPU time" {
  let memory = @runtime.Memory(1, None)
  for clock in [2, 3] {
    inspect(@wasi.clock_res_get(memory, clock, 0), content="0")
    let resolution = memory.read_i64(0)
    assert_true(resolution > 0L)
    if cpu_clock_always_sub_ms() {
      assert_true(resolution <= 10_000L)
    }
    inspect(@wasi.clock_time_get(memory, clock, 0L, 0), content="0")
    let before = memory.read_i64(0)
    inspect(@wasi.sched_yield(), content="0")
    inspect(@wasi.clock_time_get(memory, clock, 0L, 0), content="0")
    assert_true(memory.read_i64(0) >= before)
  }
}

///|
test "realtime and monotonic clocks observe sub-millisecond granularity" {
  let memory = @runtime.Memory(1, None)
  for clock in [0, 1] {
    inspect(@wasi.clock_res_get(memory, clock, 0), content="0")
    let resolution = memory.read_i64(0)
    assert_true(resolution > 0L)
    // GetSystemTimePreciseAsFileTime, QPC, and Unix clock_gettime all report
    // <= 1 us resolution, whereas the legacy Windows realtime fallback reported
    // 1 ms and stepped only on OS timer ticks (>= 0.5 ms..15.625 ms).
    assert_true(resolution <= 10_000L)
  }

  inspect(@wasi.clock_time_get(memory, 1, 0L, 0), content="0")
  let budget_start = memory.read_i64(0)
  inspect(@wasi.clock_time_get(memory, 0, 0L, 8), content="0")
  let mut prev_realtime = memory.read_i64(8)
  let mut sub_ms_steps = 0
  while sub_ms_steps < 3 {
    inspect(@wasi.clock_time_get(memory, 0, 0L, 8), content="0")
    let now_realtime = memory.read_i64(8)
    let delta = now_realtime - prev_realtime
    if delta > 0L && delta < 100_000L {
      sub_ms_steps += 1
    }
    if now_realtime != prev_realtime {
      prev_realtime = now_realtime
    }
    inspect(@wasi.clock_time_get(memory, 1, 0L, 16), content="0")
    if memory.read_i64(16) - budget_start >= 50_000_000L {
      break
    }
  }
  assert_eq(sub_ms_steps, 3)
}

///|
test "high-resolution CPU clocks track sub-tick active execution" {
  let memory = @runtime.Memory(1, None)
  inspect(@wasi.clock_res_get(memory, 2, 0), content="0")
  let proc_res = memory.read_i64(0)
  inspect(@wasi.clock_res_get(memory, 3, 8), content="0")
  let thread_res = memory.read_i64(8)
  assert_true(proc_res > 0L && thread_res > 0L)
  let high_res = proc_res <= 10_000L
  assert_eq(high_res, thread_res <= 10_000L)
  if cpu_clock_always_sub_ms() {
    assert_true(high_res)
  }
  // Windows ARM64 and x86 guests without architectural invariant TSC retain
  // the OS tick backend (~15.625 ms); skip sub-millisecond delta assertions
  // only when that fallback backend is active.
  if !high_res {
    return
  }

  inspect(@wasi.clock_time_get(memory, 1, 0L, 0), content="0")
  let mono_start = memory.read_i64(0)
  inspect(@wasi.clock_time_get(memory, 2, 0L, 8), content="0")
  let proc_start = memory.read_i64(8)
  inspect(@wasi.clock_time_get(memory, 3, 0L, 16), content="0")
  let thread_start = memory.read_i64(16)
  let mut acc = 1UL
  let mut rounds = 0
  while true {
    for _ in 0..<4096 {
      acc = acc * 6364136223846793005UL + 1442695040888963407UL
    }
    rounds += 1
    inspect(@wasi.clock_time_get(memory, 1, 0L, 24), content="0")
    if rounds >= 8 && memory.read_i64(24) - mono_start >= 2_000_000L {
      break
    }
  }
  inspect(@wasi.clock_time_get(memory, 3, 0L, 32), content="0")
  let thread_end = memory.read_i64(32)
  inspect(@wasi.clock_time_get(memory, 2, 0L, 40), content="0")
  let proc_end = memory.read_i64(40)
  inspect(@wasi.clock_time_get(memory, 1, 0L, 48), content="0")
  let mono_end = memory.read_i64(48)
  // Keep `acc` observable through memory so the loop is never dead-code eliminated.
  memory.write_i64(56, acc.reinterpret_as_int64())
  let mono_delta = mono_end - mono_start
  let thread_delta = thread_end - thread_start
  let proc_delta = proc_end - proc_start
  assert_true(thread_delta > 0L)
  assert_true(proc_delta > 0L)
  assert_true(thread_delta <= mono_delta + 500_000L)

  // ProcessCPUTimeId alone must also observe sub-millisecond active work on
  // the calling thread without an intervening context switch or thread-clock
  // query.
  inspect(@wasi.clock_time_get(memory, 2, 0L, 64), content="0")
  let proc_only_start = memory.read_i64(64)
  inspect(@wasi.clock_time_get(memory, 1, 0L, 72), content="0")
  let short_mono_start = memory.read_i64(72)
  while true {
    for _ in 0..<2048 {
      acc = acc * 6364136223846793005UL + 1442695040888963407UL
    }
    inspect(@wasi.clock_time_get(memory, 1, 0L, 80), content="0")
    if memory.read_i64(80) - short_mono_start >= 200_000L {
      break
    }
  }
  inspect(@wasi.clock_time_get(memory, 2, 0L, 88), content="0")
  let proc_only_end = memory.read_i64(88)
  memory.write_i64(56, acc.reinterpret_as_int64())
  assert_true(proc_only_end > proc_only_start)
}

///|
test "signal policy denies by default and never sees invalid tags" {
  inspect(@wasi.proc_raise_impl(15), content="58")
  let observed : Array[Int32] = []
  let context = @wasi.WasiContextBuilder()
    .signal_handler(signal => {
      observed.push(signal)
      if signal == 0 {
        @wasi.raise_host_signal(signal)
      } else {
        63
      }
    })
    .build()
  inspect(@wasi.proc_raise_impl(0, handler=context.signal_handler), content="0")
  inspect(
    @wasi.proc_raise_impl(15, handler=context.signal_handler),
    content="63",
  )
  inspect(
    @wasi.proc_raise_impl(31, handler=context.signal_handler),
    content="28",
  )
  assert_eq(observed, [0, 15])
}
