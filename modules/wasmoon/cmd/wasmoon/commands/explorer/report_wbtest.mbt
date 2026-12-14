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
    milkir: None,
    optimized: None,
    native: Err("expected failure"),
  })
  let _ = @wasmoon_jit.compile_module_to_jit(
    mod_,
    debug=false,
    dump_on_trap=false,
    opt_level=2,
    diagnostics=Some(report.observer(Some(1))),
  )
  report.failed(LoweringFailed(0, "expected failure"))
  assert_eq(report.errors.length(), 1)
  assert_eq(report.functions.length(), 2)
  assert_eq(report.functions[0].error, Some("expected failure"))
  assert_false(report.functions[1].stages["mc"].is_empty())
  report.failed(OptimizationFailed(1, "later failure"))
  assert_true(report.errors[1].contains("later failure"))
}

///|
test "LLVM output is split at function boundaries and uses local instruction lengths" {
  let decoded = decoded_sections(
    (
      #|Disassembly of section .text.7:
      #|0000000000000000 <.text.7>:
      #|  0:  mov eax, 42
      #|  5:  ret
      #|Disassembly of section .text.11:
      #|0000000000000000 <.text.11>:
      #|  0:  ret
    ),
  )
  let x64 = format_assembly([0xb8, 42, 0, 0, 0, 0xc3], decoded[7])
  assert_true(x64.contains("0000  b8 2a 00 00 00"))
  assert_true(x64.contains("0005  c3"))
  assert_true(
    format_assembly([0xc0, 0x03, 0x5f, 0xd6], decoded[11]).contains(
      "0000  c0 03 5f d6",
    ),
  )
}
