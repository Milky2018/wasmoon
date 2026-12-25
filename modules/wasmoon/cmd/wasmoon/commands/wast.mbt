///|
fn is_truthy_env(v : String) -> Bool {
  v == "1" || v == "true" || v == "TRUE" || v == "yes" || v == "YES"
}

///|
/// Run a WAST test script
pub async fn run_testsuite(
  wast_path : String,
  engine~ : Engine,
  show_success~ : Bool,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  nan_canonicalization~ : Bool = false,
  wasmtime_validation~ : Bool = false,
  formbt~ : Bool = false,
) -> Int32 {
  // Read WAST file
  let content = @utf8.decode_lossy(@fs.read_binary(wast_path)) catch {
    message => {
      @logger.error("reading file: \{message}")
      return 1
    }
  }

  // Parse WAST script
  let script = @wast.parse(content) catch {
    e => {
      @logger.error("parsing WAST: \{e}")
      return 1
    }
  }

  // Only now that there is a script to run: this heading introduces the
  // report below it, and a heading with no report reads like a run that was
  // cut short rather than one that never started.
  println("Running WAST script: \{wast_path}")
  println("Engine: \{engine.name()}")
  println("=".repeat(50))

  let stats = @wast.WastNativeStats::new()
  let mut last_compile_metrics = None
  let on_module_bound : ((@core_jit.JITModuleContext, @runtime.Store) -> Unit)? = if engine
    is Eager &&
    @perf.enabled() {
    Some(fn(_, _) { last_compile_metrics = Some(@perf.export_json()) })
  } else {
    None
  }
  let result = @wast.run_wast_commands(
    script,
    engine~,
    formbt~,
    show_success~,
    features~,
    nan_canonicalization~,
    wasmtime_validation~,
    stats~,
    on_module_bound~,
    register_named_modules=match
      @env.get_env_var("WASMOON_WAST_REGISTER_NAMED_MODULES") {
      Some(value) => is_truthy_env(value)
      None => false
    },
  )

  if last_compile_metrics is Some(report) {
    write_compile_metrics(report)
  }

  // Print results
  println("")
  println("Results:")
  println("  Passed:  \{result.passed}")
  println("  Failed:  \{result.failed}")
  println("  Skipped: \{result.skipped}")
  if result.failures.length() > 0 {
    println("")
    println("Failures:")
    for failure in result.failures {
      println("  - \{failure}")
    }
  }
  if (match @env.get_env_var("WASMOON_WAST_JIT_TRACE") {
      Some(v) => is_truthy_env(v)
      None => false
    }) {
    if engine is (Tiered | Nova) {
      println(
        "WAST \{engine.name()} trace: attempts=\{stats.attempts} bound_modules=\{stats.compiled_modules}",
      )
    } else {
      println(
        "WAST JIT trace: attempts=\{stats.attempts} compiled_modules=\{stats.compiled_modules} compiled_functions=\{stats.compiled_functions}",
      )
    }
  }
  println("=".repeat(50))
  // A test runner reports its verdict through its exit status. Printing the
  // tally and exiting 0 makes every failure invisible to `set -e`, to `&&`
  // chains, and to any harness that does not parse this text — which is why
  // `scripts/run_all_wast.mbtx` had to infer the verdict from stdout.
  if result.failed > 0 {
    return 1
  }
  0
}
