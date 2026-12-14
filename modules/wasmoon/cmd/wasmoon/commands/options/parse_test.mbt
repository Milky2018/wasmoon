///|
test "CLI mappings split once and preserve empty values" {
  assert_eq(@options.split_assignment("名=a=b"), Some(("名", "a=b")))
  assert_eq(@options.split_assignment("A="), Some(("A", "")))
  assert_eq(@options.split_assignment("=a"), None)
  assert_eq(@options.parse_dir_mapping("宿::a::b"), Some(("宿", "a::b")))
  assert_eq(@options.parse_dir_mapping("宿::"), Some(("宿", "宿")))
  assert_eq(@options.parse_dir_mapping("宿"), Some(("宿", "宿")))
  assert_eq(@options.parse_dir_mapping("::guest"), None)
}

///|
test "proposal group defaults and transitive dependencies" {
  let only_gc = @options.features({ "all-proposals": false, "gc": true })
  assert_true(
    only_gc.gc && only_gc.reference_types && only_gc.function_references,
  )
  assert_false(only_gc.bulk_memory || only_gc.simd || only_gc.stack_switching)
  let limited = @options.features({ "reference-types": false, "simd": false })
  assert_false(
    limited.function_references || limited.gc || limited.relaxed_simd,
  )
  try @options.features({ "gc": true, "reference-types": false }) catch {
    OptionError(_) => ()
  } noraise {
    _ => fail("accepted contradictory feature settings")
  }
}

///|
test "group help reports dependencies and defaults in the command scope" {
  let run = @options.group_help(["run", "-W", "help"]).unwrap()
  assert_true(run.contains("Requires function-references, gc-support"))
  assert_true(run.contains("Requires reference-types"))
  assert_true(run.contains("Requires simd"))
  assert_true(run.contains("stack-switching=n"))
  assert_true(@options.group_help(["validate", "-W", "help"]) is None)
  assert_true(@options.group_help(["run", "-S", "help"], tools=true) is None)
  let tools = @options.group_help(["validate", "--wasm", "help"], tools=true).unwrap()
  assert_true(tools.contains("Requires function-references"))
  assert_false(
    tools.contains("gc-support") || tools.contains("nan-canonicalization"),
  )
  assert_true(
    @options.group_help(["validate", "-D", "help"], tools=true) is None,
  )
  assert_true(@options.group_help(["run", "--", "-W", "help"]) is None)
}
