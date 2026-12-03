///|
test "CLI mappings split once and preserve empty values" {
  assert_eq(@options.parse_env_var("名=a=b"), Some(("名", "a=b")))
  assert_eq(@options.parse_env_var("A="), Some(("A", "")))
  assert_eq(@options.parse_env_var("=a"), None)
  assert_eq(@options.parse_dir_mapping("宿::a::b"), Some(("宿", "a::b")))
  assert_eq(@options.parse_dir_mapping("宿::"), Some(("宿", "宿")))
  assert_eq(@options.parse_dir_mapping("宿"), Some(("宿", "宿")))
  assert_eq(@options.parse_dir_mapping("::guest"), None)
}
