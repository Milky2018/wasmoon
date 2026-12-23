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
  let use_jit = !(engine is Interp)
  let use_nova = engine is (Tiered | Nova)
  println("Engine: \{engine.name()}")
  println("=".repeat(50))

  let mut compiled_modules = 0
  let mut compiled_functions = 0
  let mut attempts = 0
  let mut last_compile_metrics = None
  // Run WAST commands with JIT compiler callback
  let jit_compiler : @core_jit.JITCompiler? = if use_jit {
    Some(
      JITCompiler((mod_, instance, store) => {
        attempts += 1
        if use_nova {
          // Tiered exercises OSR at the first backedge. Nova never promotes.
          // Cooperative WAST threads require poll sites in both modes.
          try {
            let ctx = @core_jit.bind_nova(
              store,
              @validator.ValidatedModule::new_with_context(mod_, features~),
              instance,
              budget=if engine is Tiered { Some(1) } else { None },
              enable_cancellation=true,
              formbt=engine is Tiered && formbt,
              source_module=None,
              instruction_sources=[],
            )
            compiled_modules += 1
            return Ok(ctx)
          } catch {
            e => return Err("WAST \{engine.name()}: \{e}")
          }
        }
        compile_native_module_context(
          mod_,
          instance,
          store,
          fn(count) {
            compiled_modules += 1
            compiled_functions += count
            if @perf.enabled() {
              last_compile_metrics = Some(@perf.export_json())
            }
          },
          formbt~,
          features~,
        ).map_err(message => "WAST " + message)
      }),
    )
  } else {
    None
  }
  let result = @wast.run_wast_commands(
    script,
    use_jit~,
    show_success~,
    features~,
    nan_canonicalization~,
    wasmtime_validation~,
    jit_compiler~,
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
    if use_nova {
      println(
        "WAST \{engine.name()} trace: attempts=\{attempts} bound_modules=\{compiled_modules}",
      )
    } else {
      println(
        "WAST JIT trace: attempts=\{attempts} compiled_modules=\{compiled_modules} compiled_functions=\{compiled_functions}",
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

///|
fn build_export_compile_mask(mod_ : @types.Module) -> Array[Bool]? {
  let roots = []
  for exported in mod_.exports {
    if exported.desc is Func(index) {
      roots.push(index)
    }
  }
  build_compile_mask(mod_, roots)
}
