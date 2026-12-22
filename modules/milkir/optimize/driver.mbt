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
const MEMORY_ANALYSIS_LIMIT : Int32 = 300

///|
const EXPANDED_MEMORY_ANALYSIS_LIMIT : Int32 = 1200

///|
fn acyclic_memory_work_budget(insts : Int32, limit : Int32) -> Int32 {
  if insts > limit {
    limit
  } else {
    insts
  }
}

///|
fn run_acyclic_optimization_pass_with_analysis(
  func : @milkir.Function,
  analysis : FunctionAnalysis,
  limit : Int32,
) -> (Bool, OptResult) {
  let before = instruction_count(func)
  let perf_on = perf_enabled()
  let tick = if perf_on { perf_tick_now() } else { 0L }
  let optimize_stats = run_acyclic_optimization_with_budget_and_analysis(
    func,
    acyclic_memory_work_budget(before, limit),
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
  limit : Int32,
  analysis : FunctionAnalysis,
) -> OptResult {
  let result = OptResult()
  let (rewrite_changed, gvn_result) = run_acyclic_optimization_pass_with_analysis(
    func, analysis, limit,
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
  let tags = fold_join_tags(func)
  if tags {
    canonicalize_aliases(func) |> ignore
    eliminate_dead_block_params(func) |> ignore
    eliminate_dead_code(func) |> ignore
  }
  let result = run_opt_pass(
    func, "convert_integer_diamonds", convert_integer_diamonds,
  )
  if tags {
    result.mark_changed()
  }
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
/// Fold constants, resolve copies and remove dead values after local rewrites.
pub fn cleanup(func : @milkir.Function) -> OptResult {
  run_optimized_mandatory_pre_cleanup(func)
}

///|
/// Instruction cleanup preserves the graph. Diamond conversion can change it.
fn normalize_for_optimization(
  func : @milkir.Function,
) -> (OptResult, FunctionAnalysis) {
  let analysis = FunctionAnalysis::build(func)
  let result = run_optimized_mandatory_pre_cleanup(
    func,
    analysis=Some(analysis),
  )
  if prepare_integer_diamonds(func).changed {
    result.mark_changed()
    return (result, FunctionAnalysis::build(func))
  }
  (result, analysis)
}

///|
/// Clean up after lowering or inlining without expanding loops again.
/// GC access expansion can expose longer memory forwarding chains.
pub fn optimize_acyclic(
  func : @milkir.Function,
  memory_expansion~ : Bool = false,
) -> OptResult {
  let (result, analysis) = normalize_for_optimization(func)
  if run_acyclic_pipeline_after_normalization(
      func,
      false,
      if memory_expansion {
        EXPANDED_MEMORY_ANALYSIS_LIMIT
      } else {
        MEMORY_ANALYSIS_LIMIT
      },
      analysis,
    ).changed {
    result.mark_changed()
  }
  result
}

///|
/// Run the scalar and loop pipeline once before target lowering.
pub fn optimize(func : @milkir.Function) -> OptResult {
  let (result, analysis) = normalize_for_optimization(func)
  if hoist_short_loop_invariants(func, analysis) {
    result.mark_changed()
  }
  // A counted loop needs a header parameter for the induction value.
  let unrolled = func.blocks.any(block => !block.params.is_empty()) &&
    !analysis.natural_loops().is_empty() &&
    run_opt_pass(func, "loop_unroll", fn(f) {
      unroll_counted_loops(f, analysis~)
    }).changed
  let analysis = if unrolled {
    result.mark_changed()
    FunctionAnalysis::build(func)
  } else {
    analysis
  }
  if run_acyclic_pipeline_after_normalization(
      func,
      unrolled,
      MEMORY_ANALYSIS_LIMIT,
      analysis,
    ).changed {
    result.mark_changed()
  }
  result
}
