// ============ Run All Optimizations ============

///|
/// Optimization level
/// - 0: No optimization
/// - 1: Inexpensive optimizations (constant folding, alias cleanup, DCE)
/// - 2: Default optimizations (adds acyclic rewrites, GVN, CFG transforms and short-loop arithmetic hoisting)
/// - 3: Aggressive optimizations (includes loop optimizations)
pub(all) enum OptLevel {
  O0 // No optimization
  O1 // Basic optimizations
  O2 // Default optimizations
  O3 // Aggressive optimizations
}

///|
/// Parse optimization level from integer
pub fn OptLevel::from_int(n : Int32) -> OptLevel {
  match n {
    0 => O0
    1 => O1
    3 => O3
    _ => O2 // Default
  }
}

///|
/// Count IR instructions in a function.
pub fn instruction_count(func : @milkir.Function) -> Int32 {
  let mut count = 0
  for block in func.blocks {
    count = count + block.instruction_count()
  }
  count
}

///|
fn run_opt_pass(
  func : @milkir.Function,
  pass_name : String,
  pass_fn : (@milkir.Function) -> OptResult,
) -> OptResult {
  if !perf_enabled() {
    return pass_fn(func)
  }
  let before = instruction_count(func)
  let tick = perf_tick_now()
  let result = pass_fn(func)
  let duration_us = perf_elapsed_us(tick)
  let after = instruction_count(func)
  perf_record_ir_pass(pass_name, before, after, result.changed, duration_us)
  result
}

///|
const O2_MEMORY_ANALYSIS_LIMIT : Int32 = 300

///|
const O3_MEMORY_ANALYSIS_LIMIT : Int32 = 1200

///|
fn acyclic_memory_work_budget(insts : Int32, level : OptLevel) -> Int32 {
  let limit = if level is O3 {
    O3_MEMORY_ANALYSIS_LIMIT
  } else {
    O2_MEMORY_ANALYSIS_LIMIT
  }
  if insts > limit {
    limit
  } else {
    insts
  }
}

///|
fn run_acyclic_optimization_pass_with_analysis_at_level(
  func : @milkir.Function,
  analysis : FunctionAnalysis,
  level : OptLevel,
) -> (Bool, OptResult) {
  let before = instruction_count(func)
  let perf_on = perf_enabled()
  let tick = if perf_on { perf_tick_now() } else { 0L }
  let optimize_stats = run_acyclic_optimization_with_budget_and_analysis(
    func,
    acyclic_memory_work_budget(before, level),
    analysis,
  )
  if perf_on {
    perf_record_ir_pass(
      "acyclic_optimize",
      before,
      instruction_count(func),
      optimize_stats.changed,
      perf_elapsed_us(tick),
      work_done=Some(optimize_stats.work_done),
      rewrite_apps=Some(optimize_stats.rewrite_applied),
      rewrite_attempts=Some(optimize_stats.rewrite_attempts),
      rewrite_created_insts=Some(optimize_stats.rewrite_created_instructions),
      budget_exhausted=Some(optimize_stats.budget_exhausted),
      value_lookup_probes=Some(optimize_stats.value_lookup_probes),
    )
  }
  (optimize_stats.rewrite_changed, { changed: optimize_stats.changed, })
}

///|
fn run_backend_mandatory_cleanup(
  func : @milkir.Function,
  analysis~ : FunctionAnalysis? = None,
) -> OptResult {
  let result = OptResult()
  let dce_result = run_opt_pass(func, "dce", eliminate_dead_code)
  if dce_result.changed {
    result.mark_changed()
  }
  let cbpe_result = run_opt_pass(func, "const_block_param_elim", f => {
    eliminate_constant_block_params_with_analysis(f, analysis)
  })
  if cbpe_result.changed {
    result.mark_changed()
  }
  let dbpe_result = run_opt_pass(func, "dead_block_param_elim", f => {
    eliminate_dead_block_params(f, analysis~)
  })
  if dbpe_result.changed {
    result.mark_changed()
  }
  result
}

///|
fn run_optimized_mandatory_pre_cleanup(
  func : @milkir.Function,
  analysis~ : FunctionAnalysis? = None,
) -> OptResult {
  let result = OptResult()
  let backend_result = run_backend_mandatory_cleanup(func, analysis~)
  if backend_result.changed {
    result.mark_changed()
  }
  let has_copy = Ref(false)
  let cf_result = run_opt_pass(func, "const_fold", f => {
    fold_constants(f, has_copy)
  })
  if cf_result.changed {
    result.mark_changed()
  }
  let alias_result = run_opt_pass(func, "alias_canon", f => {
    canonicalize_aliases_with_analysis(f, analysis, has_copy=has_copy.val)
  })
  if alias_result.changed {
    run_opt_pass(func, "const_block_param_elim", f => {
      eliminate_constant_block_params_with_analysis(f, analysis)
    })
    |> ignore
    result.mark_changed()
  }
  if backend_result.changed || cf_result.changed || alias_result.changed {
    let cleanup_result = run_opt_pass(func, "dce", eliminate_dead_code)
    if cleanup_result.changed {
      result.mark_changed()
    }
  }
  result
}

///|
fn run_mandatory_final_cleanup_with_analysis(
  func : @milkir.Function,
  analysis : FunctionAnalysis,
  needs_dce : Bool,
) -> OptResult {
  let result = OptResult()
  let alias_result = run_opt_pass(func, "alias_canon", function => {
    canonicalize_aliases_with_analysis(function, Some(analysis))
  })
  if alias_result.changed {
    result.mark_changed()
  }
  if run_opt_pass(func, "const_block_param_elim", f => {
      eliminate_constant_block_params_with_analysis(f, Some(analysis))
    }).changed {
    result.mark_changed()
  }
  if needs_dce || alias_result.changed {
    let dce_result = run_opt_pass(func, "dce", eliminate_dead_code)
    if dce_result.changed {
      result.mark_changed()
    }
  }
  // Only the CFG cleanup can invalidate the graph used by materialization sinking.
  let cfg_changed = simplify_control_flow(func).changed
  let sink = run_final_materialization_sink(
    func,
    if cfg_changed {
      None
    } else {
      Some(analysis)
    },
  )
  if cfg_changed || sink.changed {
    result.mark_changed()
  }
  result
}

///|
/// Normalize SSA edges and control flow before a consumer measures CFG size.
pub fn simplify_cfg(func : @milkir.Function) -> OptResult {
  let aliases = run_opt_pass(func, "alias_canon", canonicalize_aliases)
  let params = run_opt_pass(
    func, "const_block_param_elim", eliminate_constant_block_params,
  )
  let cfg = simplify_control_flow(func)
  { changed: aliases.changed || params.changed || cfg.changed, }
}

///|
fn simplify_control_flow(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  let bs_result = run_opt_pass(func, "simplify_branches", simplify_branches)
  if bs_result.changed {
    result.mark_changed()
  }
  let uce_result = run_opt_pass(
    func, "eliminate_unreachable", eliminate_unreachable_code,
  )
  if uce_result.changed {
    result.mark_changed()
  }
  let bm_result = run_opt_pass(func, "merge_blocks", merge_blocks)
  if bm_result.changed {
    result.mark_changed()
  }
  let jt_result = run_opt_pass(func, "thread_jumps", thread_jumps)
  if jt_result.changed {
    result.mark_changed()
  }
  result
}

///|
fn run_acyclic_pipeline_after_normalization(
  func : @milkir.Function,
  needs_dce : Bool,
  level : OptLevel,
  analysis : FunctionAnalysis,
) -> OptResult {
  let result = OptResult()
  let (rewrite_changed, gvn_result) = run_acyclic_optimization_pass_with_analysis_at_level(
    func, analysis, level,
  )
  if rewrite_changed {
    result.mark_changed()
  }
  if gvn_result.changed {
    result.mark_changed()
  }
  // Budgeted passes may stop after a safe partial rewrite. Re-establish the
  // canonical IR form unconditionally afterward.
  let final_cleanup = run_mandatory_final_cleanup_with_analysis(
    func,
    analysis,
    needs_dce || rewrite_changed || gvn_result.changed,
  )
  if final_cleanup.changed {
    result.mark_changed()
  }
  result
}

///|
fn prepare_integer_diamonds(func : @milkir.Function) -> OptResult {
  let result = run_opt_pass(
    func, "convert_integer_diamonds", convert_integer_diamonds,
  )
  if result.changed {
    run_opt_pass(
      func, "const_block_param_elim", eliminate_constant_block_params,
    )
    |> ignore
    run_opt_pass(func, "merge_blocks", merge_blocks) |> ignore
  }
  result
}

///|
fn run_final_materialization_sink(
  func : @milkir.Function,
  analysis : FunctionAnalysis?,
) -> OptResult {
  let result = run_opt_pass(func, "sink_materializations", f => {
    sink_single_use_materializations(f, analysis~)
  })
  if result.changed {
    run_opt_pass(func, "dce", eliminate_dead_code) |> ignore
  }
  result
}

///|
/// Run optimizations based on level
pub fn optimize_with_level(
  func : @milkir.Function,
  level : OptLevel,
) -> OptResult {
  // NOTE: Even at O0 we still need a small set of IR cleanups to keep the
  // backend (lowering/regalloc) robust. These are semantics-preserving and
  // align with Cranelift's "mandatory" pre-optimization / canonicalization
  // philosophy.
  if level is O0 {
    return run_backend_mandatory_cleanup(func)
  }
  let result = match level {
    O1 => optimize_o1(func)
    O2 => optimize(func)
    O3 => optimize_o3(func)
    O0 => OptResult()
  }
  result
}

///|
/// O1: Mandatory cleanup and inexpensive simplification only.
fn optimize_o1(func : @milkir.Function) -> OptResult {
  run_optimized_mandatory_pre_cleanup(func)
}

///|
/// Run default optimizations (Cranelift-aligned O2 path).
pub fn optimize(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  // Mandatory passes are independent of function size and run before budgets
  // are selected, so dead and aliased IR does not consume expensive work.
  let mut analysis = FunctionAnalysis::build(func)
  let pre_cleanup = run_optimized_mandatory_pre_cleanup(
    func,
    analysis=Some(analysis),
  )
  if pre_cleanup.changed {
    result.mark_changed()
  }
  if prepare_integer_diamonds(func).changed {
    result.mark_changed()
    analysis = FunctionAnalysis::build(func)
  }
  if hoist_single_block_arithmetic(func, analysis) {
    result.mark_changed()
  }
  if run_acyclic_pipeline_after_normalization(func, false, O2, analysis).changed {
    result.mark_changed()
  }
  result
}

///|
/// O3: Aggressive optimizations including loop optimizations
fn optimize_o3(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  // Normalize once so loop transforms do not spend work on dead or aliased
  // input. The full acyclic rewrite/GVN pipeline runs only after structural
  // loop transforms have exposed their final expression graph.
  let mut analysis = FunctionAnalysis::build(func)
  let normalization = run_optimized_mandatory_pre_cleanup(
    func,
    analysis=Some(analysis),
  )
  if normalization.changed {
    result.mark_changed()
  }
  if prepare_integer_diamonds(func).changed {
    result.mark_changed()
    analysis = FunctionAnalysis::build(func)
  }
  let cfg = analysis.cfg
  let loops = analysis.natural_loops()
  let definitions = if loops.is_empty() {
    []
  } else {
    loop_definition_blocks(func)
  }
  let licm_result = run_opt_pass(func, "loop_licm", fn(function) {
    // Unguarded LICM only moves instructions. Unrolling can change the CFG.
    hoist_loop_invariants_once(
      function,
      cfg,
      loops,
      definitions,
      guard_entries=false,
    ).0
  })
  if licm_result.changed {
    result.mark_changed()
  }
  let unroll_result = run_opt_pass(func, "loop_unroll", fn(function) {
    unroll_counted_loops(function, analysis=Some((cfg, loops, definitions)))
  })
  if unroll_result.changed {
    result.mark_changed()
  }
  let sr_result = run_opt_pass(func, "loop_strength_reduce", reduce_strength)
  if sr_result.changed {
    result.mark_changed()
  }
  let loop_changed = licm_result.changed ||
    unroll_result.changed ||
    sr_result.changed
  if unroll_result.changed {
    analysis = FunctionAnalysis::build(func)
  }
  if run_acyclic_pipeline_after_normalization(func, loop_changed, O3, analysis).changed {
    result.mark_changed()
  }
  result
}
