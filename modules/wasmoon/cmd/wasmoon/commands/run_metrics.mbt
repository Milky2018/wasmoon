///|
// Private to the command implementation: these boundaries describe run_with_options,
// not the reusable compiler's stage model. Collection never changes cache policy.
priv struct RunMetrics {
  path : String
  origin : @perf.PerfTick
  mut last_us : Int64
  phases : Map[String, Int64]
  mut native_heap : Bool
  mut wasi : Bool
}

///|
fn begin_run_metrics() -> RunMetrics? {
  @env.get_env_var("WASMOON_RUN_METRICS_FILE").map(path => {
    path,
    origin: @perf.tick_now(),
    last_us: 0L,
    phases: {},
    native_heap: false,
    wasi: false,
  })
}

///|
fn record_run_phase(metrics : RunMetrics?, name : String) -> Unit {
  if metrics is Some(m) {
    let now = @perf.elapsed_us(m.origin)
    m.phases[name] = m.phases.get(name).unwrap_or(0L) + (now - m.last_us)
    m.last_us = now
  }
}

///|
async fn finish_run_metrics(metrics : RunMetrics?) -> Unit noraise {
  if metrics is Some(m) {
    record_run_phase(metrics, "finish_or_early_return")
    let report : Json = {
      "schema_version": 2,
      "command_us": Json(m.last_us),
      "phases_us": Json(m.phases),
      "native_gc_heap": Json(m.native_heap),
      "wasip1": Json(m.wasi),
    }
    @fs.write_text(m.path, report.stringify()) catch {
      message => @logger.warn("Failed to write run metrics: \{message}")
    }
  }
}

///|
async fn write_compile_metrics(report : String) -> Unit noraise {
  let path = @env.get_env_var("WASMOON_PERF_METRICS_FILE").unwrap_or(
    "wasmoon-perf-metrics.json",
  )
  @fs.write_text(path, report) catch {
    err =>
      @logger.warn("Failed to write perf metrics report to '\{path}': \{err}")
  }
}
