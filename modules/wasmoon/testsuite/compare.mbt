///|
#derive(Debug)
pub(all) enum CompareMode {
  Jit
  Nova
  Osr
}

///|
/// Result of comparing JIT and interpreter execution
struct CompareResult {
  jit_result : Result[Array[@types.Value], String]
  interp_result : Result[Array[@types.Value], String]
  match_ : Bool
}

///|
/// Return whether both execution paths failed with the expected trap text.
pub fn compare_result_errors_contain(
  result : CompareResult,
  expected : String,
) -> Bool {
  match (result.jit_result, result.interp_result) {
    (Err(jit_error), Err(interp_error)) =>
      jit_error.contains(expected) && interp_error.contains(expected)
    _ => false
  }
}

///|
pub impl Show for CompareResult with fn output(self, logger) {
  if self.match_ {
    logger.write_string("matched")
  } else {
    logger.write_string(self.to_string())
  }
}

///|
/// Compare two runtime values for equality
fn values_equal(actual : @types.Value, expected : @types.Value) -> Bool {
  match (actual, expected) {
    (I32(a), I32(e)) => a == e
    (I64(a), I64(e)) => a == e
    (F32(a), F32(e)) =>
      // Handle NaN comparison
      if a.is_nan() && e.is_nan() {
        true
      } else {
        a.reinterpret_as_uint() == e.reinterpret_as_uint()
      }
    (F64(a), F64(e)) =>
      // Handle NaN comparison
      if a.is_nan() && e.is_nan() {
        true
      } else {
        a.reinterpret_as_uint64() == e.reinterpret_as_uint64()
      }
    (Null, Null) => true
    (FuncRef(a), FuncRef(e)) => a == e
    (ExternRef(a), ExternRef(e)) => a == e
    (V128(a), V128(e)) => a.length() == 16 && a == e
    _ => false
  }
}

///|
/// Compare two Value arrays for equality
fn values_array_equal(a : Array[@types.Value], b : Array[@types.Value]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if !values_equal(a[i], b[i]) {
      return false
    }
  }
  true
}

///|
/// Run a function with both JIT and interpreter, compare results
/// source: WAT source code (must be a complete module)
/// func_name: name of the exported function to call
/// args: arguments to pass to the function
pub fn compare_jit_interp(
  source : String,
  func_name : String,
  args : Array[@types.Value],
  mode~ : CompareMode = Jit,
) -> CompareResult {
  // Parse the WAT source
  let mod_ = @wat.parse(source) catch {
    e => {
      let err = "Failed to parse WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }

  @validator.validate_module(mod_) catch {
    e => {
      let err = "Failed to validate WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }

  // Find the function index by name
  let func_idx = @wasmoon_compiler.find_exported_func_idx(mod_, func_name)
  guard func_idx is Some(idx) else {
    let err = "Function '\{func_name}' not found"
    return { jit_result: Err(err), interp_result: Err(err), match_: false, }
  }

  let body_index = idx - @types.count_func_imports(mod_.imports)
  guard body_index >= 0 else {
    let error = "Expected a defined function"
    return { jit_result: Err(error), interp_result: Err(error), match_: false, }
  }

  // Each backend owns its parsed module graph. Closing an interpreter Store
  // releases arrays retained from that graph, so it must not share them with
  // the subsequent JIT run.
  let interp_mod = @wat.parse(source) catch {
    e => {
      let err = "Failed to parse interpreter WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }
  let interp_result = run_interp(interp_mod, func_name, args)

  let jit_result = run_jit(mod_, idx, args, mode~)

  // Compare results
  let match_ = match (jit_result, interp_result) {
    (Ok(jit_vals), Ok(interp_vals)) => values_array_equal(jit_vals, interp_vals)
    _ => false // Success parity never accepts an error from either engine.
  }
  { jit_result, interp_result, match_, }
}

///|
fn run_interp(
  mod_ : @types.Module,
  func_name : String,
  args : Array[@types.Value],
) -> Result[Array[@types.Value], String] {
  try {
    let linker = @runtime.Linker()
    defer linker.close()
    let store = linker.get_store()
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let result = @executor.call_exported_func(store, instance, func_name, args)
    Ok(result)
  } catch {
    e => Err("Interpreter error: \{e}")
  }
}

///|
fn run_jit(
  mod_ : @types.Module,
  func_idx : Int32,
  args : Array[@types.Value],
  mode~ : CompareMode = Jit,
) -> Result[Array[@types.Value], String] {
  try {
    let store = @runtime.Store::with_c_heap()
    let linker = @runtime.Linker::with_store(store)
    defer linker.close()
    if mode is (Nova | Osr) {
      let osr = mode is Osr
      let (instance, ctx) = @core_jit.instantiate_nova(
        store,
        @validator.ValidatedModule::new(mod_),
        linker.build_imports(),
        budget=if osr { Some(1) } else { None },
      )
      defer ctx.close()
      // Instantiation may have already tiered up a loop in the start function.
      let osr_before = ctx.jit_module.nova_osr_count()
      let values = ctx.call_core_func(store, instance, func_idx, args) catch {
        err => return Err(err.to_string())
      }
      let (baseline, optimized) = ctx.jit_module.nova_counts()
      if osr && ctx.jit_module.nova_osr_count() == osr_before {
        return Err("expected an OSR continuation")
      }
      guard baseline > 0 && (osr || optimized == 0) else {
        return Err("expected Nova baseline execution")
      }
      return Ok(values)
    }
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let (artifact, debug_db) = @wasmoon_jit.compile_module_to_jit(
      mod_,
      debug=false,
      dump_on_trap=false,
    ) catch {
      err => return Err("\{err}")
    }
    let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
    let jm = @jit.JITModule::load_with_import_resolver(
      loaded,
      @core_jit.build_func_signatures(mod_),
      @core_jit.jit_import_resolver(instance, store),
      function_names=@wasmoon_jit.build_jit_function_names(mod_),
      debug_db~,
    )
    let (jit_context, _) = @core_jit.bind_owned_jit_module_context(
      mod_,
      jm,
      instance,
      store,
      require_fiber_stack=true,
    )
    defer jit_context.close()
    Ok(jit_context.call_core_func(store, instance, func_idx, args))
  } catch {
    @core_jit.HostInvocation(err) => Err("JIT error: \{err}")
    @core_jit.Trap(_, msg) => Err("JIT error: \{msg}")
    e => Err("JIT error: \{e}")
  }
}

///|
/// Helper to format CompareResult for display
pub fn CompareResult::to_string(self : CompareResult) -> String {
  let jit_str = match self.jit_result {
    Ok(vals) => format_values(vals)
    Err(e) => "Error: \{e}"
  }
  let interp_str = match self.interp_result {
    Ok(vals) => format_values(vals)
    Err(e) => "Error: \{e}"
  }
  let match_str = if self.match_ { "MATCH" } else { "MISMATCH" }
  (
    $|JIT: \{jit_str}
    $|Interpreter: \{interp_str}
    $|Result: \{match_str}
  )
}

///|
pub fn CompareResult::matched(self : CompareResult) -> Bool {
  self.match_
}

///|
fn format_values(vals : Array[@types.Value]) -> String {
  if vals.is_empty() {
    return "(void)"
  }
  let parts : Array[String] = [ for v in vals => v.to_string() ]
  parts.join(", ")
}

///|
/// Helper to run interpreter only (no JIT comparison)
/// Useful for testing instructions that JIT doesn't fully support yet
pub fn run_interp_only(
  source : String,
  func_name : String,
  args : Array[@types.Value],
) -> Result[Array[@types.Value], String] {
  let mod_ = @wat.parse(source) catch {
    e => return Err("Failed to parse WAT: \{e}")
  }
  run_interp(mod_, func_name, args)
}

///|
test "compare_jit_interp: i32 add" {
  let source =
    #|(module
    #|  (func (export "add") (param i32 i32) (result i32)
    #|    (i32.add (local.get 0) (local.get 1))
    #|  )
    #|)
  let mod_ = @wat.parse(source) catch { _ => abort("parse failed") }
  let args = [@types.Value::I32(3), I32(5)]
  let jit_result = run_jit(mod_, 0, args)
  debug_inspect(jit_result, content="Ok([I32(8)])")
}
