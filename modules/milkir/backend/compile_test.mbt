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

///|
test "compile_core_function rejects malformed dead IR before optimization" {
  let make_invalid = fn() {
    let function = @milkir.Function::with_signature(
      "bad_dead_fadd",
      Signature([I32, I32], [I32]),
    )
    let lhs = function.param(0).unwrap()
    let rhs = function.param(1).unwrap()
    let bad = function.new_value(F32)
    let entry = function.new_block([])
    entry.append_inst(
      function.new_inst(Scalar(FloatBinary(Add)), [lhs, rhs], [bad]),
    )
    entry.set_terminator(Return([lhs]))
    function
  }
  let x64_abi = @vcode.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2],
    [0, 1],
  )
  for optimize in [false, true] {
    let rejected = try {
      let _ = @backend.compile_core_function(
        make_invalid(),
        X64,
        x64_abi,
        optimize~,
      )
      false
    } catch {
      NativeLoweringFailed(cause=InvalidMilkIR(_)) => true
      _ => false
    }
    inspect(rejected, content="true")
  }

  let make_dead_dialect = fn() {
    let function = @milkir.Function::with_signature(
      "dead_dialect_ext",
      Signature([I32], [I32]),
    )
    let arg = function.param(0).unwrap()
    let entry = function.new_block([])
    entry.set_terminator(Return([arg]))
    let unreachable_block = function.new_block([])
    let ext = @milkir.ExtOp("wasm", "unresolved", [])
    unreachable_block.append_inst(
      function.new_inst(Ext(ext, Signature([], [])), [], []),
    )
    unreachable_block.set_terminator(Return([arg]))
    //Structurally valid under dialect verify(), rejected by verify_core().
    try function.verify() catch {
      err => abort("expected dialect verify() to accept: \{err}")
    } noraise {
      _ => ()
    }
    function
  }
  for optimize in [false, true] {
    let rejected = try {
      let _ = @backend.compile_core_function(
        make_dead_dialect(),
        X64,
        x64_abi,
        optimize~,
      )
      false
    } catch {
      NativeLoweringFailed(cause=InvalidMilkIR(_)) => true
      _ => false
    }
    inspect(rejected, content="true")
  }
}
