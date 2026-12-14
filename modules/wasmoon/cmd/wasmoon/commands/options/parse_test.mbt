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
