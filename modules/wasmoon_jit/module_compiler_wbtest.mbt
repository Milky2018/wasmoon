///|
test "diagnostics finish the plan after lowering failures and reject partial results" {
  // One imported function, a skipped body and a leaf compiled before its caller.
  for filter in [None, Some(1), Some(4)] {
    let attempts = []
    let observed = []
    let diagnostics : JitDiagnosticsObserver = {
      function_index: filter,
      milkir: false,
      optimized: false,
      vcode: NoVCode,
      on_function: _ => (),
    }
    try
      compile_planned_functions(
        4,
        1,
        Some([2, 0, 1, 3]),
        Some([true, false, true, true]),
        Some(diagnostics),
        (body, index, observer) => {
          attempts.push(body)
          if observer is Some(_) {
            observed.push(index)
          }
          if index != 4 {
            raise LoweringFailed(index, "native rejection")
          }
        },
      )
    catch {
      LoweringFailed(3, "native rejection") => ()
      err => fail(err.to_string())
    } noraise {
      _ => fail("accepted a partial result")
    }
    assert_eq(attempts, [2, 0, 3])
    assert_eq(observed, if filter is Some(index) { [index] } else { [3, 1, 4] })
  }
}

///|
test "ordinary compilation stops at the first lowering failure" {
  let attempts = []
  try
    compile_planned_functions(2, 0, None, None, None, (_, index, _) => {
      attempts.push(index)
      raise LoweringFailed(index, "native rejection")
    })
  catch {
    LoweringFailed(0, _) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("accepted a partial result")
  }
  assert_eq(attempts, [0])
}
