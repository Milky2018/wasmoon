///|
test "x64 emit_edits_at preserves sequential scratch reload-then-spill order" {
  let builder : @vcode.Builder[X64Inst] = @vcode.Builder::new_with_protocol(
    "sequential_spill_edit",
    Internal,
    [],
    [],
  )
  let entry = builder.entry_block()
  let metadata = @vcode.InstructionMetadata::empty()
  let (def_inst, values) = builder.append_body(
    entry,
    LoadConstant(W64, 7UL),
    [],
    [@vcode.Output::any(I64)],
    [],
    metadata,
  )
  let v0 = values[0]
  let term = builder.set_terminator(entry, Return, [], [], [], metadata)
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  let s0 = allocation.create_stack_slot(I64, 8, 8)
  let s1 = allocation.create_stack_slot(I64, 8, 8)
  let r0 = int_physical(0)
  let r10 = int_physical(10)
  assert_true(allocation.assign_value(v0, Register(r0)))
  assert_true(allocation.assign_operand(def_inst, 0, r0))
  assert_true(
    allocation.add_edit(
      @vcode.Edit::spill(function.after(def_inst).unwrap(), v0, r0, s0),
    ),
  )
  assert_true(
    allocation.add_edit(
      @vcode.Edit::reload(function.before(term).unwrap(), v0, s0, r10),
    ),
  )
  assert_true(
    allocation.add_edit(
      @vcode.Edit::spill(function.before(term).unwrap(), v0, r10, s1),
    ),
  )
  @vcode.verify_allocation_invariants(function, allocation)
  let frame = plan_frame(function, allocation)
  let disasm = emit(function, allocation, frame).disassemble()
  let reload_idx = disasm
    .search_by(row => row.1.has_prefix("mov r10, "))
    .unwrap()
  let spill_idx = disasm.search_by(row => row.1.has_suffix(", r10")).unwrap()
  assert_true(reload_idx < spill_idx)
}

///|
test "large internal returns preserve the result in R11" {
  // Model only the last argument of an 8192-slot incoming area.
  let builder : @vcode.Builder[X64Inst] = @vcode.Builder::new_with_protocol(
    "large_return",
    Internal,
    [I64],
    [I64],
  )
  let entry = builder.entry_block()
  let metadata = @vcode.InstructionMetadata::empty()
  let (_, value) = builder.append_body(
    entry,
    IncomingStack(I64, 65528),
    [],
    [@vcode.Output::any_location(I64)],
    [],
    metadata,
  )
  builder.append_body(
    entry,
    OutgoingReg(I64, PhysicalReg(11, Int)),
    [@vcode.Input::any(value[0])],
    [],
    [],
    metadata,
  )
  |> ignore
  builder.set_terminator(entry, Return, [], [], [], metadata) |> ignore
  let function = builder.finish()
  let allocation = allocate(function)
  let frame = plan_frame(function, allocation)
  assert_eq(frame.incoming_args_size(), 65536)
  let code = emit(function, allocation, frame).disassemble()
  let writes = code.filter(row => row.1.has_prefix("mov r11, "))
  assert_eq(writes.length(), 1)
}

///|
test "x64 stack allocation probes every guard-page interval" {
  let buffer = CodeBuffer()
  emit_sp_adjust(buffer, true, 8192)
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="4881ec001000004c8b14244881ec001000004c8b1424",
  )
}

///|
test "x64 unsigned i32 extension writes the register when coalesced" {
  let buffer = CodeBuffer()
  let register = @vcode.PhysicalReg(0, Int)
  emit_conversion(buffer, ExtendI32ToI64(Unsigned), register, register)
  debug_inspect(buffer.code, content="[0x89, 0xc0]")
}

///|
test "x64 unsigned i32 to float conversion zero-extends its input" {
  let buffer = CodeBuffer()
  try! emit_conversion(
    buffer,
    IntToFloat(I32, F32, Unsigned),
    PhysicalReg(0, Int),
    PhysicalReg(0, FpVector),
  )
  debug_inspect(
    buffer.code,
    content=(
      #|[0x41, 0x89, 0xc2, 0xf3, 0x49, 0x0f, 0x2a, 0xc2]
    ),
  )
}

///|
test "x64 unsigned vector compare preserves a coalesced right operand" {
  let buffer = CodeBuffer()
  let left = @vcode.PhysicalReg(0, FpVector)
  let right_and_destination = @vcode.PhysicalReg(1, FpVector)
  try! emit_vector_int_compare(
    buffer,
    I32x4,
    LessThan(Unsigned),
    left,
    right_and_destination,
    right_and_destination,
  )
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="41ba0000008066450f6ef266450f70f600440f28f866410fefce66450feffe66410f66cf",
  )
}

///|
test "x64 vector swizzle preserves a coalesced index operand" {
  let table = @vcode.PhysicalReg(0, FpVector)
  let indices_and_destination = @vcode.PhysicalReg(1, FpVector)
  let buffer = CodeBuffer()
  emit_vector_table_lookup(
    buffer, table, indices_and_destination, indices_and_destination,
  )
  assert_false(buffer.emitted_features.avx)
  // movaps xmm15, xmm1; movaps xmm1, xmm0; materialize 0x70..70 in xmm14; paddusb xmm15, xmm14; pshufb xmm1, xmm15.
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="440f28f90f28c841ba7070707066450f6ef266450f70f60066450fdcfe66410f3800cf",
  )
  let avx_buffer = CodeBuffer(features={ ..X64Features::baseline(), avx: true, })
  emit_vector_table_lookup(
    avx_buffer, table, indices_and_destination, indices_and_destination,
  )
  assert_true(avx_buffer.emitted_features.avx)
  // materialize 0x70..70 in xmm14; vpaddusb xmm15, xmm1, xmm14; vpshufb xmm1, xmm0, xmm15.
  inspect(
    @hex.encode(Bytes::from_array(avx_buffer.code)),
    content="41ba7070707066450f6ef266450f70f600c44171dcfec4c27900cf",
  )
}

///|
test "x64 vector swizzle allocation reuses a dead table in SSE and elides moves in AVX" {
  let abi = InternalAbi::new(7, 12, [0, 1], [0, 1, 2, 3], [0], [0, 1])
  let meta : @native.SourceLocation? = None
  let params : Array[@native.ValueType] = [Ptr64, V128, V128]
  for avx in [false, true] {
    let features = { ..X64Features::baseline(), avx, }
    let session = DirectLoweringSession::new(
      "swizzle_keep_indices",
      Internal,
      params,
      [V128, V128],
      LoweringContext(abi),
      features~,
    )
    let builder = @lowering.DirectBuilder::new(params, session.sink())
    let args = builder.parameters()
    let out = builder.emit_value(
      Vector(Swizzle),
      [args[1], args[2]],
      V128,
      meta,
    )
    builder.return_([out, args[2]])
    builder.finish()
    let compiler = CompilationSession(features~)
    let (obj, _) = compiler.compile_selected(session.finish_selected())
    assert_eq(compiler.emitted_features().avx, avx)
    let disasm = obj.disassemble()
    assert_false(disasm.any(row => row.1.contains("<")))
    if avx {
      assert_eq(disasm.filter(row => row.1.has_prefix("movaps ")).length(), 0)
      assert_true(disasm.any(row => row.1.has_prefix("vpaddusb ")))
      assert_true(disasm.any(row => row.1.has_prefix("vpshufb ")))
    } else {
      // Reusing `table` in `xmm0` elides `movaps xmm0, xmm0`, leaving only `movaps xmm15, xmm1`.
      assert_eq(disasm.filter(row => row.1.has_prefix("movaps ")).length(), 1)
      assert_true(disasm.any(row => row.1.has_prefix("paddusb ")))
      assert_true(disasm.any(row => row.1.has_prefix("pshufb ")))
    }
  }
}

///|
test "x64 float copysign preserves coalesced and distinct operands" {
  let magnitude = @vcode.PhysicalReg(0, FpVector)
  let sign = @vcode.PhysicalReg(1, FpVector)
  let distinct = @vcode.PhysicalReg(2, FpVector)
  let sign_coalesced32 = CodeBuffer()
  try! emit_float_copy_sign(sign_coalesced32, F32, magnitude, sign, sign)
  inspect(
    @hex.encode(Bytes::from_array(sign_coalesced32.code)),
    content="41ba0000008066450f6efa410f54cf440f55f8410f56cf",
  )
  let sign_coalesced64 = CodeBuffer()
  try! emit_float_copy_sign(sign_coalesced64, F64, magnitude, sign, sign)
  inspect(
    @hex.encode(Bytes::from_array(sign_coalesced64.code)),
    content="49ba0000000000000080664d0f6efa66410f54cf66440f55f866410f56cf",
  )
  let mag_coalesced32 = CodeBuffer()
  try! emit_float_copy_sign(mag_coalesced32, F32, magnitude, sign, magnitude)
  inspect(
    @hex.encode(Bytes::from_array(mag_coalesced32.code)),
    content="41ba0000008066450f6efa450f28f7440f54f1440f55f8410f28c7410f56c6",
  )
  let distinct32 = CodeBuffer()
  try! emit_float_copy_sign(distinct32, F32, magnitude, sign, distinct)
  inspect(
    @hex.encode(Bytes::from_array(distinct32.code)),
    content="41ba0000008066450f6efa410f28d70f55d0440f54f9410f56d7",
  )
}

///|
test "x64 i8x16 vector multiply preserves coalesced operands" {
  let left = @vcode.PhysicalReg(0, FpVector)
  let right = @vcode.PhysicalReg(1, FpVector)
  let distinct = @vcode.PhysicalReg(2, FpVector)
  let left_coalesced = CodeBuffer()
  try! emit_vector_int_binary(left_coalesced, I8x16, Mul, left, right, left)
  assert_false(left_coalesced.emitted_features.avx)
  inspect(
    @hex.encode(Bytes::from_array(left_coalesced.code)),
    content="440f28f066410f71d608440f28f966410f71d70866450fd5f766410f71f608660fd5c141baff00ff0066450f6efa66450f70ff0066410fdbc766410febc6",
  )
  let right_coalesced = CodeBuffer()
  try! emit_vector_int_binary(right_coalesced, I8x16, Mul, left, right, right)
  assert_false(right_coalesced.emitted_features.avx)
  inspect(
    @hex.encode(Bytes::from_array(right_coalesced.code)),
    content="440f28f066410f71d608440f28f966410f71d70866450fd5f766410f71f608660fd5c841baff00ff0066450f6efa66450f70ff0066410fdbcf66410febce",
  )
  let avx_mul = CodeBuffer(features={ ..X64Features::baseline(), avx: true, })
  try! emit_vector_int_binary(avx_mul, I8x16, Mul, left, right, distinct)
  assert_true(avx_mul.emitted_features.avx)
  inspect(
    @hex.encode(Bytes::from_array(avx_mul.code)),
    content="440f28f066410f71d608440f28f966410f71d70866450fd5f766410f71f608c5f9d5d141baff00ff0066450f6efa66450f70ff0066410fdbd766410febd6",
  )
}

///|
test "x64 atomic rmw sub preserves an aliased address and value" {
  let buffer = CodeBuffer()
  let aliased = @vcode.PhysicalReg(0, Int)
  let trap_offset = try! emit_atomic_rmw(
    buffer,
    W64,
    Sub,
    aliased,
    aliased,
    aliased,
  )
  assert_eq(trap_offset, 6)
  // mov r10, rax; neg r10; lock xadd [rax], r10; mov rax, r10.
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="4989c249f7daf04c0fc1104c89d0",
  )
}

///|
test "x64 i64 vector compare preserves a coalesced input" {
  let buffer = CodeBuffer()
  let left_and_destination = @vcode.PhysicalReg(0, FpVector)
  let right = @vcode.PhysicalReg(1, FpVector)
  try! emit_vector_int_compare(
    buffer,
    I64x2,
    GreaterThan(Signed),
    left_and_destination,
    right,
    left_and_destination,
  )
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="440f28f0664d0f3a16f20066490f3a16cb004d39da410f9fc2450fb6d249f7da" +
      "66490f6ec2664d0f3a16f20166490f3a16cb014d39da410f9fc2450fb6d249f7" +
      "da66490f3a22c201",
  )
}

///|
test "x64 pseudo min preserves a coalesced left operand" {
  let buffer = CodeBuffer()
  let left_and_destination = @vcode.PhysicalReg(0, FpVector)
  let right = @vcode.PhysicalReg(1, FpVector)
  try! emit_vector_float_binary(
    buffer,
    F32x4,
    PseudoMin,
    left_and_destination,
    right,
    left_and_destination,
  )
  debug_inspect(
    buffer.code,
    content=(
      #|[0x44, 0x0f, 0x28, 0xf0, 0x0f, 0x28, 0xc1, 0x41, 0x0f, 0x5d, 0xc6]
    ),
  )
}

///|
test "x64 signed pairwise extension preserves a coalesced input" {
  let buffer = CodeBuffer()
  let source_and_destination = @vcode.PhysicalReg(0, FpVector)
  try! emit_vector_int_unary(
    buffer,
    I16x8,
    ExtendAddPairwise(Signed),
    source_and_destination,
    source_and_destination,
  )
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="440f28f841ba0101010166450f6ef266450f70f600410f28c666410f3804c7",
  )
}

///|
test "x64 demote preserves a coalesced input" {
  let buffer = CodeBuffer()
  let source_and_destination = @vcode.PhysicalReg(0, FpVector)
  try! emit_vector_conversion(
    buffer,
    DemoteZeroF64x2,
    source_and_destination,
    source_and_destination,
  )
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="440f28f00f57c066410f5ac6",
  )
}

///|
test "x64 vector and-not keeps complement operand order with overlapping outputs" {
  let first = @vcode.PhysicalReg(0, FpVector)
  let second = @vcode.PhysicalReg(1, FpVector)
  for destination in 0..<3 {
    let buffer = CodeBuffer()
    emit_vector_bitwise(
      buffer,
      AndNot,
      first,
      second,
      second,
      PhysicalReg(destination, FpVector),
    )
    // movaps xmm14, xmm1; pandn xmm14, xmm0; movaps destination, xmm14.
    inspect(
      buffer.code ==
      [
        0x44,
        0x0f,
        0x28,
        0xf1,
        0x66,
        0x44,
        0x0f,
        0xdf,
        0xf0,
        0x41,
        0x0f,
        0x28,
        (0xc6 + 8 * destination).to_byte(),
      ],
      content="true",
    )
  }
}

///|
test "x64_target internal leaf functions establish an unwindable frame record" {
  let builder : @vcode.Builder[X64Inst] = @vcode.Builder::new_with_protocol(
    "leaf_frame",
    Internal,
    [Ptr64],
    [],
  )
  builder.set_terminator(
    builder.entry_block(),
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  |> ignore
  let function = builder.finish()
  verify_vcode(function)
  let allocation = allocate(function)
  let frame = plan_frame(function, allocation)
  assert_eq(frame.frame_size(), 8)
  let object = emit(function, allocation, frame)
  assert_true(
    object
    .unwind()
    .any(directive => {
      directive.operation is SetFramePointer(Int, 5, cfa_offset=16)
    }),
  )
}

///|
test "x64 scalar memory uses a signed displacement without address synthesis" {
  let buffer = CodeBuffer()
  let base = @vcode.PhysicalReg(0, Int)
  let (address, offset) = scalar_memory_address(
    buffer,
    base,
    W64,
    (-240L).reinterpret_as_uint64(),
  )
  assert_true(address == base)
  assert_eq(offset, -240)
  assert_true(buffer.code.is_empty())
}

///|
test "x64 constant emission selects compact zero, u32, s32, and imm64 encodings" {
  let buffer = CodeBuffer()
  // xor eax, eax (31 c0)
  emit_constant(buffer, W64, PhysicalReg(0, Int), 0UL)
  // mov r8d, 0x12345678 (41 b8 78 56 34 12)
  emit_constant(buffer, W64, PhysicalReg(8, Int), 0x12345678UL)
  // mov rax, -16 (48 c7 c0 f0 ff ff ff)
  emit_constant(
    buffer,
    W64,
    PhysicalReg(0, Int),
    (-16L).reinterpret_as_uint64(),
  )
  // movabs rax, 0x123456789abcdef0 (48 b8 f0 de bc 9a 78 56 34 12)
  emit_constant(buffer, W64, PhysicalReg(0, Int), 0x123456789ABCDEF0UL)
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="31c041b87856341248c7c0f0ffffff48b8f0debc9a78563412",
  )
}

///|
test "x64 commutative binary ops avoid scratch bounce and distinct add uses lea" {
  let buffer = CodeBuffer()
  // destination == right: xor ecx, eax (31 c1)
  emit_int_binary(
    buffer,
    W32,
    Eor,
    PhysicalReg(1, Int),
    PhysicalReg(0, Int),
    PhysicalReg(1, Int),
  )
  // distinct destination: lea rdx, [rax + rcx] (48 8d 14 08)
  emit_int_binary(
    buffer,
    W64,
    Add,
    PhysicalReg(2, Int),
    PhysicalReg(0, Int),
    PhysicalReg(1, Int),
  )
  inspect(@hex.encode(Bytes::from_array(buffer.code)), content="31c1488d1408")
}

///|
test "x64 SIB indexed loads encode rbp/r13 disp8=0 and r12/high-reg REX.X" {
  let buffer = CodeBuffer()
  // mov rax, [rbp + rcx*4 + 0] -> 48 8b 44 8d 00
  try! emit_scalar_load_indexed(
    buffer,
    W64,
    None,
    I64,
    PhysicalReg(5, Int),
    PhysicalReg(1, Int),
    2,
    0,
    PhysicalReg(0, Int),
  )
  // mov r9d, [r13 + r12*8 + 0] -> 47 8b 4c e5 00
  try! emit_scalar_load_indexed(
    buffer,
    W32,
    None,
    I32,
    PhysicalReg(13, Int),
    PhysicalReg(12, Int),
    3,
    0,
    PhysicalReg(9, Int),
  )
  // mov eax, [r12 + r8*2 + 0] -> 43 8b 04 44
  try! emit_scalar_load_indexed(
    buffer,
    W32,
    None,
    I32,
    PhysicalReg(12, Int),
    PhysicalReg(8, Int),
    1,
    0,
    PhysicalReg(0, Int),
  )
  inspect(
    @hex.encode(Bytes::from_array(buffer.code)),
    content="488b448d00478b4ce500438b0444",
  )
}

///|
test "x64 forward rel8 bound preserves Int64 distances and accounts for live-through edge edits" {
  // Large cumulative Int64 prefix values never saturate to equal values.
  let large_far = CodeBuffer(block_layout_index=[0, 1, 2], layout_max_prefix=[
    0L, 100_000_000L, 100_000_500L,
  ])
  large_far.current_layout_index = 0
  inspect(large_far.can_use_forward_rel8(2, 0), content="false")

  let large_near = CodeBuffer(block_layout_index=[0, 1, 2], layout_max_prefix=[
    0L, 100_000_000L, 100_000_080L,
  ])
  large_near.current_layout_index = 0
  inspect(large_near.can_use_forward_rel8(2, 0), content="true")

  // Map-backed 128-bit constant pool deduplicates in O(1) while keeping first-seen order.
  let pool_buf = CodeBuffer(use_constant_pool=true)
  for i in 0..<32 {
    let idx = pool_buf.intern_pool_128(
      i.to_uint64() + 1UL,
      i.to_uint64() + 100UL,
    )
    assert_eq(idx, i)
  }
  for i in 0..<32 {
    let idx = pool_buf.intern_pool_128(
      i.to_uint64() + 1UL,
      i.to_uint64() + 100UL,
    )
    assert_eq(idx, i)
  }
  assert_eq(pool_buf.pool_128.length(), 32)

  // A zero-parameter intervening block with many live-through edge spill/reload moves
  // must exceed the 120-byte short-branch threshold and safely emit rel32.
  let builder : @vcode.Builder[X64Inst] = @vcode.Builder::new_with_protocol(
    "edge_edit_bound",
    Platform,
    [],
    [],
  )
  let entry = builder.entry_block()
  let middle = builder.create_block([])
  let exit = builder.create_block([])
  let arg_reg = @vcode.PhysicalReg(7, Int)
  let (in_inst, incoming) = try! builder.append_body(
    entry,
    LoadConstant(W32, 1UL),
    [],
    [@vcode.Output::any(I32)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let vals : Array[@vcode.Value] = []
  let val_insts : Array[@vcode.Instruction] = []
  for i in 0..<24 {
    let (ci, cv) = try! builder.append_body(
      entry,
      LoadConstant(W64, (i + 1).to_uint64()),
      [],
      [@vcode.Output::any(I64)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    val_insts.push(ci)
    vals.push(cv[0])
  }
  let br_inst = try! builder.set_terminator(
    entry,
    BranchNonZero32,
    [@vcode.Input::any(incoming[0])],
    [Edge(exit, []), Edge(middle, [])],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  // Put one small instruction in `middle` so branch threading does not bypass `middle`.
  let (mid_inst, mid_vals) = try! builder.append_body(
    middle,
    LoadConstant(W64, 99UL),
    [],
    [@vcode.Output::any(I64)],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let _ = try! builder.set_terminator(
    middle,
    Jump,
    [],
    [Edge(exit, [])],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let _ = try! builder.set_terminator(
    exit,
    Return,
    [],
    [],
    [],
    @vcode.InstructionMetadata::empty(),
  )
  let function = builder.finish()
  let allocation = @vcode.Allocation::for_function(function)
  allocation.assign_value(incoming[0], Register(arg_reg)) |> ignore
  allocation.assign_operand(in_inst, 0, arg_reg) |> ignore
  allocation.assign_operand(br_inst, 0, arg_reg) |> ignore
  allocation.assign_value(mid_vals[0], Register(PhysicalReg(0, Int))) |> ignore
  allocation.assign_operand(mid_inst, 0, PhysicalReg(0, Int)) |> ignore
  for i in 0..<24 {
    let slot_a = allocation.create_stack_slot(I64, 8, 8)
    let slot_b = allocation.create_stack_slot(I64, 8, 8)
    allocation.assign_value(vals[i], Stack(slot_a)) |> ignore
    allocation.assign_operand(val_insts[i], 0, PhysicalReg(1, Int)) |> ignore
    allocation.add_edit(
      @vcode.Edit::spill(
        function.after(val_insts[i]).unwrap(),
        vals[i],
        PhysicalReg(1, Int),
        slot_a,
      ),
    )
    |> ignore
    allocation.add_edit(
      @vcode.Edit::edge_move(middle, 0, vals[i], Stack(slot_a), Stack(slot_b)),
    )
    |> ignore
  }
  let (_, prefix, _) = compute_layout_byte_bounds(
    function,
    allocation,
    function.emission_layout(),
  )
  // `middle`'s 24 edge edits contribute >= 24 * 40 = 960 bytes to the bound.
  inspect(prefix[2] - prefix[1] >= 960L, content="true")
  let frame = plan_frame(function, allocation)
  let object = emit_verified(function, allocation, frame)
  inspect(object.code().length() > 140, content="true")
}

///|
test "x64 switch emission uses direct je below 12 cases and fall-through jump tables from 12 cases" {
  fn emit_switch_fixture(count : Int32, with_phi_edits : Bool) -> Bytes raise {
    let params : Array[@native.ValueType] = if with_phi_edits {
      [I32, I32, I32]
    } else {
      [I32]
    }
    let builder : @vcode.Builder[X64Inst] = @vcode.Builder::new_with_protocol(
      "switch_fixture",
      Platform,
      params,
      [I32],
    )
    let entry = builder.entry_block()
    let idx_reg = @vcode.PhysicalReg(7, Int)
    let (_, p_idx) = builder.append_body(
      entry,
      IncomingReg(I32, idx_reg),
      [@vcode.Input::fixed(builder.parameter(0), idx_reg)],
      [@vcode.Output::any_location(I32).with_preference(idx_reg)],
      [],
      @vcode.InstructionMetadata::empty(),
    )
    let keys : Array[UInt64] = []
    let edges : Array[@vcode.Edge] = []
    if with_phi_edits {
      let a_reg = @vcode.PhysicalReg(6, Int)
      let b_reg = @vcode.PhysicalReg(2, Int)
      let (_, p_a) = builder.append_body(
        entry,
        IncomingReg(I32, a_reg),
        [@vcode.Input::fixed(builder.parameter(1), a_reg)],
        [@vcode.Output::any_location(I32).with_preference(a_reg)],
        [],
        @vcode.InstructionMetadata::empty(),
      )
      let (_, p_b) = builder.append_body(
        entry,
        IncomingReg(I32, b_reg),
        [@vcode.Input::fixed(builder.parameter(2), b_reg)],
        [@vcode.Output::any_location(I32).with_preference(b_reg)],
        [],
        @vcode.InstructionMetadata::empty(),
      )
      let join = builder.create_block([I32])
      for i in 0..<count {
        keys.push(i.to_uint64())
        edges.push(Edge(join, [if i % 2 == 0 { p_a[0] } else { p_b[0] }]))
      }
      edges.push(Edge(join, [p_b[0]]))
      builder.set_terminator(
        entry,
        Switch(W32, keys),
        [@vcode.Input::any(p_idx[0])],
        edges,
        [],
        @vcode.InstructionMetadata::empty(),
      )
      |> ignore
      builder.append_body(
        join,
        OutgoingReg(I32, PhysicalReg(0, Int)),
        [@vcode.Input::any(builder.block_parameter(join, 0))],
        [],
        [],
        @vcode.InstructionMetadata::empty(),
      )
      |> ignore
      builder.set_terminator(
        join,
        Return,
        [],
        [],
        [],
        @vcode.InstructionMetadata::empty(),
      )
      |> ignore
    } else {
      let targets : Array[@vcode.Block] = []
      for i in 0..<=count {
        let blk = builder.create_block([])
        let (_, v) = builder.append_body(
          blk,
          LoadConstant(W32, (i + 1).to_uint64()),
          [],
          [@vcode.Output::any(I32)],
          [],
          @vcode.InstructionMetadata::empty(),
        )
        builder.append_body(
          blk,
          OutgoingReg(I32, PhysicalReg(0, Int)),
          [@vcode.Input::any(v[0])],
          [],
          [],
          @vcode.InstructionMetadata::empty(),
        )
        |> ignore
        builder.set_terminator(
          blk,
          Return,
          [],
          [],
          [],
          @vcode.InstructionMetadata::empty(),
        )
        |> ignore
        targets.push(blk)
      }
      for i in 0..<count {
        keys.push(i.to_uint64())
        edges.push(Edge(targets[i], []))
      }
      edges.push(Edge(targets[count], []))
      builder.set_terminator(
        entry,
        Switch(W32, keys),
        [@vcode.Input::any(p_idx[0])],
        edges,
        [],
        @vcode.InstructionMetadata::empty(),
      )
      |> ignore
    }
    let function = builder.finish()
    verify_vcode(function)
    let allocation = allocate(function)
    let frame = plan_frame(function, allocation)
    let object = emit(function, allocation, frame)
    let table = object.disassemble().filter(row => row.1.has_prefix(".long "))
    assert_eq(table.length(), if count < 12 { 0 } else { count })
    Bytes::from_array(object.code())
  }

  let small = emit_switch_fixture(11, false)
  // Each case body starts with MOV EAX, case + 1. Resolve JE rel32 from
  // the end of the instruction to distinguish direct edges from JMP stubs.
  let mut case_index = 0
  for pos in 0..<small.length() {
    if small[pos:] is [0x0F, 0x84, i32le(displacement), ..] {
      let target = pos + 6 + displacement
      guard small.get_view(start=target) is Some([0xB8, i32le(value), ..]) else {
        fail("case \{case_index}: JE does not land on its case body")
      }
      assert_eq(value, case_index + 1)
      case_index += 1
    }
  }
  assert_eq(case_index, 11)

  let dense_hex = @hex.encode(emit_switch_fixture(12, false))
  // From 12 cases: fall-through `jae` (`0f83`), `lea r11, [rip + disp32]` (`4c8d1d`), and `jmp r11` (`41ffe3`), without hot-path `jb` (`0f82`).
  assert_true(dense_hex.contains("0f83"))
  assert_true(dense_hex.contains("4c8d1d"))
  assert_true(dense_hex.contains("41ffe3"))
  assert_false(dense_hex.contains("0f82"))

  let dense_edits_hex = @hex.encode(emit_switch_fixture(12, true))
  assert_true(dense_edits_hex.contains("0f83"))
  assert_true(dense_edits_hex.contains("4c8d1d"))
  assert_true(dense_edits_hex.contains("41ffe3"))
}

///|
test "x64 loop back-edge swaps use R11 without saving R15" {
  let abi = InternalAbi::new(7, 12, [0, 1, 2], [], [0], [])
  let params : Array[@native.ValueType] = [Ptr64, I64, I64, I32]
  let meta : @native.SourceLocation? = None
  let session = DirectLoweringSession::new(
    "loop_swap",
    Internal,
    params,
    [I64],
    LoweringContext(abi),
  )
  let builder = @lowering.DirectBuilder::new(params, session.sink())
  let args = builder.parameters()
  let header = builder.create_block([I64, I64, I32])
  let exit = builder.create_block([I64])
  builder.jump(header, [args[1], args[2], args[3]])
  builder.switch_to_block(header)
  let header_params = builder.block_parameters(header)
  let a = header_params[0]
  let b = header_params[1]
  let n = header_params[2]
  let next_n = builder.emit_value(IntBinaryImmediate(Sub, 1UL), [n], I32, meta)
  builder.branch_int_compare_immediate(
    NotEqual,
    next_n,
    0UL,
    header,
    [b, a, next_n],
    exit,
    [a],
  )
  builder.switch_to_block(exit)
  builder.return_([builder.block_parameters(exit)[0]])
  builder.finish()
  let function = session.finish_selected().constructed.function
  let allocation = allocate(function)
  let frame = plan_frame(function, allocation)
  assert_false(
    frame.saved_registers().any(saved => saved.0 == int_transfer_scratch()),
  )
  let disasm = emit(function, allocation, frame).disassemble()
  assert_true(disasm.any(row => row.1.contains("r11")))
  assert_false(disasm.any(row => row.1.contains("<")))
}

///|
test "x64 PreserveLiveCall saves only live volatile registers and reports transient stack bytes" {
  let abi = InternalAbi::new(7, 12, [0, 1], [0], [0], [0])
  let poll_sym = @native.ExternalSymbol("wasmoon_poll")
  let params : Array[@native.ValueType] = [Ptr64, I64, F64]
  let results : Array[@native.ValueType] = [I64, F64]
  let meta : @native.SourceLocation? = None
  let session = DirectLoweringSession::new(
    "poll_loop",
    Internal,
    params,
    results,
    LoweringContext(abi),
    preserve_live_for=poll_sym,
  )
  let builder = @lowering.DirectBuilder::new(params, session.sink())
  let args = builder.parameters()
  let call = @native.NativeCall(
    External(poll_sym),
    Signature([Ptr64], []),
    Platform,
    @native.CallBehavior::conservative(),
  )
  builder.emit_effect(Call(call), [args[0]], meta)
  let next_i = builder.emit_value(
    IntBinaryImmediate(Add, 1UL),
    [args[1]],
    I64,
    meta,
  )
  let next_f = builder.emit_value(
    FloatBinary(Add),
    [args[2], args[2]],
    F64,
    meta,
  )
  builder.return_([next_i, next_f])
  builder.finish()
  let selected = session.finish_selected()
  assert_true(
    selected.constructed.function.summary().contains("PreserveLiveCall"),
  )
  let (object, total_frame_size) = compile_selected(selected)
  // Static frame has no callee-saved spills (8 bytes for saved RBP), while
  // PreserveLiveCall saves live volatile GPR + XMM registers (>= 32 bytes, 16-byte aligned).
  assert_true(total_frame_size >= 40)
  assert_eq((total_frame_size - 8) % 16, 0)
  let disasm = object.disassemble()
  assert_false(disasm.any(row => row.1.contains("<")))
  assert_true(disasm.any(row => row.1.has_prefix("push ")))
  assert_true(disasm.any(row => row.1.has_prefix("pop ")))
}

///|
test "x64 new immediate stores, float/test branches, and SIMD encodings disassemble cleanly" {
  let abi = InternalAbi::new(7, 12, [0, 1], [0, 1, 2], [0], [0])
  let meta : @native.SourceLocation? = None
  let params : Array[@native.ValueType] = [
    Ptr64,
    I64,
    F64,
    F64,
    V128,
    V128,
    V128,
  ]
  let session = DirectLoweringSession::new(
    "x64_new_ops",
    Internal,
    params,
    [I32, V128],
    LoweringContext(abi),
    features={ ..X64Features::baseline(), avx: true, },
  )
  let builder = @lowering.DirectBuilder::new(params, session.sink())
  let args = builder.parameters()
  builder.emit_effect(
    StoreImmediate(StoreSpec(W32, I32, 16UL, Little, None), 0x12345678UL),
    [args[0]],
    meta,
  )
  builder.emit_effect(
    StoreIndexedImmediate(StoreSpec(W64, I64, 32UL, Little, None), 3, 0UL),
    [args[0], args[1]],
    meta,
  )
  let eq_block = builder.create_block([])
  let ne_block = builder.create_block([])
  let join_block = builder.create_block([I32])
  builder.branch_float_compare(
    Equal,
    args[2],
    args[3],
    eq_block,
    [],
    ne_block,
    [],
  )
  builder.switch_to_block(eq_block)
  let mask_true = builder.create_block([])
  let mask_false = builder.create_block([])
  builder.branch_bit_test_immediate(
    true,
    args[1],
    0x80000000UL,
    mask_true,
    [],
    mask_false,
    [],
  )
  builder.switch_to_block(mask_true)
  let c1 = builder.emit_value(I32Const(1U), [], I32, meta)
  builder.jump(join_block, [c1])
  builder.switch_to_block(mask_false)
  let c2 = builder.emit_value(I32Const(2U), [], I32, meta)
  builder.jump(join_block, [c2])
  builder.switch_to_block(ne_block)
  let c3 = builder.emit_value(I32Const(3U), [], I32, meta)
  builder.jump(join_block, [c3])
  builder.switch_to_block(join_block)
  let flag = builder.block_parameters(join_block)[0]
  let sh1 = builder.emit_value(
    Vector(IntShiftImmediate(I32x4, Right(Signed), 5)),
    [args[4]],
    V128,
    meta,
  )
  let sh2 = builder.emit_value(
    Vector(IntShiftImmediate(I8x16, Right(Signed), 3)),
    [sh1],
    V128,
    meta,
  )
  let eq64 = builder.emit_value(
    Vector(IntCompare(I64x2, Equal)),
    [sh2, args[5]],
    V128,
    meta,
  )
  let aligned = builder.emit_value(
    Vector(Shuffle([4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19])),
    [eq64, args[5]],
    V128,
    meta,
  )
  let blended = builder.emit_value(
    Vector(Relaxed(LaneSelect(I16x8))),
    [aligned, args[5], args[6]],
    V128,
    meta,
  )
  let q15 = builder.emit_value(
    Vector(Relaxed(Q15MultiplyRoundedSigned)),
    [blended, args[5]],
    V128,
    meta,
  )
  let bm = builder.emit_value(
    Vector(Predicate(BitMask(I16x8))),
    [q15],
    I32,
    meta,
  )
  let any = builder.emit_value(Vector(Predicate(AnyTrue)), [q15], I32, meta)
  let all = builder.emit_value(
    Vector(Predicate(AllTrue(I64x2))),
    [q15],
    I32,
    meta,
  )
  let sum1 = builder.emit_value(IntBinary(Add), [flag, bm], I32, meta)
  let sum2 = builder.emit_value(IntBinary(Add), [sum1, any], I32, meta)
  let sum3 = builder.emit_value(IntBinary(Add), [sum2, all], I32, meta)
  builder.return_([sum3, q15])
  builder.finish()
  let selected = session.finish_selected()
  let (object, _) = compile_selected(selected, features={
    ..X64Features::baseline(),
    avx: true,
  })
  let disasm = object.disassemble()
  assert_false(disasm.any(row => row.1.contains("<")))
  assert_true(disasm.any(row => row.1.has_prefix("test ")))
  assert_true(disasm.any(row => row.1.has_prefix("vpsrad ")))
  assert_true(disasm.any(row => row.1.has_prefix("vpcmpeqq ")))
  assert_true(disasm.any(row => row.1.has_prefix("vpalignr ")))
  assert_true(disasm.any(row => row.1.has_prefix("vpblendvb ")))
  assert_true(disasm.any(row => row.1.has_prefix("vpmulhrsw ")))
  assert_true(disasm.any(row => row.1.has_prefix("ptest ")))
}
