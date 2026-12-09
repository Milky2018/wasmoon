///|
test "host_symlinks_available matches host privilege configuration" {
  match @env.get_env_var("WASMOON_TEST_EXPECT_HOST_SYMLINKS") {
    Some("false") => inspect(@fs.host_symlinks_available(), content="false")
    Some("true") => inspect(@fs.host_symlinks_available(), content="true")
    Some(other) => fail("unexpected WASMOON_TEST_EXPECT_HOST_SYMLINKS=\{other}")
    None => ignore(@fs.host_symlinks_available())
  }
}
