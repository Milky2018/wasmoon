///|
test "portable compiler ABI matches the native runtime layout and cache identity" {
  assert_eq(@layout.codegen_layout(), codegen_layout())
}
