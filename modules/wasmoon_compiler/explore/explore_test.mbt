///|
let module_text =
  #|(module
  #|  (func (export "inc") (param i32) (result i32)
  #|    local.get 0 i32.const 1 i32.add)
  #|  (func (export "other")))

///|
test "offline WAT reports use the selected backend and keep filters separate from roots" {
  for
    (target, first, last) in [
      (@compiler.X64, "0000  55", "c3"),
      (AArch64, "0000  fd 7b bf a9", "c0 03 5f d6"),
    ] {
    let report = @explore.explore(
      Wat(module_text),
      target~,
      stages=["asm", "milkir"],
      function=Name("inc"),
    )
    debug_inspect(report.errors, content="[]")
    assert_true(report.contents.contains("2 compiled / 2 defined"))
    assert_true(report.contents.contains("MilkIR"))
    assert_false(report.contents.contains("other"))
    assert_true(report.contents.contains(first))
    assert_true(report.contents.contains(last))
    assert_true(report.contents.contains("ret"))
  }
}

///|
test "explore measures inline loop signatures like their binary encoding" {
  // The loop's type index needs two bytes in signed LEB128.
  let wat = "(module " +
    "(type (func)) ".repeat(64) +
    "(func (result i32) i32.const 42 loop (param i32) (result i32) end))"
  let bytes = @encoder.encode_bytes(@wat.parse(wat))
  for input in [@explore.Wat(wat), Wasm(bytes)] {
    let report = @explore.explore(input, target=X64, html=true, stages=["mc"])
    debug_inspect(report.errors, content="[]")
    assert_true(report.contents.contains("\"wasm\":8"))
  }
}

///|
test "binary HTML reports map native instructions to source offsets" {
  let bytes = @encoder.encode_bytes(@wat.parse(module_text))
  let report = @explore.explore(
    Wasm(bytes),
    target=AArch64,
    entry="inc",
    html=true,
  )
  debug_inspect(report.errors, content="[]")
  assert_true(report.contents.contains("aarch64"))
  assert_true(report.contents.contains("1 compiled / 2 defined"))
  assert_true(report.contents.contains("\"sites\":[["))
  assert_true(report.contents.contains("\"asm\":\"0000  fd 7b bf a9"))
  assert_true(report.contents.contains("\"allocated-vcode\":"))
}

///|
test "explore rejects invalid modules, functions outside the plan and unknown stages" {
  let bad = Ok(@explore.explore(Wat("(module (func i32.add))"), target=X64)) catch {
    e => Err(e)
  }
  assert_true(bad is Err(ValidationFailed(_)))
  let outside = Ok(
    @explore.explore(
      Wat(module_text),
      target=X64,
      entry="inc",
      function=Index(1),
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(outside is Err(InvalidInput(_)))
  for stage in ["unknown", "ir", "opt-ir", "regalloc"] {
    let invalid = Ok(
      @explore.explore(Wat(module_text), target=X64, stages=[stage]),
    ) catch {
      e => Err(e)
    }
    assert_true(invalid is Err(InvalidSelection(_)))
  }
}
