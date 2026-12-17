///|
fn context_global_fixture(
  name : String,
  stability : @milkir.GlobalValueStability,
  memidx : Int32,
) -> (@milkir.FunctionBuilder, @milkir.Value, @milkir.GlobalValue) {
  let builder = @milkir.FunctionBuilder(name)
  let context = builder.add_param(Ptr)
  let field : @milkir.ContextField = ContextField("test", 0, [memidx], I64)
  let global = builder
    .get_function()
    .declare_global_value(
      @milkir.GlobalValueData::context_field(field, stability, Heap(memidx)),
    )
  (builder, context, global)
}

///|
test "GVN reuses a mutable context global across heap stores" {
  let (builder, context, global) = context_global_fixture(
    "mutable_global_heap_store",
    Mutable,
    0,
  )
  builder.add_result(I64)
  let first = builder.global_value(global, context)
  let dynamic_offset = builder.add_param(I64)
  let address = builder.iadd(first, dynamic_offset)
  let zero = builder.iconst_i32(0)
  let no_offset = builder.iconst_i64(0L)
  builder.store_ptr(I32, address, zero, no_offset)
  let second = builder.global_value(global, context)
  builder.return_([second])
  let function = builder.get_function()
  run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  |> ignore
  debug_inspect(
    test_block_instructions(function, function.blocks[0]).map(inst => {
      inst.opcode
    }),
    content=(
      #|[
      #|  GlobalValue({ id: 0 }),
      #|  Scalar(IntBinary(Add)),
      #|  Scalar(IntConst(0)),
      #|  Scalar(IntConst(0)),
      #|  Memory(Store(I32)),
      #|  Scalar(Copy),
      #|]
    ),
  )
  function.verify()
}

///|
test "GVN reloads a mutable context global after an unknown store" {
  let (builder, context, global) = context_global_fixture(
    "mutable_global_unknown_store",
    Mutable,
    0,
  )
  let unknown_address = builder.add_param(Ptr)
  builder.add_result(I64)
  builder.global_value(global, context) |> ignore
  let zero = builder.iconst_i32(0)
  let no_offset = builder.iconst_i64(0L)
  builder.store_ptr(I32, unknown_address, zero, no_offset)
  let second = builder.global_value(global, context)
  builder.return_([second])
  let function = builder.get_function()
  run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  |> ignore
  debug_inspect(
    test_block_instructions(function, function.blocks[0]).map(inst => {
      inst.opcode
    }),
    content=(
      #|[
      #|  GlobalValue({ id: 0 }),
      #|  Scalar(IntConst(0)),
      #|  Scalar(IntConst(0)),
      #|  Memory(Store(I32)),
      #|  GlobalValue({ id: 0 }),
      #|]
    ),
  )
  function.verify()
}

///|
test "GVN reuses a stable context global" {
  let (builder, context, global) = context_global_fixture(
    "stable_global_reuse",
    Stable,
    0,
  )
  builder.add_result(I64)
  builder.global_value(global, context) |> ignore
  builder.global_value(global, context) |> ignore
  builder.global_value(global, context) |> ignore
  let last = builder.global_value(global, context)
  builder.return_([last])
  let function = builder.get_function()
  run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  |> ignore
  debug_inspect(
    test_block_instructions(function, function.blocks[0]).map(inst => {
      inst.opcode
    }),
    content="[GlobalValue({ id: 0 }), Scalar(Copy), Scalar(Copy), Scalar(Copy)]",
  )
  function.verify()
}

///|
test "GVN reuses a stable context global after the memory budget" {
  let (builder, context, global) = context_global_fixture(
    "stable_global_after_memory_budget",
    Stable,
    0,
  )
  builder.add_result(I64)
  for i in 0..<300 {
    builder.iconst_i32(i) |> ignore
  }
  builder.global_value(global, context) |> ignore
  builder.global_value(global, context) |> ignore
  builder.global_value(global, context) |> ignore
  for i in 0..<17 {
    builder.iconst_i32(i) |> ignore
  }
  builder.global_value(global, context) |> ignore
  let last = builder.global_value(global, context)
  builder.return_([last])
  let function = builder.get_function()
  let stats = run_acyclic_optimization_with_budget_and_analysis(
    function,
    300,
    FunctionAnalysis::build(function),
  )
  inspect(stats.work_done, content="300")
  inspect(stats.budget_exhausted, content="true")
  debug_inspect(
    [300, 301, 302, 320, 321].map(index => {
      function.block_instruction_at(function.blocks[0], index).unwrap().opcode
    }),
    content=(
      #|[
      #|  GlobalValue({ id: 0 }),
      #|  Scalar(Copy),
      #|  GlobalValue({ id: 0 }),
      #|  GlobalValue({ id: 0 }),
      #|  Scalar(Copy),
      #|]
    ),
  )
  function.verify()
}

///|
test "GVN reuses stable heap pointers beyond the memory budget" {
  fn count_loads(
    stability : @milkir.GlobalValueStability,
    region : @milkir.AliasRegion,
  ) -> Int32 raise {
    let builder = @milkir.FunctionBuilder("heap_pointer_reuse")
    let context = builder.add_param(Ptr)
    builder.add_result(Ptr)
    let function = builder.get_function()
    let global = function.declare_global_value(
      @milkir.GlobalValueData::context_field(
        ContextField("test", 0, [], Ptr),
        stability,
        region,
      ),
    )
    let effect = function.declare_external_symbol("effect")
    for _ in 0..<3 {
      builder.global_value(global, context) |> ignore
      builder.call_symbol(effect, None, []) |> ignore
    }
    builder.return_([builder.global_value(global, context)])
    let stats = run_acyclic_optimization_with_budget_and_analysis(
      function,
      0,
      FunctionAnalysis::build(function),
    )
    inspect(stats.budget_exhausted, content="true")
    function.verify()
    test_block_instructions(function, function.blocks[0])
    .filter(inst => inst.opcode is GlobalValue(_))
    .length()
  }
  inspect(count_loads(Stable, Heap(0)), content="1")
  inspect(count_loads(Mutable, Heap(0)), content="4")
  inspect(count_loads(Stable, Context), content="2")
}

///|
test "GVN invalidates mutable context globals after the memory budget" {
  let (builder, context, global) = context_global_fixture(
    "mutable_global_after_memory_budget",
    Mutable,
    0,
  )
  let unknown_address = builder.add_param(Ptr)
  builder.add_result(I64)
  let zero = builder.iconst_i32(0)
  let no_offset = builder.iconst_i64(0L)
  for i in 0..<300 {
    builder.iconst_i32(i) |> ignore
  }
  builder.global_value(global, context) |> ignore
  let symbol = builder.get_function().declare_external_symbol("effect")
  builder.call_symbol(symbol, None, []) |> ignore
  builder.global_value(global, context) |> ignore
  builder.store_ptr(I32, unknown_address, zero, no_offset)
  builder.global_value(global, context) |> ignore
  let last = builder.global_value(global, context)
  builder.return_([last])
  let function = builder.get_function()
  let stats = run_acyclic_optimization_with_budget_and_analysis(
    function,
    300,
    FunctionAnalysis::build(function),
  )
  inspect(stats.work_done, content="300")
  inspect(stats.budget_exhausted, content="true")
  debug_inspect(
    test_block_instructions(function, function.blocks[0])[302:].map(inst => {
      inst.opcode
    }),
    content=(
      #|[
      #|  GlobalValue({ id: 0 }),
      #|  Call(Direct({ name: "effect" }, { params: [], results: [] })),
      #|  GlobalValue({ id: 0 }),
      #|  Memory(Store(I32)),
      #|  GlobalValue({ id: 0 }),
      #|  Scalar(Copy),
      #|]
    ),
  )
  function.verify()
}

///|
test "GVN reloads mutable context globals after calls" {
  let (builder, context, global) = context_global_fixture(
    "mutable_global_call",
    Mutable,
    0,
  )
  builder.add_result(I64)
  builder.global_value(global, context) |> ignore
  let symbol = builder.get_function().declare_external_symbol("effect")
  builder.call_symbol(symbol, None, []) |> ignore
  let second = builder.global_value(global, context)
  builder.return_([second])
  let function = builder.get_function()
  run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  |> ignore
  debug_inspect(
    test_block_instructions(function, function.blocks[0]).map(inst => {
      inst.opcode
    }),
    content=(
      #|[
      #|  GlobalValue({ id: 0 }),
      #|  Call(Direct({ name: "effect" }, { params: [], results: [] })),
      #|  GlobalValue({ id: 0 }),
      #|]
    ),
  )
  function.verify()
}

///|
test "GVN restores the parent binding and reuse count between siblings" {
  let (b, context, global) = context_global_fixture("sibling_reuse", Stable, 0)
  let cond = b.add_param(I32)
  b.add_result(I64)
  let parent = b.global_value(global, context)
  let left = b.create_block()
  let right = b.create_block()
  b.brnz(cond, left, right)
  for block in [left, right] {
    b.switch_to_block(block)
    let first = b.global_value(global, context)
    let second = b.global_value(global, context)
    b.return_([b.iadd(first, second)])
  }
  let func = b.finalize()
  run_acyclic_optimization_with_budget_and_analysis(
    func,
    0,
    FunctionAnalysis::build(func),
  )
  |> ignore
  for block in [left, right] {
    let first = func.block_instruction_at(block, 0).unwrap()
    inspect(
      first.opcode is Scalar(Copy) && first.operands == [parent],
      content="true",
    )
    inspect(
      func.block_instruction_at(block, 1).unwrap().opcode is GlobalValue(_),
      content="true",
    )
  }
  func.verify()
}

///|
test "GVN probes one scoped value candidate after each invalidation" {
  let (builder, context, global) = context_global_fixture(
    "scoped_global_probe_bound",
    Mutable,
    0,
  )
  builder.add_result(I64)
  let symbol = builder.get_function().declare_external_symbol("effect")
  let mut last = builder.global_value(global, context)
  for _ in 0..<64 {
    builder.call_symbol(symbol, None, []) |> ignore
    last = builder.global_value(global, context)
  }
  builder.return_([last])
  let function = builder.get_function()
  let stats = run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  inspect(stats.value_lookup_probes, content="64")
  inspect(function.verify(), content="()")
}

///|
test "GVN does not merge distinct context globals" {
  let builder = @milkir.FunctionBuilder("distinct_globals")
  let context = builder.add_param(Ptr)
  builder.add_result(I64)
  let memory0 = builder
    .get_function()
    .declare_global_value(
      @milkir.GlobalValueData::context_field(
        ContextField("test", 0, [0], I64),
        Stable,
        Heap(0),
      ),
    )
  let memory1 = builder
    .get_function()
    .declare_global_value(
      @milkir.GlobalValueData::context_field(
        ContextField("test", 0, [1], I64),
        Stable,
        Heap(1),
      ),
    )
  builder.global_value(memory0, context) |> ignore
  let second = builder.global_value(memory1, context)
  builder.return_([second])
  let function = builder.get_function()
  run_acyclic_optimization_with_budget_and_analysis(
    function,
    instruction_count(function),
    FunctionAnalysis::build(function),
  )
  |> ignore
  debug_inspect(
    test_block_instructions(function, function.blocks[0]).map(inst => {
      inst.opcode
    }),
    content=(
      #|[GlobalValue({ id: 0 }), GlobalValue({ id: 1 })]
    ),
  )
  function.verify()
}

///|
test "O2 hoists stable context globals from a two-block memory loop" {
  let builder = @milkir.FunctionBuilder("two_block_stable_global_hoist")
  let context = builder.add_param(Ptr)
  let bound = builder.add_param(I32)
  let global = builder
    .get_function()
    .declare_global_value(
      @milkir.GlobalValueData::context_field(
        ContextField("memory0_base", 8, [0], Ptr),
        Stable,
        Heap(0),
      ),
    )
  let entry = builder.current_block()
  let header = builder.create_block()
  let body = builder.create_block()
  let exit = builder.create_block()
  let index = builder.add_block_param(header, I32)
  let zero = builder.iconst_i32(0)
  builder.jump(header, [zero])

  builder.switch_to_block(header)
  let cond = builder.icmp(Ult, index, bound)
  builder.brnz(cond, body, exit)

  builder.switch_to_block(body)
  let mem_ptr = builder.global_value(global, context)
  let mem_base = builder.bitcast(I64, mem_ptr)
  let offset = builder.uextend(I64, index)
  let addr = builder.iadd(mem_base, offset)
  builder.store_ptr(I32, addr, index, builder.iconst_i64(0L))
  let next = builder.iadd(index, builder.iconst_i32(4))
  builder.jump(header, [next])

  builder.switch_to_block(exit)
  builder.return_([])

  let function = builder.finalize()
  optimize(function) |> ignore
  inspect(
    test_block_instructions(function, entry).any(inst => {
      inst.opcode is GlobalValue(_)
    }),
    content="true",
  )
  inspect(
    test_block_instructions(function, body).any(inst => {
      inst.opcode is GlobalValue(_)
    }),
    content="false",
  )
  function.verify()
}

///|
test "O3 LICM hoists mutable context globals across heap stores but not calls" {
  fn body_has_global_after_o3(with_call : Bool) -> Bool raise {
    let (builder, context, global) = context_global_fixture(
      "licm_mutable_global",
      Mutable,
      0,
    )
    let bound = builder.add_param(I32)
    let header = builder.create_block()
    let body = builder.create_block()
    let exit = builder.create_block()
    let index = builder.add_block_param(header, I32)
    builder.jump(header, [builder.iconst_i32(0)])

    builder.switch_to_block(header)
    let cond = builder.icmp(Ult, index, bound)
    builder.brnz(cond, body, exit)

    builder.switch_to_block(body)
    let base = builder.global_value(global, context)
    let addr = builder.iadd(base, builder.uextend(I64, index))
    builder.store_ptr(I32, addr, index, builder.iconst_i64(0L))
    if with_call {
      let effect = builder.get_function().declare_external_symbol("effect")
      builder.call_symbol(effect, None, []) |> ignore
    }
    let next = builder.iadd(index, builder.iconst_i32(4))
    builder.jump(header, [next])

    builder.switch_to_block(exit)
    builder.return_([])

    let function = builder.finalize()
    optimize_with_level(function, O3) |> ignore
    function.verify()
    test_block_instructions(function, body).any(inst => {
      inst.opcode is GlobalValue(_)
    })
  }
  inspect(body_has_global_after_o3(false), content="false")
  inspect(body_has_global_after_o3(true), content="true")
}

///|
test "GVN deduplicates pure expressions with equal integer constant operands" {
  let builder = @milkir.FunctionBuilder("gvn_const_operand_norm")
  let x = builder.add_param(I32)
  builder.add_result(I32)
  let c1 = builder.iconst_i32(2)
  let s1 = builder.ishl(x, c1)
  let c2 = builder.iconst_i32(2)
  let s2 = builder.ishl(x, c2)
  let c3 = builder.iconst_i32(3)
  let s3 = builder.ishl(x, c3)
  let sum = builder.iadd(builder.iadd(s1, s2), s3)
  builder.return_([sum])
  let function = builder.finalize()
  optimize(function) |> ignore
  let shift_count = test_block_instructions(function, function.blocks[0])
    .filter(inst => inst.opcode is Scalar(IntBinary(ShiftLeft)))
    .length()
  inspect(shift_count, content="2")
  function.verify()
}
