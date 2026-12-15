///|
#cfg(not(target="native"))
test "portable compilation requires an explicit architecture and uses a baseline ABI" {
  let bytes = @encoder.encode_bytes(
    @wat.parse(
      "(module (func (param i32) (result i32) local.get 0 i32.popcnt))",
    ),
  )
  let implicit = Ok(@wasmoon_compiler.compile_module(bytes)) catch {
    e => Err(e)
  }
  assert_true(implicit is Err(TargetFailed(_)))
  for target in [@wasmoon_compiler.X64, AArch64] {
    let artifact = @wasmoon_compiler.compile_module(bytes, target~)
    assert_true(artifact.manifest.target.operating_system_abi is LinuxGnu)
    assert_true(artifact.manifest.required_cpu_features.is_empty())
  }
}
