///|
extern "c" fn chain_host_trap() -> Bool = "wasmoon_test_chain_host_trap"

///|
test "host SIGTRAP reaches the previous handler during and outside guest execution" {
  assert_true(chain_host_trap())
}
