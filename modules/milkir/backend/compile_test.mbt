///|
test "compile_core_function emits verified code objects for both x64 and AArch64" {
  let make_add = fn() raise {
    let builder = @milkir.FunctionBuilder("add_i32")
    let a = builder.add_param(I32)
    let b = builder.add_param(I32)
    builder.add_result(I32)
    builder.return_([builder.iadd(a, b)])
    builder.finalize()
  }
  let x64_abi = @vcode.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2],
    [0, 1],
  )
  let (x64_obj, _) = @backend.compile_core_function(make_add(), X64, x64_abi)
  inspect(x64_obj.architecture() == X64, content="true")
  inspect(x64_obj.code().length() > 0, content="true")

  let arm_abi = @vcode.InternalAbi::new(
    0,
    8,
    [1, 2, 3, 4, 5, 6, 7],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 1],
    [0, 1],
  )
  let (arm_obj, _) = @backend.compile_core_function(
    make_add(),
    AArch64,
    arm_abi,
  )
  inspect(arm_obj.architecture() == AArch64, content="true")
  inspect(arm_obj.code().length() > 0, content="true")
}
