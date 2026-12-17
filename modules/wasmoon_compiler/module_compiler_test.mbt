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

///|
test "artifact identity preserves SHA-256 digests across backends" {
  let identity = @wasmoon_compiler.artifact_module_identity(
    "empty", b"\x00asm\x01\x00\x00\x00", b"",
  )
  assert_eq(
    @hex.encode(identity.source_digest.bytes),
    "93a44bbb96c751218e4c00d479e4c14358122a389acca16205b1e4d0dc5f9476",
  )
  assert_eq(
    @hex.encode(identity.semantic_features_digest.bytes),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}
