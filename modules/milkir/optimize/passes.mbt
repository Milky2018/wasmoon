///|
using @analysis {
  type FunctionAnalysis,
  is_cheap_rematerializable_constant,
  opcode_semantics,
}

///|
using @acyclic {
  fold_linear_constants,
  run_acyclic_optimization_with_budget_and_analysis,
}

///|
pub using @analysis {compute_use_counts}
