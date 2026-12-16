///|
#derive(Debug)
struct NativeTestCode {
  code : Array[Int32]
  frame_size : Int32
  relocations : Array[@code_object.Relocation]
  safepoints : Array[@code_object.SafepointSite]
}

///|
fn compile_core_test(
  function : @milkir.Function,
  target : @wasmoon_jit.NativeTarget,
) -> NativeTestCode raise {
  let (object, frame_size) = @wasmoon_jit.NativeCompiler(target).compile_core(
    function,
  )
  let architecture : @code_object.Architecture = match target {
    X64 => X64
    AArch64 => AArch64
  }
  assert_eq(object.architecture(), architecture)
  let code = match architecture {
    X64 => @x64_target.prepare_x64_link(object).code()
    AArch64 => @aarch64_target.prepare_aarch64_link(object).code()
  }
  {
    code: code.map(byte => byte.to_int()),
    frame_size,
    relocations: object.relocations(),
    safepoints: object.safepoints(),
  }
}

///|
fn compile_wasm_test(
  function : @milkir.Function,
  validation : @wasm_milkir.WasmValidationContext,
  target : @wasmoon_jit.NativeTarget,
) -> NativeTestCode raise {
  let signature = @milkir_native.function_signature(function, environment_parameters=[
    (0, Ptr64),
  ])
  let object = @wasmoon_jit.NativeCompiler(target).compile_wasm_body_artifact_function(
    function,
    validation,
    function_index=0,
    signature=Signature(signature.params[1:].to_owned(), signature.results),
  )
  {
    code: object.code.map(byte => byte.to_int()),
    frame_size: object.frame_size,
    relocations: object.relocations,
    safepoints: object.safepoints,
  }
}

///|
test "plan Wasmoon JIT integration through a target-owned code object" {
  let milk = @milkir.Function::with_signature("entry", Signature([], []))
  let entry = milk.new_block0()
  entry.set_terminator(Return([]))
  let x64_plan = compile_core_test(milk, X64)
  debug_inspect(
    x64_plan,
    content="{ code: [195], frame_size: 0, relocations: [], safepoints: [] }",
  )
  let aarch64_plan = compile_core_test(milk, AArch64)
  debug_inspect(
    aarch64_plan,
    content=(
      #|{
      #|  code: [192, 3, 95, 214],
      #|  frame_size: 0,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
}

///|
test "native diagnostics stream MilkIR directly into both targets" {
  let signature = @milkir.Signature([Ptr, I64, I64], [I64])
  let function = @milkir.Function::with_signature("diagnostic_add64", signature)
  let lhs = function.param(1).unwrap()
  let rhs = function.param(2).unwrap()
  let sum = function.new_value(I64)
  let entry = function.new_block([])
  entry.append_inst(
    function.new_inst(Scalar(IntBinary(Add)), [lhs, rhs], [sum]),
  )
  entry.set_terminator(Return([sum]))
  let x64 = @wasmoon_jit.compile_wasm_body_diagnostics_for_target(
    function,
    @wasm_milkir.WasmValidationContext::empty(),
    X64,
  )
  let aarch64 = @wasmoon_jit.compile_wasm_body_diagnostics_for_target(
    function,
    @wasm_milkir.WasmValidationContext::empty(),
    AArch64,
  )
  inspect(x64.machine_code, content="55 48 89 e5 48 8d 04 16 5d c3")
  inspect(
    aarch64.machine_code,
    content="fd 7b bf a9 fd 03 00 91 20 00 02 8b fd 7b c1 a8 c0 03 5f d6",
  )
}

///|
test "selective diagnostics and trap dumps preserve the production artifact" {
  let m = @types.Module::simple([I32], [I32], [LocalGet(0)], "id")
  for arch in [@wasmoon_jit.NativeTarget::X64, AArch64] {
    let target = Some(arch)
    let expected = @wasmoon_jit.compile_module_to_jit(
        m,
        debug=false,
        dump_on_trap=false,
        opt_level=2,
        target~,
      ).0
    for detail in [@wasmoon_jit.VCodeDetail::NoVCode, Selected, Allocated] {
      for dump in [false, true] {
        let events = []
        let (artifact, db) = @wasmoon_jit.compile_module_to_jit(
          m,
          debug=false,
          dump_on_trap=dump,
          opt_level=2,
          target~,
          diagnostics=Some({
            function_index: None,
            milkir: false,
            optimized: true,
            vcode: detail,
            on_function: event => events.push(event),
          }),
        )
        assert_true(expected == artifact)
        assert_eq(events.length(), 1)
        let event = events[0]
        assert_true(event.milkir is None)
        assert_true(event.optimized is Some(_))
        guard event.native is Ok(native) else { fail("missing native result") }
        assert_eq(native.object.code(), expected.functions[0].code)
        assert_eq(native.target_vcode is None, detail is NoVCode)
        assert_eq(native.allocated_vcode is Some(_), detail is Allocated)
        if dump {
          let record = db.unwrap().get(0).unwrap()
          assert_true(record.target_vcode.contains("vcode id"))
          assert_true(record.allocated_vcode.contains("allocation id"))
          assert_eq(record.machine_code, native.machine_code())
        }
      }
    }
  }
}

///|
test "JIT diagnostics return invalid Wasm dialect errors" {
  let builder = @milkir.FunctionBuilder("invalid_wasm_dialect")
  builder.add_param(Ptr) |> ignore
  @wasm_milkir.get_exception_tag(builder) |> ignore
  builder.emit_void_ext_inst(ExtOp("wasm", "typo", []), [])
  builder.return_([])
  let function = builder.get_function()
  let context = @wasm_milkir.WasmValidationContext::empty()
  for target in [@wasmoon_jit.NativeTarget::X64, AArch64] {
    let compiler = @wasmoon_jit.NativeCompiler(target)
    let production_error = try
      compiler.compile_wasm_body_artifact_function(
        function,
        context,
        function_index=0,
        signature=Signature([], []),
      )
    catch {
      err => err.to_string()
    } noraise {
      _ =>
        fail("expected production compilation to reject invalid Wasm dialect")
    }
    assert_true(production_error.contains("NativeLoweringFailed"))
    try compiler.diagnose_wasm_body(function, context, function_index=0) catch {
      err => assert_eq(err.to_string(), production_error)
    } noraise {
      _ => fail("expected diagnostics to reject invalid Wasm dialect")
    }
  }
}

///|
test "plan MilkIR through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("add64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let sum = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntBinary(Add)), [lhs, rhs], [sum]))
  entry.set_terminator(Return([sum]))
  let plan = compile_core_test(milk, X64)
  debug_inspect(
    plan,
    content=(
      #|{
      #|  code: [72, 141, 4, 55, 195],
      #|  frame_size: 0,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
}

///|
test "plan Wasm body MilkIR through reusable JIT pipeline" {
  let signature = @milkir.Signature([Ptr, I64, I64], [I64])
  let milk = @milkir.Function::with_signature("wasm_body_add64", signature)
  let vmctx = milk.param(0).unwrap()
  let lhs = milk.param(1).unwrap()
  let rhs = milk.param(2).unwrap()
  let sum = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntBinary(Add)), [lhs, rhs], [sum]))
  entry.set_terminator(Return([sum]))
  let plan = compile_wasm_test(
    milk,
    @wasm_milkir.WasmValidationContext::empty(),
    X64,
  )
  debug_inspect(
    plan,
    content=(
      #|{
      #|  code: [85, 72, 137, 229, 72, 141, 4, 22, 93, 195],
      #|  frame_size: 8,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
  inspect(vmctx.id < lhs.id && lhs.id < rhs.id, content="true")
}

///|
test "plan MilkIR branch block params through reusable JIT pipeline" {
  let signature = @milkir.Signature([], [I64])
  let milk = @milkir.Function::with_signature("branch_block_params", signature)
  let cond = milk.new_value(I32)
  let true_value = milk.new_value(I64)
  let false_value = milk.new_value(I64)
  let true_param = milk.new_value(I64)
  let false_param = milk.new_value(I64)
  let entry = milk.new_block([])
  let then_block = milk.new_block([true_param])
  let else_block = milk.new_block([false_param])
  entry.append_inst(milk.new_inst(Scalar(IntConst(1L)), [], [cond]))
  entry.append_inst(milk.new_inst(Scalar(IntConst(42L)), [], [true_value]))
  entry.append_inst(milk.new_inst(Scalar(IntConst(7L)), [], [false_value]))
  entry.set_terminator(
    Branch(cond, then_block.id, [true_value], else_block.id, [false_value]),
  )
  then_block.set_terminator(Return([true_param]))
  else_block.set_terminator(Return([false_param]))
  let plan = compile_core_test(milk, X64)
  debug_inspect(
    plan,
    content=(
      #|{
      #|  code: [
      #|    185,
      #|    1,
      #|    0,
      #|    0,
      #|    0,
      #|    184,
      #|    42,
      #|    0,
      #|    0,
      #|    0,
      #|    186,
      #|    7,
      #|    0,
      #|    0,
      #|    0,
      #|    133,
      #|    201,
      #|    117,
      #|    4,
      #|    72,
      #|    137,
      #|    208,
      #|    195,
      #|    195,
      #|  ],
      #|  frame_size: 0,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
}

///|
test "plan MilkIR CallPtr through reusable JIT pipeline" {
  let signature = @milkir.Signature([Ptr, Ptr, I64], [I64])
  let milk = @milkir.Function::with_signature("callptr64", signature)
  let callee = milk.param(0).unwrap()
  let vmctx = milk.param(1).unwrap()
  let arg = milk.param(2).unwrap()
  let result = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Call(Pointer(2, 1)), [callee, vmctx, arg], [result]),
  )
  entry.set_terminator(Return([result]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  debug_inspect(
    bytes,
    content=(
      #|[
      #|  85,
      #|  72,
      #|  137,
      #|  229,
      #|  72,
      #|  137,
      #|  248,
      #|  72,
      #|  137,
      #|  247,
      #|  72,
      #|  137,
      #|  214,
      #|  255,
      #|  208,
      #|  93,
      #|  195,
      #|]
    ),
  )
}

///|
test "entry trampoline signature planning lives in wasmoon_jit" {
  inspect(
    @wasmoon_jit.count_entry_trampoline_slots([I64, V128, ExternRef]),
    content="4",
  )
  let cache = @wasmoon_jit.EntryTrampolineCache()
  let bindings = cache.bind(None)
  defer bindings.clear()
  // Direct integer fast path
  inspect(
    bindings.address([I64, I64], [I64]) ==
    bindings.address([ExternRef, RefAny], [StructRef]),
    content="true",
  )
  inspect(
    bindings.address([I64, I64], [I64]) == bindings.address([I64], [I64, I64]),
    content="false",
  )
  // Generated byte-key cache path covering I32, I64/ref normalization, F32, F64, V128, and param/result separator
  inspect(
    bindings.address([I32, F32, F64, V128, I64], [ExternRef]) ==
    bindings.address([I32, F32, F64, V128, RefAny], [StructRef]),
    content="true",
  )
  inspect(
    bindings.address([I32, F64], [F64]) == bindings.address([I64, F64], [F64]),
    content="false",
  )
  inspect(
    bindings.address([F32, F64], [V128]) == bindings.address([F64, F32], [V128]),
    content="false",
  )
  inspect(
    bindings.address([F64, F64], [F64]) == bindings.address([F64], [F64, F64]),
    content="false",
  )
}

///|
test "plan hostcall import trampoline values_vec layout" {
  let params : Array[@types.ValueType] = [
    I32,
    I64,
    F32,
    F64,
    V128,
    ExternRef,
    I64,
  ]
  let results : Array[@types.ValueType] = [I64, V128, F32]
  let layout = @wasmoon_jit.plan_hostcall_import_trampoline_layout(
    params, results,
  )
  inspect(layout.arg_slots, content="8")
  inspect(layout.result_slots, content="4")
  inspect(layout.values_vec_bytes, content="96")
  inspect(@wasmoon_jit.hostcall_value_slot_count(V128), content="2")
  inspect(@wasmoon_jit.hostcall_value_byte_count(V128), content="16")
  inspect(@wasmoon_jit.hostcall_value_slot_count(ExternRef), content="1")
}

///|
test "machine-code entry trampolines support V128 registers" {
  let params : Array[@types.ValueType] = [V128]
  let results : Array[@types.ValueType] = [V128]
  let x64_code = @wasmoon_jit.build_entry_trampoline_bytes(params, results, X64) catch {
    err => fail(Repr(err).to_string())
  }
  let mut x64_has_load = false
  let mut x64_has_store = false
  for i in 0..<(x64_code.length() - 3) {
    if x64_code[i] == b'\xf3' &&
      x64_code[i + 2] == b'\x0f' &&
      x64_code[i + 3] == b'\x6f' {
      x64_has_load = true
    }
    if x64_code[i] == b'\xf3' &&
      x64_code[i + 2] == b'\x0f' &&
      x64_code[i + 3] == b'\x7f' {
      x64_has_store = true
    }
  }
  inspect(x64_has_load, content="true")
  inspect(x64_has_store, content="true")
  let a64_code = @wasmoon_jit.build_entry_trampoline_bytes(
    params,
    results,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  let mut a64_has_load = false
  let mut a64_has_store = false
  for i in 0..<(a64_code.length() - 3) {
    if a64_code[i + 3] == b'\x3d' {
      if (a64_code[i + 2].to_int() & 0xc0) == 0xc0 {
        a64_has_load = true
      } else if (a64_code[i + 2].to_int() & 0x80) == 0x80 {
        a64_has_store = true
      }
    }
  }
  inspect(a64_has_load, content="true")
  inspect(a64_has_store, content="true")
}

///|
test "hostcall trampolines support V128 registers" {
  let params : Array[@types.ValueType] = [V128]
  let results : Array[@types.ValueType] = [V128]
  let x64_host = @wasmoon_jit.build_hostcall_import_bytes(
    params,
    results,
    0,
    X64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  // XMM0 and RSP need no REX prefix.
  let mut x64_has_store = false
  let mut x64_has_load = false
  for i in 0..<(x64_host.length() - 2) {
    if x64_host[i] == b'\xf3' && x64_host[i + 1] == b'\x0f' {
      x64_has_store = x64_has_store || x64_host[i + 2] == b'\x7f'
      x64_has_load = x64_has_load || x64_host[i + 2] == b'\x6f'
    }
  }
  inspect(x64_has_store, content="true")
  inspect(x64_has_load, content="true")
  let a64_host = @wasmoon_jit.build_hostcall_import_bytes(
    params,
    results,
    0,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  let mut a64_has_store = false
  let mut a64_has_load = false
  for i in 0..<(a64_host.length() - 3) {
    if a64_host[i + 3] == b'\x3d' {
      if (a64_host[i + 2].to_int() & 0xc0) == 0xc0 {
        a64_has_load = true
      } else if (a64_host[i + 2].to_int() & 0x80) == 0x80 {
        a64_has_store = true
      }
    }
  }
  inspect(a64_has_store, content="true")
  inspect(a64_has_load, content="true")
}

///|
fn code_contains_pair(code : Array[Int32], b0 : Int32, b1 : Int32) -> Bool {
  if code.length() < 2 {
    return false
  }
  for i in 0..<(code.length() - 1) {
    if code[i] == b0 && code[i + 1] == b1 {
      return true
    }
  }
  false
}

///|
fn code_contains_x64_rsp_int_load(code : Array[Byte]) -> Bool {
  if code.length() < 4 {
    return false
  }
  for i in 0..<(code.length() - 3) {
    if code[i] == b'\x4c' &&
      code[i + 1] == b'\x8b' &&
      (code[i + 2].to_int() & 0x3f) == 0x14 &&
      code[i + 2].to_int() < 0xc0 &&
      code[i + 3] == b'\x24' {
      return true
    }
  }
  false
}

///|
fn code_contains_x64_rsp_int_store(code : Array[Byte]) -> Bool {
  if code.length() < 4 {
    return false
  }
  for i in 0..<(code.length() - 3) {
    if code[i] == b'\x4c' &&
      code[i + 1] == b'\x89' &&
      (code[i + 2].to_int() & 0x3f) == 0x14 &&
      code[i + 2].to_int() < 0xc0 &&
      code[i + 3] == b'\x24' {
      return true
    }
  }
  false
}

///|
fn code_contains_x64_r11_store_to_r12(code : Array[Byte]) -> Bool {
  if code.length() < 4 {
    return false
  }
  for i in 0..<(code.length() - 3) {
    if code[i] == b'\x4d' &&
      code[i + 1] == b'\x89' &&
      (code[i + 2].to_int() & 0x3f) == 0x1c &&
      code[i + 2].to_int() < 0xc0 &&
      code[i + 3] == b'\x24' {
      return true
    }
  }
  false
}

///|
fn code_contains_x64_r14_int_load(code : Array[Byte]) -> Bool {
  if code.length() < 3 {
    return false
  }
  for i in 0..<(code.length() - 2) {
    if code[i] == b'\x4d' &&
      code[i + 1] == b'\x8b' &&
      (code[i + 2].to_int() & 0x3f) == 0x16 &&
      code[i + 2].to_int() < 0xc0 {
      return true
    }
  }
  false
}

///|
fn code_contains_x64_r14_int_store(code : Array[Byte]) -> Bool {
  if code.length() < 3 {
    return false
  }
  for i in 0..<(code.length() - 2) {
    if code[i] == b'\x4d' &&
      code[i + 1] == b'\x89' &&
      (code[i + 2].to_int() & 0x3f) == 0x16 &&
      code[i + 2].to_int() < 0xc0 {
      return true
    }
  }
  false
}

///|
fn code_contains_a64_x16_mem_base(
  code : Array[Byte],
  opcode : Int32,
  base : Int32,
) -> Bool {
  if code.length() < 4 {
    return false
  }
  let expected = opcode | ((base & 31) << 5) | 16
  let mask = 0xffc003ff
  for i in 0..<(code.length() - 3) {
    let word = code[i].to_int() |
      (code[i + 1].to_int() << 8) |
      (code[i + 2].to_int() << 16) |
      (code[i + 3].to_int() << 24)
    if (word & mask) == expected {
      return true
    }
  }
  false
}

///|
fn code_contains_a64_x16_load_from_base(
  code : Array[Byte],
  base : Int32,
) -> Bool {
  code_contains_a64_x16_mem_base(code, 0xf9400000, base)
}

///|
fn code_contains_a64_x16_store_to_base(
  code : Array[Byte],
  base : Int32,
) -> Bool {
  code_contains_a64_x16_mem_base(code, 0xf9000000, base)
}

///|
test "hostcall trampolines support stack-passed arguments" {
  let x64_params : Array[@types.ValueType] = [I64, I64, I64, I64, I64, I64]
  let a64_params : Array[@types.ValueType] = [
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
  ]
  let results : Array[@types.ValueType] = []
  let x64_host = @wasmoon_jit.build_hostcall_import_bytes(
    x64_params,
    results,
    0,
    X64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_x64_rsp_int_load(x64_host), content="true")
  inspect(code_contains_x64_rsp_int_store(x64_host), content="true")
  let a64_host = @wasmoon_jit.build_hostcall_import_bytes(
    a64_params,
    results,
    0,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_a64_x16_load_from_base(a64_host, 31), content="true")
  inspect(code_contains_a64_x16_store_to_base(a64_host, 31), content="true")
}

///|
test "entry trampolines support stack-passed arguments" {
  let x64_params : Array[@types.ValueType] = [I64, I64, I64, I64, I64, I64]
  let a64_params : Array[@types.ValueType] = [
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
  ]
  let results : Array[@types.ValueType] = []
  let x64_code = @wasmoon_jit.build_entry_trampoline_bytes(
    x64_params,
    results,
    X64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_x64_r14_int_load(x64_code), content="true")
  inspect(code_contains_x64_rsp_int_store(x64_code), content="true")
  let a64_code = @wasmoon_jit.build_entry_trampoline_bytes(
    a64_params,
    results,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_a64_x16_load_from_base(a64_code, 19), content="true")
  inspect(code_contains_a64_x16_store_to_base(a64_code, 31), content="true")
}

///|
test "hostcall trampolines support overflow result areas" {
  let params : Array[@types.ValueType] = []
  let results : Array[@types.ValueType] = [
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
  ]
  let x64_host = @wasmoon_jit.build_hostcall_import_bytes(
    params,
    results,
    0,
    X64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_x64_rsp_int_load(x64_host), content="true")
  inspect(code_contains_x64_r11_store_to_r12(x64_host), content="true")
  let a64_host = @wasmoon_jit.build_hostcall_import_bytes(
    params,
    results,
    0,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_a64_x16_load_from_base(a64_host, 31), content="true")
  inspect(code_contains_a64_x16_store_to_base(a64_host, 23), content="true")
}

///|
test "entry trampolines support overflow result areas" {
  let params : Array[@types.ValueType] = []
  let results : Array[@types.ValueType] = [
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
    I64,
  ]
  let x64_code = @wasmoon_jit.build_entry_trampoline_bytes(params, results, X64) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_x64_rsp_int_load(x64_code), content="true")
  inspect(code_contains_x64_r14_int_store(x64_code), content="true")
  let a64_code = @wasmoon_jit.build_entry_trampoline_bytes(
    params,
    results,
    AArch64,
  ) catch {
    err => fail(Repr(err).to_string())
  }
  inspect(code_contains_a64_x16_load_from_base(a64_code, 31), content="true")
  inspect(code_contains_a64_x16_store_to_base(a64_code, 19), content="true")
}

///|
test "plan MilkIR floating point through reusable JIT pipeline" {
  let signature = @milkir.Signature([F64, F64], [F64])
  let milk = @milkir.Function::with_signature("fadd64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let sum = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(FloatBinary(Add)), [lhs, rhs], [sum]))
  entry.set_terminator(Return([sum]))
  let plan = compile_core_test(milk, X64)
  debug_inspect(
    plan,
    content=(
      #|{
      #|  code: [242, 15, 88, 193, 195],
      #|  frame_size: 0,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
}

///|
test "plan MilkIR floating abs and neg through reusable JIT pipeline" {
  let signature = @milkir.Signature([F64], [F64])
  let milk = @milkir.Function::with_signature("fabs_fneg64", signature)
  let input = milk.param(0).unwrap()
  let neg = milk.new_value(F64)
  let abs = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(FloatUnary(Neg)), [input], [neg]))
  entry.append_inst(milk.new_inst(Scalar(FloatUnary(Abs)), [neg], [abs]))
  entry.set_terminator(Return([abs]))
  let plan = compile_core_test(milk, X64)
  let mut has_abs_mask = false
  let mut has_neg_mask = false
  for byte in plan.code {
    if byte == 0x54 {
      has_abs_mask = true
    }
    if byte == 0x57 {
      has_neg_mask = true
    }
  }
  inspect(has_abs_mask, content="true")
  inspect(has_neg_mask, content="true")
  inspect(plan.code.contains(0xc3), content="true")
}

///|
test "plan MilkIR f64 const through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([], [F64])
  let milk = @milkir.Function::with_signature("fconst64_x64", signature)
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(
      Scalar(FloatConst64((1.5 : Double).reinterpret_as_uint64())),
      [],
      [output],
    ),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  inspect(bytes.length() > 0, content="true")
  inspect(bytes.contains(0xc3), content="true")
}

///|
test "plan MilkIR f32 const through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([], [F32])
  let milk = @milkir.Function::with_signature("fconst32_aarch64", signature)
  let output = milk.new_value(F32)
  let entry = milk.new_block([])
  let bits = (1.25 : Float).reinterpret_as_uint()
  entry.append_inst(milk.new_inst(Scalar(FloatConst32(bits)), [], [output]))
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_fmov_w_to_s = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 2] == 0x27 && plan.code[i + 3] == 0x1e {
      has_fmov_w_to_s = true
    }
  }
  inspect(has_fmov_w_to_s, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR float promote through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([F32], [F64])
  let milk = @milkir.Function::with_signature("fpromote_x64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Convert(FloatPromote)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_cvtss2sd = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0xf3 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x5a {
      has_cvtss2sd = true
    }
  }
  inspect(has_cvtss2sd, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR float demote through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([F64], [F32])
  let milk = @milkir.Function::with_signature("fdemote_aarch64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(F32)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Convert(FloatDemote)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_fcvt_s_d = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x40) == 0x40 &&
      plan.code[i + 2] == 0x62 &&
      plan.code[i + 3] == 0x1e {
      has_fcvt_s_d = true
    }
  }
  inspect(has_fcvt_s_d, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR float ceil through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([F32], [F32])
  let milk = @milkir.Function::with_signature("fceil_x64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(F32)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(FloatUnary(Ceil)), [input], [output]))
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_roundss_ceil = false
  for i in 0..<(plan.code.length() - 4) {
    if plan.code[i] == 0x0f &&
      plan.code[i + 1] == 0x3a &&
      plan.code[i + 2] == 0x0a &&
      plan.code[i + 4] == 0x02 {
      has_roundss_ceil = true
    }
  }
  inspect(has_roundss_ceil, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR float nearest through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([F64], [F64])
  let milk = @milkir.Function::with_signature("fnearest_aarch64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(FloatUnary(Nearest)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_frintn_d = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x40) == 0x40 &&
      plan.code[i + 2] == 0x64 &&
      plan.code[i + 3] == 0x1e {
      has_frintn_d = true
    }
  }
  inspect(has_frintn_d, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR float compare through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([F64, F64], [I32])
  let milk = @milkir.Function::with_signature("fcmp_eq_x64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let output = milk.new_value(I32)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(FloatCompare(Eq)), [lhs, rhs], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_ucomisd = false
  let mut has_setnp = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0x66 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x2e {
      has_ucomisd = true
    }
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0x9b {
      has_setnp = true
    }
  }
  inspect(has_ucomisd, content="true")
  inspect(has_setnp, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR float compare through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([F32, F32], [I32])
  let milk = @milkir.Function::with_signature("fcmp_lt_aarch64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let output = milk.new_value(I32)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(FloatCompare(Lt)), [lhs, rhs], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_fcmp_s = false
  let mut has_cset_mi = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 2] & 0xe0) == 0x20 && plan.code[i + 3] == 0x1e {
      has_fcmp_s = true
    }
    if (plan.code[i + 1] & 0xf0) == 0x50 &&
      plan.code[i + 2] == 0x9f &&
      plan.code[i + 3] == 0x9a {
      has_cset_mi = true
    }
  }
  inspect(has_fcmp_s, content="true")
  inspect(has_cset_mi, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR generic memory through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, I32], [I32])
  let milk = @milkir.Function::with_signature("generic_mem_x64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(I32)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(milk.new_inst(Memory(Store(I32)), [ptr, value, offset], []))
  entry.append_inst(milk.new_inst(Memory(Load(I32)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([loaded]))
  let plan = compile_core_test(milk, X64)
  let mut has_store = false
  let mut has_load = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x89 {
      has_store = true
    }
    if plan.code[i] == 0x8b {
      has_load = true
    }
  }
  inspect(has_store, content="true")
  inspect(has_load, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR narrow memory through reusable x64 JIT pipeline" {
  let builder = @milkir.FunctionBuilder("narrow_mem_x64")
  let ptr = builder.add_param(Ptr)
  let value = builder.add_param(I32)
  builder.add_result(I32)
  builder.store_ptr_narrow(16, ptr, value, builder.iconst_i64(8L))
  let loaded = builder.load_ptr_narrow(
    I32,
    8,
    false,
    ptr,
    builder.iconst_i64(4L),
  )
  builder.return_([loaded])
  let plan = compile_core_test(builder.get_function(), X64)
  let mut has_store16 = false
  let mut has_load8u = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0x66 && plan.code[i + 1] == 0x89 {
      has_store16 = true
    }
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0xb6 {
      has_load8u = true
    }
  }
  inspect(has_store16, content="true")
  inspect(has_load8u, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR generic memory through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, I32], [I32])
  let milk = @milkir.Function::with_signature("generic_mem_aarch64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(I32)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(milk.new_inst(Memory(Store(I32)), [ptr, value, offset], []))
  entry.append_inst(milk.new_inst(Memory(Load(I32)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([loaded]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_str_w = false
  let mut has_ldr_w = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 3] == 0xb9 {
      has_str_w = true
    }
    if plan.code[i + 3] == 0xb9 && (plan.code[i + 2] & 0x40) == 0x40 {
      has_ldr_w = true
    }
  }
  inspect(has_str_w, content="true")
  inspect(has_ldr_w, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR scalar float memory through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, F64], [F64])
  let milk = @milkir.Function::with_signature("float_mem_x64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(F64)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(milk.new_inst(Memory(Store(F64)), [ptr, value, offset], []))
  entry.append_inst(milk.new_inst(Memory(Load(F64)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([loaded]))
  let plan = compile_core_test(milk, X64)
  let mut has_movsd_store = false
  let mut has_movsd_load = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0xf2 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x11 {
      has_movsd_store = true
    }
    if plan.code[i] == 0xf2 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x10 {
      has_movsd_load = true
    }
  }
  inspect(has_movsd_store, content="true")
  inspect(has_movsd_load, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR scalar float memory through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, F64], [F64])
  let milk = @milkir.Function::with_signature("float_mem_aarch64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(F64)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(milk.new_inst(Memory(Store(F64)), [ptr, value, offset], []))
  entry.append_inst(milk.new_inst(Memory(Load(F64)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([loaded]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_str_d = false
  let mut has_ldr_d = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 3] == 0xfd {
      if (plan.code[i + 2] & 0x40) == 0x40 {
        has_ldr_d = true
      } else {
        has_str_d = true
      }
    }
  }
  inspect(has_str_d, content="true")
  inspect(has_ldr_d, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR vector memory through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, V128], [])
  let milk = @milkir.Function::with_signature("vector_mem_x64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(V128)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(
    milk.new_inst(Memory(Store(V128)), [ptr, value, offset], []),
  )
  entry.append_inst(milk.new_inst(Memory(Load(V128)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([]))
  let plan = compile_core_test(milk, X64)
  let mut has_movdqu_store = false
  let mut has_movdqu_load = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0xf3 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x7f {
      has_movdqu_store = true
    }
    if plan.code[i] == 0xf3 &&
      plan.code[i + 1] == 0x0f &&
      plan.code[i + 2] == 0x6f {
      has_movdqu_load = true
    }
  }
  inspect(has_movdqu_store, content="true")
  inspect(has_movdqu_load, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR vector memory through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([Ptr, V128], [])
  let milk = @milkir.Function::with_signature("vector_mem_aarch64", signature)
  let ptr = milk.param(0).unwrap()
  let value = milk.param(1).unwrap()
  let loaded = milk.new_value(V128)
  let offset = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntConst(0L)), [], [offset]))
  entry.append_inst(
    milk.new_inst(Memory(Store(V128)), [ptr, value, offset], []),
  )
  entry.append_inst(milk.new_inst(Memory(Load(V128)), [ptr, offset], [loaded]))
  entry.set_terminator(Return([]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_str_q = false
  let mut has_ldr_q = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 3] == 0x3d {
      if (plan.code[i + 2] & 0xc0) == 0xc0 {
        has_ldr_q = true
      } else if (plan.code[i + 2] & 0x80) == 0x80 {
        has_str_q = true
      }
    }
  }
  inspect(has_str_q, content="true")
  inspect(has_ldr_q, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "emit VCode regalloc through reusable x64 pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("regalloc_x64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let sum = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntBinary(Add)), [lhs, rhs], [sum]))
  entry.set_terminator(Return([sum]))
  let plan = compile_core_test(milk, X64)
  debug_inspect(
    plan,
    content=(
      #|{
      #|  code: [72, 141, 4, 55, 195],
      #|  frame_size: 0,
      #|  relocations: [],
      #|  safepoints: [],
      #|}
    ),
  )
}

///|
test "plan Wasm body return area through reusable JIT pipeline" {
  let milk = @milkir.Function("wasm_return_area")
  milk.add_param(Ptr) |> ignore
  let values : Array[@milkir.Value] = []
  let entry = milk.new_block([])
  for i in 0..<9 {
    let value = milk.new_value(I64)
    milk.add_result(I64)
    entry.append_inst(
      milk.new_inst(Scalar(IntConst(i.to_int64())), [], [value]),
    )
    values.push(value)
  }
  entry.set_terminator(Return(values))
  let x64_plan = compile_wasm_test(
    milk,
    @wasm_milkir.WasmValidationContext::empty(),
    X64,
  )
  inspect(x64_plan.code.length() > 0, content="true")
  let a64_plan = compile_wasm_test(
    milk,
    @wasm_milkir.WasmValidationContext::empty(),
    AArch64,
  )
  inspect(a64_plan.code.length() > 0, content="true")
}

///|
test "plan MilkIR popcnt through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("popcnt_x64", signature)
  let value = milk.param(0).unwrap()
  let count = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntUnary(PopulationCount)), [value], [count]),
  )
  entry.set_terminator(Return([count]))
  let plan = compile_core_test(milk, X64)
  let mut has_shift = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0xd3 {
      has_shift = true
    }
  }
  inspect(has_shift, content="true")
  inspect(plan.code.contains(0xc3), content="true")
}

///|
test "plan MilkIR bitcast through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [F64])
  let milk = @milkir.Function::with_signature("bitcast_i64_f64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(Convert(Bitcast)), [input], [output]))
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_movq_to_xmm = false
  for i in 0..<(plan.code.length() - 2) {
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0x6e {
      has_movq_to_xmm = true
    }
  }
  inspect(has_movq_to_xmm, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR bitcast through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([F64], [I64])
  let milk = @milkir.Function::with_signature("bitcast_f64_i64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(Convert(Bitcast)), [input], [output]))
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_fmov_to_gpr = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 2] == 0x66 && plan.code[i + 3] == 0x9e {
      has_fmov_to_gpr = true
    }
  }
  inspect(has_fmov_to_gpr, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR sign-extension through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("sext8_x64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(SignExtendFrom(8)), [input], [output]))
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_movsx = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0xbe {
      has_movsx = true
    }
  }
  inspect(has_movsx, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR sign-extension through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("sext32_aarch64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(SignExtendFrom(32)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_sxtw = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x7c) == 0x7c &&
      plan.code[i + 2] == 0x40 &&
      plan.code[i + 3] == 0x93 {
      has_sxtw = true
    }
  }
  inspect(has_sxtw, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR unsigned extend through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I32], [I64])
  let milk = @milkir.Function::with_signature("uextend_x64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Convert(UnsignedExtend)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let mut has_mov32 = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x89 {
      has_mov32 = true
    }
  }
  inspect(has_mov32, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer reduce through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I32])
  let milk = @milkir.Function::with_signature("ireduce_aarch64", signature)
  let input = milk.param(0).unwrap()
  let output = milk.new_value(I32)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Convert(IntReduce)), [input], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_mov_w = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 3] == 0x2a {
      has_mov_w = true
    }
  }
  inspect(
    has_mov_w,
    content=(
      #|false
    ),
  )
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR integer select through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I32, I64, I64], [I64])
  let milk = @milkir.Function::with_signature("select_x64", signature)
  let cond = milk.param(0).unwrap()
  let true_value = milk.param(1).unwrap()
  let false_value = milk.param(2).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Select), [cond, true_value, false_value], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  inspect(
    code_contains_pair(bytes, 0x0f, 0x44) ||
    code_contains_pair(bytes, 0x0f, 0x45),
    content="true",
  )
  inspect(bytes.contains(0xc3), content="true")
}

///|
test "plan MilkIR floating point select through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I32, F64, F64], [F64])
  let milk = @milkir.Function::with_signature("select_f64_x64", signature)
  let cond = milk.param(0).unwrap()
  let true_value = milk.param(1).unwrap()
  let false_value = milk.param(2).unwrap()
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Select), [cond, true_value, false_value], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  debug_inspect(
    bytes,
    content=(
      #|[
      #|  133,
      #|  255,
      #|  102,
      #|  73,
      #|  15,
      #|  126,
      #|  194,
      #|  102,
      #|  73,
      #|  15,
      #|  126,
      #|  203,
      #|  77,
      #|  15,
      #|  69,
      #|  218,
      #|  102,
      #|  73,
      #|  15,
      #|  110,
      #|  195,
      #|  195,
      #|]
    ),
  )
}

///|
test "plan MilkIR integer select through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I32, I64, I64], [I64])
  let milk = @milkir.Function::with_signature("select_aarch64", signature)
  let cond = milk.param(0).unwrap()
  let true_value = milk.param(1).unwrap()
  let false_value = milk.param(2).unwrap()
  let output = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Select), [cond, true_value, false_value], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  inspect(plan.code.length() > 0, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR floating point select through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I32, F64, F64], [F64])
  let milk = @milkir.Function::with_signature("select_f64_aarch64", signature)
  let cond = milk.param(0).unwrap()
  let true_value = milk.param(1).unwrap()
  let false_value = milk.param(2).unwrap()
  let output = milk.new_value(F64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(Select), [cond, true_value, false_value], [output]),
  )
  entry.set_terminator(Return([output]))
  let plan = compile_core_test(milk, AArch64)
  inspect(plan.code.length() > 0, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR signed integer division through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("sdiv64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let quotient = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(SignedDiv)), [lhs, rhs], [quotient]),
  )
  entry.set_terminator(Return([quotient]))
  let plan = compile_core_test(milk, X64)
  let mut has_cqo = false
  let mut has_div_opcode = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x48 && plan.code[i + 1] == 0x99 {
      has_cqo = true
    }
  }
  for byte in plan.code {
    if byte == 0xf7 {
      has_div_opcode = true
    }
  }
  inspect(has_cqo, content="true")
  inspect(has_div_opcode, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR signed integer remainder through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("srem64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let rem = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(SignedRem)), [lhs, rhs], [rem]),
  )
  entry.set_terminator(Return([rem]))
  let plan = compile_core_test(milk, X64)
  let mut has_cqo = false
  let mut has_div_opcode = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x48 && plan.code[i + 1] == 0x99 {
      has_cqo = true
    }
  }
  for byte in plan.code {
    if byte == 0xf7 {
      has_div_opcode = true
    }
  }
  inspect(has_cqo, content="true")
  inspect(has_div_opcode, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR signed multiply-high through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("smulh64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let high = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(SignedMulHigh)), [lhs, rhs], [high]),
  )
  entry.set_terminator(Return([high]))
  let plan = compile_core_test(milk, X64)
  let mut has_mul_opcode = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0xf7 && (plan.code[i + 1] & 0x38) == 0x28 {
      has_mul_opcode = true
    }
  }
  inspect(has_mul_opcode, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer not through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("bnot64", signature)
  let input = milk.param(0).unwrap()
  let inverted = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntUnary(Not)), [input], [inverted]))
  entry.set_terminator(Return([inverted]))
  let plan = compile_core_test(milk, X64)
  let mut has_not_opcode = false
  for byte in plan.code {
    if byte == 0xf7 {
      has_not_opcode = true
    }
  }
  inspect(has_not_opcode, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer compare through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I32])
  let milk = @milkir.Function::with_signature("icmp_slt64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let is_less = milk.new_value(I32)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntCompare(Slt)), [lhs, rhs], [is_less]),
  )
  entry.set_terminator(Return([is_less]))
  let plan = compile_core_test(milk, X64)
  let mut has_xor_zero = false
  let mut has_setcc = false
  let mut has_movzx = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0x31 && plan.code[i + 1] == 0xc0 {
      has_xor_zero = true
    }
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0x9c {
      has_setcc = true
    }
    if plan.code[i] == 0x0f && plan.code[i + 1] == 0xb6 {
      has_movzx = true
    }
  }
  inspect(has_xor_zero, content="true")
  inspect(has_setcc, content="true")
  inspect(has_movzx, content="false")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer shift through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("shl64", signature)
  let value = milk.param(0).unwrap()
  let count = milk.param(1).unwrap()
  let shifted = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(ShiftLeft)), [value, count], [shifted]),
  )
  entry.set_terminator(Return([shifted]))
  let plan = compile_core_test(milk, X64)
  let mut has_shift_cl = false
  for byte in plan.code {
    if byte == 0xd3 {
      has_shift_cl = true
    }
  }
  inspect(has_shift_cl, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer rotate through reusable JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("rotr64", signature)
  let value = milk.param(0).unwrap()
  let count = milk.param(1).unwrap()
  let rotated = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(RotateRight)), [value, count], [rotated]),
  )
  entry.set_terminator(Return([rotated]))
  let plan = compile_core_test(milk, X64)
  let mut has_rotate_cl = false
  for i in 0..<(plan.code.length() - 1) {
    if plan.code[i] == 0xd3 && (plan.code[i + 1] & 0x38) == 0x08 {
      has_rotate_cl = true
    }
  }
  inspect(has_rotate_cl, content="true")
  inspect(plan.code[plan.code.length() - 1], content="195")
}

///|
test "plan MilkIR integer ctz through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("ctz64", signature)
  let value = milk.param(0).unwrap()
  let trailing = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntUnary(CountTrailingZeros)), [value], [trailing]),
  )
  entry.set_terminator(Return([trailing]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_rbit = false
  let mut has_clz = false
  for i in 0..<(plan.code.length() - 3) {
    if plan.code[i + 2] == 0xc0 && plan.code[i + 3] == 0xda {
      if (plan.code[i + 1] & 0x10) == 0 {
        has_rbit = true
      } else {
        has_clz = true
      }
    }
  }
  inspect(has_rbit, content="true")
  inspect(has_clz, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR integer clz through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("clz64_x64", signature)
  let value = milk.param(0).unwrap()
  let leading = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntUnary(CountLeadingZeros)), [value], [leading]),
  )
  entry.set_terminator(Return([leading]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  inspect(code_contains_pair(bytes, 0x0f, 0xbd), content="true")
  inspect(bytes.contains(0xc3), content="true")
}

///|
test "plan MilkIR integer ctz through reusable x64 JIT pipeline" {
  let signature = @milkir.Signature([I64], [I64])
  let milk = @milkir.Function::with_signature("ctz64_x64", signature)
  let value = milk.param(0).unwrap()
  let trailing = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntUnary(CountTrailingZeros)), [value], [trailing]),
  )
  entry.set_terminator(Return([trailing]))
  let plan = compile_core_test(milk, X64)
  let bytes = plan.code
  inspect(code_contains_pair(bytes, 0x0f, 0xbc), content="true")
  inspect(code_contains_pair(bytes, 0x0f, 0x44), content="true")
  inspect(bytes.contains(0xc3), content="true")
}

///|
test "plan MilkIR unsigned multiply-high through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("umulh64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let high = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(UnsignedMulHigh)), [lhs, rhs], [high]),
  )
  entry.set_terminator(Return([high]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_umulh = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x7c) == 0x7c &&
      (plan.code[i + 2] & 0xc0) == 0xc0 &&
      plan.code[i + 3] == 0x9b {
      has_umulh = true
    }
  }
  inspect(has_umulh, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR rotate-right through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("rotr64_aarch64", signature)
  let value = milk.param(0).unwrap()
  let count = milk.param(1).unwrap()
  let rotated = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(RotateRight)), [value, count], [rotated]),
  )
  entry.set_terminator(Return([rotated]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_rorv = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x2c) == 0x2c &&
      (plan.code[i + 2] & 0xc0) == 0xc0 &&
      plan.code[i + 3] == 0x9a {
      has_rorv = true
    }
  }
  inspect(has_rorv, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "plan MilkIR rotate-left through reusable AArch64 JIT pipeline" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("rotl64_aarch64", signature)
  let value = milk.param(0).unwrap()
  let count = milk.param(1).unwrap()
  let rotated = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(
    milk.new_inst(Scalar(IntBinary(RotateLeft)), [value, count], [rotated]),
  )
  entry.set_terminator(Return([rotated]))
  let plan = compile_core_test(milk, AArch64)
  let mut has_rorv = false
  for i in 0..<(plan.code.length() - 3) {
    if (plan.code[i + 1] & 0x2c) == 0x2c &&
      (plan.code[i + 2] & 0xc0) == 0xc0 &&
      plan.code[i + 3] == 0x9a {
      has_rorv = true
    }
  }
  inspect(has_rorv, content="true")
  inspect(plan.code[plan.code.length() - 4], content="192")
  inspect(plan.code[plan.code.length() - 1], content="214")
}

///|
test "reference encoding helpers roundtrip JIT values" {
  inspect(
    @wasmoon_jit.is_null_ref(@wasmoon_jit.encode_null_ref()),
    content="true",
  )
  debug_inspect(
    @wasmoon_jit.decode_funcref_idx(@wasmoon_jit.encode_funcref_idx(7)),
    content="Some(7)",
  )
  let tagged = @wasmoon_jit.tag_funcref_ptr(0x1000L)
  inspect(@wasmoon_jit.is_funcref_ptr(tagged), content="true")
  inspect(@wasmoon_jit.untag_funcref_ptr(tagged), content="4096")
  debug_inspect(
    @wasmoon_jit.decode_externref(@wasmoon_jit.encode_externref(11)),
    content="Some(11)",
  )
  debug_inspect(
    @wasmoon_jit.decode_gc_heap_ref(@wasmoon_jit.encode_gc_heap_ref(3)),
    content="Some(3)",
  )
  debug_inspect(
    @wasmoon_jit.decode_gc_heap_ref(@wasmoon_jit.encode_null_ref()),
    content="None",
  )
}

///|
test "VMContext reusable ABI layout matches JIT fixed prefix" {
  let layout = @wasmoon_jit.vmcontext_layout()
  inspect(layout.memory0_offset, content="0")
  inspect(layout.memory0_base_offset, content="8")
  inspect(layout.memory0_size_offset, content="16")
  inspect(layout.func_table_offset, content="24")
  inspect(layout.table0_base_offset, content="32")
  inspect(layout.table0_elements_offset, content="40")
  inspect(layout.globals_offset, content="48")
  inspect(layout.tables_offset, content="56")
  inspect(layout.table_count_offset, content="64")
  inspect(layout.func_count_offset, content="68")
  inspect(layout.table_sizes_offset, content="72")
  inspect(layout.table_max_sizes_offset, content="80")
  inspect(layout.memories_offset, content="88")
  inspect(layout.memory_count_offset, content="96")
  inspect(layout.debug_current_func_idx_offset, content="100")
  inspect(layout.gc_heap_ptr_offset, content="104")
  inspect(layout.gc_heap_limit_offset, content="112")
  inspect(layout.gc_heap_offset, content="120")
  inspect(layout.pointer_stride, content="8")
  inspect(layout.global_value_stride, content="8")
  inspect(layout.table_entry_value_offset, content="0")
  inspect(layout.table_entry_stride, content="16")
  inspect(layout.func_table_entry_stride, content="8")
  let memory = @wasmoon_jit.memory_descriptor_layout()
  inspect(memory.base_offset, content="0")
  inspect(memory.current_length_offset, content="8")
}

///|
test "entry bindings share normalized ABI signatures and distinguish result positions" {
  let cache = @wasmoon_jit.EntryTrampolineCache()
  let a = cache.bind(None)
  let b = cache.bind(None)
  let entry = a.address([I64, F32], [V128])
  assert_eq(b.address([ExternRef, F32], [V128]), entry)
  assert_true(b.address([I64], [F32, V128]) != entry)
  assert_true(b.address([I64, F64], [V128]) != entry)
  cache.clear()
  assert_true(cache.bind(None).address([I64, F32], [V128]) != entry)
  assert_eq(a.address([I64, F32], [V128]), entry)
}

///|
test "failed entry installation returns its quota and leaves no cache entry" {
  let quota = @jit_ffi.Quota(4096L)
  let cache = @wasmoon_jit.EntryTrampolineCache()
  let entries = cache.bind(Some(quota))
  fail_native_allocation_for_tests(1)
  defer fail_native_allocation_for_tests(0)
  try entries.address([F64], []) catch {
    @wasmoon_jit.JitInstallError::TrampolineAllocationFailed(..) => ()
    error => fail(error.to_string())
  } noraise {
    _ => fail("expected an entry allocation failure")
  }
  assert_eq(quota.used(), 0L)
  fail_native_allocation_for_tests(0)
  assert_true(entries.address([F64], []) != 0L)
  assert_true(quota.used() > 0L)
  entries.clear()
  assert_eq(quota.used(), 0L)
}

///|
test "trampoline batch transfers its charge once and refunds failed installation" {
  let quota = @jit_ffi.Quota(12L)
  let batch = @wasmoon_jit.TrampolineBatch(Some(quota))
  let code = [0, 0, 0, 0]
  assert_eq(batch.append(code), 0)
  assert_eq(batch.append(code), 4)
  assert_eq(quota.used(), 8L)
  let installed = batch.install()
  defer installed.release()
  assert_eq(batch.append(code), 0)
  assert_eq(quota.used(), 12L)
  fail_native_allocation_for_tests(1)
  defer fail_native_allocation_for_tests(0)
  try batch.install() catch {
    TrampolineAllocationFailed(code_size=4) => ()
    error => raise error
  } noraise {
    _ => fail("expected a batch allocation failure")
  }
  assert_eq(quota.used(), 8L)
  installed.release()
  assert_eq(quota.used(), 0L)
}
