///|
test "reports retain diagnostics after an error and only deduplicate the original failure" {
  let mod_ = @wat.parse("(module (func) (func))")
  let report = Report(
    mod_,
    "m.wat",
    ["mc"],
    html=true,
    entry=None,
    opt_level=2,
    formbt=false,
    closed_table=false,
    memory_max=None,
    cancellation=false,
    canonicalize_nans=false,
    sources=[],
  )
  let observer = report.observer(None)
  (observer.on_function)({
    index: 0,
    name: "failed body",
    milkir: None,
    optimized: None,
    native: Err("expected failure"),
  })
  let _ = @compiler.compile_module_to_jit(
    mod_,
    target=Some(X64),
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    diagnostics=Some(report.observer(Some(1))),
  )
  report.failed(LoweringFailed(0, "expected failure"))
  assert_eq(report.errors.length(), 1)
  assert_eq(report.functions.length(), 2)
  assert_eq(report.functions[0].name, "failed body")
  assert_eq(report.functions[1].name, "func_1")
  assert_eq(report.functions[0].error, Some("expected failure"))
  assert_false(report.functions[1].stages["mc"].is_empty())
  report.failed(OptimizationFailed(1, "later failure"))
  assert_true(report.errors[1].contains("later failure"))
}
