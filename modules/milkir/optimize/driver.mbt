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
) -> Bool {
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
  optimize_stats.changed
}

///|
fn cleanup_instructions(
  func : @milkir.Function,
  analysis : FunctionAnalysis?,
) -> OptResult {
  let dce = run_opt_pass(func, "dce", eliminate_dead_code)
  let constants = run_opt_pass(func, "const_block_param_elim", f => {
    eliminate_constant_block_params_with_analysis(f, analysis)
  })
  let unused = run_opt_pass(func, "dead_block_param_elim", f => {
    eliminate_dead_block_params(f, analysis~)
  })
  let has_copy = Ref(false)
  let folded = run_opt_pass(func, "const_fold", f => fold_constants(f, has_copy))
  let aliases = run_opt_pass(func, "alias_canon", f => {
    canonicalize_aliases_with_analysis(f, analysis, has_copy=has_copy.val)
  })
  if aliases.changed {
    run_opt_pass(func, "const_block_param_elim", f => {
      eliminate_constant_block_params_with_analysis(f, analysis)
    })
    |> ignore
  }
  let changed = dce.changed ||
    constants.changed ||
    unused.changed ||
    folded.changed ||
    aliases.changed
  if changed {
    run_opt_pass(func, "dce", eliminate_dead_code) |> ignore
  }
  { changed, }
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
  let branches = run_opt_pass(func, "simplify_branches", simplify_branches)
  let removed = run_opt_pass(
    func, "eliminate_unreachable", eliminate_unreachable_code,
  )
  let merged = run_opt_pass(func, "merge_blocks", merge_blocks)
  let jumps = run_opt_pass(func, "thread_jumps", thread_jumps)
  {
    changed: branches.changed ||
    removed.changed ||
    merged.changed ||
    jumps.changed,
  }
}

///|
fn finish_optimization(
  func : @milkir.Function,
  analysis : FunctionAnalysis,
  limit : Int32,
  unrolled~ : Bool = false,
) -> Bool {
  let rewritten = run_acyclic_optimization_pass_with_analysis(
    func, analysis, limit,
  )
  // A budgeted rewrite can stop partway through. Always restore canonical IR.
  let aliases = run_opt_pass(func, "alias_canon", f => {
    canonicalize_aliases_with_analysis(f, Some(analysis))
  })
  let params = run_opt_pass(func, "const_block_param_elim", f => {
    eliminate_constant_block_params_with_analysis(f, Some(analysis))
  })
  let needs_dce = unrolled || rewritten || aliases.changed
  if needs_dce {
    run_opt_pass(func, "dce", eliminate_dead_code) |> ignore
  }
  // Only the CFG cleanup can invalidate the graph used by materialization sinking.
  let cfg = simplify_control_flow(func)
  let sink = run_final_materialization_sink(
    func,
    if cfg.changed {
      None
    } else {
      Some(analysis)
    },
  )
  needs_dce || params.changed || cfg.changed || sink.changed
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
  cleanup_instructions(func, None)
}

///|
/// Instruction cleanup preserves the graph. Diamond conversion can change it.
fn normalize_for_optimization(
  func : @milkir.Function,
) -> (OptResult, FunctionAnalysis) {
  let analysis = FunctionAnalysis::build(func)
  let result = cleanup_instructions(func, Some(analysis))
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
  let limit = if memory_expansion {
    EXPANDED_MEMORY_ANALYSIS_LIMIT
  } else {
    MEMORY_ANALYSIS_LIMIT
  }
  if finish_optimization(func, analysis, limit) {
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
  let analysis = if unrolled { FunctionAnalysis::build(func) } else { analysis }
  if finish_optimization(func, analysis, MEMORY_ANALYSIS_LIMIT, unrolled~) {
    result.mark_changed()
  }
  result
}
