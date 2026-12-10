///|
let wast_jit_compiled_modules : Ref[Int32] = { val: 0, }

///|
let wast_jit_compiled_functions : Ref[Int32] = { val: 0, }

///|
let wast_jit_attempts : Ref[Int32] = { val: 0, }

///|
fn is_truthy_env(v : String) -> Bool {
  v == "1" || v == "true" || v == "TRUE" || v == "yes" || v == "YES"
}

///|
/// Run a WAST test script
fn run_wast(
  wast_path : String,
  use_jit~ : Bool,
  show_success~ : Bool,
  bulk_memory~ : Bool,
  stack_switching~ : Bool,
  nan_canonicalization~ : Bool,
  wasmtime_validation~ : Bool,
  formbt~ : Bool,
) -> Int32 {
  wast_jit_compiled_modules.val = 0
  wast_jit_compiled_functions.val = 0
  wast_jit_attempts.val = 0
  // Read WAST file
  let content = @fs.read_file_to_string(wast_path) catch {
    IOError(message) => {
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
  let jit_status = if use_jit { "enabled" } else { "disabled" }
  println("JIT: \{jit_status}")
  println("=".repeat(50))

  // Run WAST commands with JIT compiler callback
  let jit_compiler : @core_jit.JITCompiler? = if use_jit {
    Some(
      JITCompiler((mod_, instance, store) => {
        try_compile_jit(mod_, instance, store, formbt)
      }),
    )
  } else {
    None
  }
  let result = @wast.run_wast_commands(
    script,
    use_jit~,
    show_success~,
    bulk_memory~,
    stack_switching~,
    nan_canonicalization~,
    wasmtime_validation~,
    jit_compiler~,
    register_named_modules=match
      @env.get_env_var("WASMOON_WAST_REGISTER_NAMED_MODULES") {
      Some(value) => is_truthy_env(value)
      None => false
    },
  )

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
    println(
      "WAST JIT trace: attempts=\{wast_jit_attempts.val} compiled_modules=\{wast_jit_compiled_modules.val} compiled_functions=\{wast_jit_compiled_functions.val}",
    )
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

///|
fn try_compile_jit(
  mod_ : @types.Module,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  formbt : Bool,
) -> Result[@core_jit.JITModuleContext, String] {
  wast_jit_attempts.val += 1
  compile_native_module_context(
    mod_,
    instance,
    store,
    0, // Keep WAST compilation within the unchanged harness deadlines.
    fn(compiled_functions) {
      wast_jit_compiled_modules.val += 1
      wast_jit_compiled_functions.val += compiled_functions
    },
    fn(_error) { false },
    formbt~,
  ).map_err(message => "WAST " + message)
}

///|
/// Run testsuite with a WAST file
pub fn run_testsuite(
  wast_path : String,
  use_jit~ : Bool,
  show_success~ : Bool,
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  wasmtime_validation~ : Bool = false,
  formbt~ : Bool = false,
) -> Int32 {
  run_wast(
    wast_path,
    use_jit~,
    show_success~,
    bulk_memory~,
    stack_switching~,
    nan_canonicalization~,
    wasmtime_validation~,
    formbt~,
  )
}
