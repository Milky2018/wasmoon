///|
#derive(Debug)
pub(all) enum CompareMode {
  All
  Jit
  Tiered
  Nova
  Osr
}

///|
/// Result of comparing JIT and interpreter execution
struct CompareResult {
  jit_result : Result[Array[@types.Value], String]
  tiered_result : Result[Array[@types.Value], String]?
  nova_result : Result[Array[@types.Value], String]?
  interp_result : Result[Array[@types.Value], String]
  match_ : Bool
}

///|
/// Return whether every active execution path failed with the expected trap text.
pub fn compare_result_errors_contain(
  result : CompareResult,
  expected : String,
) -> Bool {
  let base_ok = match (result.jit_result, result.interp_result) {
    (Err(jit_error), Err(interp_error)) =>
      jit_error.contains(expected) && interp_error.contains(expected)
    _ => false
  }
  if !base_ok {
    return false
  }
  let tiered_ok = match result.tiered_result {
    None => true
    Some(Err(tiered_error)) => tiered_error.contains(expected)
    Some(Ok(_)) => false
  }
  if !tiered_ok {
    return false
  }
  match result.nova_result {
    None => true
    Some(Err(nova_error)) => nova_error.contains(expected)
    Some(Ok(_)) => false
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
/// Compare two runtime values for equality across independent Stores.
fn values_equal(
  actual : @types.Value,
  expected : @types.Value,
  actual_func_addrs~ : ReadOnlyArray[Int32] = [],
  expected_func_addrs~ : ReadOnlyArray[Int32] = [],
) -> Bool {
  match (actual, expected) {
    (I32(a), I32(e)) => a == e
    (I64(a), I64(e)) => a == e
    (I31(a), I31(e)) => a == e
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
    (FuncRef(a), FuncRef(e)) =>
      match (actual_func_addrs.search(a), expected_func_addrs.search(e)) {
        (Some(actual_idx), Some(expected_idx)) => actual_idx == expected_idx
        (None, None) => a == e
        _ => false
      }
    (ExternRef(a), ExternRef(e)) => a == e
    (V128(a), V128(e)) =>
      @types.v128_to_int64_pair(a) == @types.v128_to_int64_pair(e)
    _ => false
  }
}

///|
/// Compare two Value arrays for equality
fn values_array_equal(
  a : Array[@types.Value],
  b : Array[@types.Value],
  a_func_addrs~ : ReadOnlyArray[Int32] = [],
  b_func_addrs~ : ReadOnlyArray[Int32] = [],
) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if !values_equal(
        a[i],
        b[i],
        actual_func_addrs=a_func_addrs,
        expected_func_addrs=b_func_addrs,
      ) {
      return false
    }
  }
  true
}

///|
fn early_compare_error(mode : CompareMode, err : String) -> CompareResult {
  let opt_err = if mode is All { Some(Err(err)) } else { None }
  {
    jit_result: Err(err),
    tiered_result: opt_err,
    nova_result: opt_err,
    interp_result: Err(err),
    match_: false,
  }
}

///|
/// Run a function across JIT engines and the interpreter, comparing results.
/// By default (`CompareMode::All`), verifies `Eager`, `Tiered` (first-backedge
/// OSR), and `Nova` (pure baseline) against `Interp`.
pub fn compare_jit_interp(
  source : String,
  func_name : String,
  args : Array[@types.Value],
  mode~ : CompareMode = All,
) -> CompareResult {
  let mod_ = @wat.parse(source) catch {
    e => return early_compare_error(mode, "Failed to parse WAT: \{e}")
  }

  @validator.validate_module(mod_) catch {
    e => return early_compare_error(mode, "Failed to validate WAT: \{e}")
  }

  let func_idx = @wasmoon_compiler.find_exported_func_idx(mod_, func_name)
  guard func_idx is Some(idx) else {
    return early_compare_error(mode, "Function '\{func_name}' not found")
  }

  let body_index = idx - @types.count_func_imports(mod_.imports)
  guard body_index >= 0 else {
    return early_compare_error(mode, "Expected a defined function")
  }

  // Each backend owns an isolated module snapshot so closing an interpreter
  // Store never mutates arrays retained by subsequent JIT runs.
  let (interp_result, interp_addrs) = run_interp_with_addrs(
    mod_.snapshot(),
    func_name,
    args,
  )

  if mode is All {
    let (eager_result, eager_addrs) = run_jit_with_addrs(
      mod_.snapshot(),
      idx,
      args,
      mode=Jit,
    )
    let (tiered_result, tiered_addrs) = run_jit_with_addrs(
      mod_.snapshot(),
      idx,
      args,
      mode=Tiered,
      tier_budget=@core_jit.TEST_TIERED_BUDGET,
    )
    let (nova_result, nova_addrs) = run_jit_with_addrs(
      mod_,
      idx,
      args,
      mode=Nova,
    )
    let eager_match = match (eager_result, interp_result) {
      (Ok(jv), Ok(iv)) =>
        values_array_equal(
          jv,
          iv,
          a_func_addrs=eager_addrs,
          b_func_addrs=interp_addrs,
        )
      _ => false
    }
    let tiered_match = match (tiered_result, interp_result) {
      (Ok(tv), Ok(iv)) =>
        values_array_equal(
          tv,
          iv,
          a_func_addrs=tiered_addrs,
          b_func_addrs=interp_addrs,
        )
      _ => false
    }
    let nova_match = match (nova_result, interp_result) {
      (Ok(nv), Ok(iv)) =>
        values_array_equal(
          nv,
          iv,
          a_func_addrs=nova_addrs,
          b_func_addrs=interp_addrs,
        )
      _ => false
    }
    return {
      jit_result: eager_result,
      tiered_result: Some(tiered_result),
      nova_result: Some(nova_result),
      interp_result,
      match_: eager_match && tiered_match && nova_match,
    }
  }

  let (jit_result, jit_addrs) = run_jit_with_addrs(mod_, idx, args, mode~)
  let match_ = match (jit_result, interp_result) {
    (Ok(jit_vals), Ok(interp_vals)) =>
      values_array_equal(
        jit_vals,
        interp_vals,
        a_func_addrs=jit_addrs,
        b_func_addrs=interp_addrs,
      )
    _ => false // Success parity never accepts an error from either engine.
  }
  { jit_result, tiered_result: None, nova_result: None, interp_result, match_, }
}

///|
fn run_interp_with_addrs(
  mod_ : @types.Module,
  func_name : String,
  args : Array[@types.Value],
) -> (Result[Array[@types.Value], String], ReadOnlyArray[Int32]) {
  try {
    let linker = @runtime.Linker()
    defer linker.close()
    let store = linker.get_store()
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let addrs = instance.func_addrs
    let result = @executor.call_exported_func(store, instance, func_name, args)
    (Ok(result), addrs)
  } catch {
    e => (Err("Interpreter error: \{e}"), [])
  }
}

///|
fn run_jit_with_addrs(
  mod_ : @types.Module,
  func_idx : Int32,
  args : Array[@types.Value],
  mode~ : CompareMode = Jit,
  tier_budget? : Int32,
) -> (Result[Array[@types.Value], String], ReadOnlyArray[Int32]) {
  try {
    let store = @runtime.Store::with_c_heap()
    let linker = @runtime.Linker::with_store(store)
    defer linker.close()
    let (engine, effective_budget) : (@core_jit.Engine, Int32) = match mode {
      All | Jit => (Eager, @core_jit.DEFAULT_TIERED_BUDGET)
      Tiered => (Tiered, tier_budget.unwrap_or(@core_jit.DEFAULT_TIERED_BUDGET))
      Nova => (Nova, @core_jit.DEFAULT_TIERED_BUDGET)
      Osr => (Tiered, tier_budget.unwrap_or(@core_jit.TEST_TIERED_BUDGET))
    }
    let validated = @validator.ValidatedModule::new_with_context(mod_)
    let (instance, maybe_ctx) = @core_jit.instantiate_engine(
      store,
      validated,
      linker.build_imports(),
      engine~,
      tier_budget=effective_budget,
    )
    let ctx = maybe_ctx.unwrap()
    defer ctx.close()
    let addrs = instance.func_addrs
    // Instantiation may have already tiered up a loop in the start function.
    let osr_before = ctx.jit_module.nova_osr_count()
    let values = ctx.call_core_func(store, instance, func_idx, args)
    if mode is (Nova | Osr) {
      let osr = mode is Osr
      let (baseline, optimized) = ctx.jit_module.nova_counts()
      if osr && ctx.jit_module.nova_osr_count() == osr_before {
        return (Err("expected an OSR continuation"), addrs)
      }
      guard baseline > 0 && (osr || optimized == 0) else {
        return (Err("expected Nova baseline execution"), addrs)
      }
    }
    (Ok(values), addrs)
  } catch {
    @core_jit.HostInvocation(err) => (Err("JIT error: \{err}"), [])
    @core_jit.Trap(_, msg) => (Err("JIT error: \{msg}"), [])
    e => (Err("JIT error: \{e}"), [])
  }
}

///|
fn run_jit(
  mod_ : @types.Module,
  func_idx : Int32,
  args : Array[@types.Value],
  mode~ : CompareMode = Jit,
) -> Result[Array[@types.Value], String] {
  run_jit_with_addrs(mod_, func_idx, args, mode~).0
}

///|
fn format_compare_side(result : Result[Array[@types.Value], String]) -> String {
  match result {
    Ok(vals) => format_values(vals)
    Err(e) => "Error: \{e}"
  }
}

///|
/// Helper to format CompareResult for display
pub fn CompareResult::to_string(self : CompareResult) -> String {
  let jit_str = format_compare_side(self.jit_result)
  let interp_str = format_compare_side(self.interp_result)
  let match_str = if self.match_ { "MATCH" } else { "MISMATCH" }
  if !self.match_ &&
    (self.tiered_result is Some(_) || self.nova_result is Some(_)) {
    let lines = ["JIT: \{jit_str}"]
    if self.tiered_result is Some(tiered) {
      lines.push("Tiered: \{format_compare_side(tiered)}")
    }
    if self.nova_result is Some(nova) {
      lines.push("Nova: \{format_compare_side(nova)}")
    }
    lines.push("Interpreter: \{interp_str}")
    lines.push("Result: \{match_str}")
    lines.join("\n")
  } else {
    (
      $|JIT: \{jit_str}
      $|Interpreter: \{interp_str}
      $|Result: \{match_str}
    )
  }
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
  run_interp_with_addrs(mod_, func_name, args).0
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
