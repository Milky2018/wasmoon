///|
fn local_struct_context() -> @wasm_milkir.WasmValidationContext {
  @wasm_milkir.WasmValidationContext::new({
    function_contract: fn(_) { None },
    defined_type_contract: fn(index) {
      match index {
        0 =>
          Some(
            Struct([{ storage: Value(I32), mutable_: true, defaultable: true, }]),
          )
        1 =>
          Some(
            Struct([{ storage: Value(I64), mutable_: true, defaultable: true, }]),
          )
        2 =>
          Some(
            Struct([{ storage: Value(Ref), mutable_: true, defaultable: true, }]),
          )
        3 =>
          Some(
            Struct([
              { storage: Value(F64), mutable_: true, defaultable: true, },
              { storage: Value(I32), mutable_: true, defaultable: true, },
            ]),
          )
        _ => None
      }
    },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
}

///|
fn remaining_struct_accesses(function : @milkir.Function) -> Int32 {
  let mut count = 0
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      match
        @wasm_milkir.decode_opcode(
          function.instruction_by_id(id).unwrap().opcode,
        ) {
        Some(StructGet(_, _) | StructSet(_, _)) => count += 1
        _ => ()
      }
    }
  }
  count
}

///|
test "loop field forwarding retains observable stores and aliased writes" {
  for aliasing in [false, true] {
    let b = @milkir.FunctionBuilder("loop_field")
    b.add_param(I64) |> ignore
    let object = b.add_param(Ref)
    let other = b.add_param(Ref)
    b.add_result(I32)
    let header = b.create_block()
    let body = b.create_block()
    let exit = b.create_block()
    b.jump(header, [])
    b.switch_to_block(header)
    let current = @wasm_milkir.struct_get(b, 0, 0, object, I32)
    b.brnz(current, body, exit)
    b.switch_to_block(body)
    let next = b.isub(current, b.iconst_i32(1))
    @wasm_milkir.struct_set(b, 0, 0, object, next)
    if aliasing {
      @wasm_milkir.struct_set(b, 0, 0, other, b.iconst_i32(0))
    }
    b.jump(header, [])
    b.switch_to_block(exit)
    b.return_([current])
    let function = b.get_function()
    @optimize.optimize_with_level(function, local_struct_context(), O2)
    |> ignore
    let mut read_in_loop = false
    for loop_ in @milkir.CFG::build(function).find_loops() {
      for block in function.blocks {
        if loop_.contains(block.id) {
          for id in function.block_instruction_ids(block) {
            if @wasm_milkir.decode_opcode(
                function.instruction_by_id(id).unwrap().opcode,
              )
              is Some(StructGet(_, _)) {
              read_in_loop = true
            }
          }
        }
      }
    }
    assert_eq(read_in_loop, aliasing)
    assert_eq(remaining_struct_accesses(function), if aliasing { 3 } else { 2 })
    @wasm_milkir.verify_function_with_context(function, local_struct_context())
  }
}

///|
test "private fields merge with existing block arguments and integer widths" {
  let b = @milkir.FunctionBuilder("private_branch")
  let condition = b.add_param(I32)
  b.add_result(I64)
  let object = @wasm_milkir.struct_new(b, 1, [b.iconst_i64(7L)])
  let left = b.create_block()
  let right = b.create_block()
  let join = b.create_block()
  let extra = b.add_block_param(join, I64)
  b.branch(condition, left, [], right, [])
  b.switch_to_block(left)
  @wasm_milkir.struct_set(b, 1, 0, object, b.iconst_i64(42L))
  b.jump(join, [b.iconst_i64(1L)])
  b.switch_to_block(right)
  b.jump(join, [b.iconst_i64(2L)])
  b.switch_to_block(join)
  b.return_([b.iadd(extra, @wasm_milkir.struct_get(b, 1, 0, object, I64))])
  let function = b.get_function()
  @optimize.optimize_with_level(function, local_struct_context(), O2) |> ignore
  assert_eq(remaining_struct_accesses(function), 0)
  @wasm_milkir.verify_function_with_context(function, local_struct_context())
}

///|
test "escaping fields remain observable through calls and returns" {
  for escape in ["call", "return"] {
    let b = @milkir.FunctionBuilder("escaped_\{escape}")
    let object = @wasm_milkir.struct_new(b, 0, [b.iconst_i32(7)])
    @wasm_milkir.struct_set(b, 0, 0, object, b.iconst_i32(42))
    @wasm_milkir.struct_get(b, 0, 0, object, I32) |> ignore
    if escape == "call" {
      let symbol = b.get_function().declare_external_symbol("observe_box")
      b.call_symbol(symbol, None, [object]) |> ignore
      b.return_([])
    } else {
      b.add_result(Ref)
      b.return_([object])
    }
    let function = b.get_function()
    @optimize.optimize_with_level(function, local_struct_context(), O2)
    |> ignore
    assert_true(remaining_struct_accesses(function) > 0)
  }
}

///|
test "private scalar promotion respects O0 and O1" {
  for level in [@generic.OptLevel::O0, O1] {
    let b = @milkir.FunctionBuilder("private_unoptimized")
    let object = @wasm_milkir.struct_new(b, 0, [b.iconst_i32(7)])
    b.add_result(I32)
    b.return_([@wasm_milkir.struct_get(b, 0, 0, object, I32)])
    let function = b.get_function()
    @optimize.optimize_with_level(function, local_struct_context(), level)
    |> ignore
    assert_eq(remaining_struct_accesses(function), 1)
  }
}

///|
test "loop allocations keep their separate dynamic field state" {
  let b = @milkir.FunctionBuilder("loop_box")
  let condition = b.add_param(I32)
  let loop_ = b.create_block()
  let exit = b.create_block()
  b.jump(loop_, [])
  b.switch_to_block(loop_)
  let object = @wasm_milkir.struct_new(b, 0, [b.iconst_i32(7)])
  let value = @wasm_milkir.struct_get(b, 0, 0, object, I32)
  b.branch(condition, loop_, [], exit, [])
  b.switch_to_block(exit)
  b.add_result(I32)
  b.return_([value])
  let function = b.get_function()
  @optimize.optimize_with_level(function, local_struct_context(), O2) |> ignore
  assert_eq(remaining_struct_accesses(function), 0)
  assert_true(function.print().contains("struct_new"))
  @wasm_milkir.verify_function_with_context(function, local_struct_context())
}

///|
test "private integer struct fields become loop-carried SSA without removing allocation" {
  let b = @milkir.FunctionBuilder("private_counter")
  let limit = b.add_param(I32)
  b.add_result(I32)
  let object = @wasm_milkir.struct_new(b, 0, [b.iconst_i32(0)])
  let loop_ = b.create_block()
  let exit = b.create_block()
  b.jump(loop_, [])
  b.switch_to_block(loop_)
  let old = @wasm_milkir.struct_get(b, 0, 0, object, I32)
  let next = b.iadd(old, b.iconst_i32(1))
  @wasm_milkir.struct_set(b, 0, 0, object, next)
  b.branch(b.icmp_slt(next, limit), loop_, [], exit, [])
  b.switch_to_block(exit)
  b.return_([@wasm_milkir.struct_get(b, 0, 0, object, I32)])
  let function = b.get_function()
  @optimize.optimize_with_level(function, local_struct_context(), O2) |> ignore
  let mut accesses = 0
  let mut allocations = 0
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      match
        @wasm_milkir.decode_opcode(
          function.instruction_by_id(id).unwrap().opcode,
        ) {
        Some(StructGet(_, _) | StructSet(_, _)) => accesses += 1
        Some(StructNew(_)) => allocations += 1
        _ => ()
      }
    }
  }
  assert_eq(accesses, 0)
  assert_eq(allocations, 1)
  @wasm_milkir.verify_function_with_context(function, local_struct_context())
}

///|
test "conditional loop boxes promote with initialization at each allocation" {
  let b = @milkir.FunctionBuilder("conditional_private_box")
  let limit = b.add_param(I32)
  b.add_result(I32)
  let header = b.create_block()
  let i = b.add_block_param(header, I32)
  let sum = b.add_block_param(header, I32)
  let choose = b.create_block()
  let allocate = b.create_block()
  let skip = b.create_block()
  let join = b.create_block()
  let value = b.add_block_param(join, I32)
  let exit = b.create_block()
  let result = b.add_block_param(exit, I32)
  b.jump(header, [b.iconst_i32(0), b.iconst_i32(0)])
  b.switch_to_block(header)
  b.branch(b.icmp_slt(i, limit), choose, [], exit, [sum])
  b.switch_to_block(choose)
  b.branch(
    b.icmp_eq(b.band(i, b.iconst_i32(1)), b.iconst_i32(0)),
    allocate,
    [],
    skip,
    [],
  )
  b.switch_to_block(allocate)
  let box = @wasm_milkir.struct_new(b, 0, [i])
  @wasm_milkir.struct_set(
    b,
    0,
    0,
    box,
    b.iadd(@wasm_milkir.struct_get(b, 0, 0, box, I32), b.iconst_i32(3)),
  )
  b.jump(join, [@wasm_milkir.struct_get(b, 0, 0, box, I32)])
  b.switch_to_block(skip)
  b.jump(join, [i])
  b.switch_to_block(join)
  b.jump(header, [b.iadd(i, b.iconst_i32(1)), b.iadd(sum, value)])
  b.switch_to_block(exit)
  b.return_([result])
  let function = b.get_function()
  @optimize.optimize_with_level(function, local_struct_context(), O2) |> ignore
  assert_eq(remaining_struct_accesses(function), 0)
  assert_true(function.print().contains("struct_new"))
  @wasm_milkir.verify_function_with_context(function, local_struct_context())
}

///|
test "private reference fields remain SSA roots across calls and loop backedges" {
  let b = @milkir.FunctionBuilder("private_reference")
  let limit = b.add_param(I32)
  let first = b.add_param(Ref)
  let second = b.add_param(Ref)
  b.add_result(Ref)
  let object = @wasm_milkir.struct_new(b, 2, [first])
  let header = b.create_block()
  let index = b.add_block_param(header, I32)
  let body = b.create_block()
  let exit = b.create_block()
  b.jump(header, [b.iconst_i32(0)])
  b.switch_to_block(header)
  let read = @wasm_milkir.struct_get(b, 2, 0, object, Ref)
  let callee = b
    .get_function()
    .declare_external_symbol("collect_without_box_alias")
  b.call_symbol(callee, None, [read]) |> ignore
  b.branch(b.icmp_slt(index, limit), body, [], exit, [])
  b.switch_to_block(body)
  @wasm_milkir.struct_set(b, 2, 0, object, second)
  b.jump(header, [b.iadd(index, b.iconst_i32(1))])
  b.switch_to_block(exit)
  b.return_([read])
  let function = b.finalize()
  let context = local_struct_context()
  @optimize.optimize_with_level(function, context, O2) |> ignore
  assert_eq(remaining_struct_accesses(function), 0)
  assert_true(function.print().contains("struct_new"))
  assert_true(
    function.blocks.any(block => {
      block.params.any(parameter => parameter.1 == Ref)
    }),
  )
  @wasm_milkir.verify_function_with_context(function, context)
}

///|
test "private fields cross ordinary edges after an unrelated switch" {
  for live_across in [false, true] {
    let b = @milkir.FunctionBuilder("switch_box")
    let n = b.add_param(I32)
    b.add_result(I32)
    let before = if live_across {
      Some(@wasm_milkir.struct_new(b, 0, [n]))
    } else {
      None
    }
    let case_ = b.create_block()
    let after = b.create_block()
    let loop_ = b.create_block()
    let done_ = b.create_block()
    b.br_table(n, [case_, after], after)
    b.switch_to_block(case_)
    b.jump(after, [])
    b.switch_to_block(after)
    let object = match before {
      Some(v) => v
      None => @wasm_milkir.struct_new(b, 0, [n])
    }
    b.jump(loop_, [])
    b.switch_to_block(loop_)
    let current = @wasm_milkir.struct_get(b, 0, 0, object, I32)
    @wasm_milkir.struct_set(b, 0, 0, object, b.isub(current, b.iconst_i32(1)))
    b.brnz(current, loop_, done_)
    b.switch_to_block(done_)
    b.return_([@wasm_milkir.struct_get(b, 0, 0, object, I32)])
    let func = b.get_function()
    @optimize.optimize_with_level(func, local_struct_context(), O2) |> ignore
    @wasm_milkir.verify_function_with_context(func, local_struct_context())
    assert_eq(remaining_struct_accesses(func) > 0, live_across)
    assert_true(func.print().contains("struct_new"))
  }
}

///|
test "private mixed fields follow independent branch values" {
  let b = @milkir.FunctionBuilder("mixed_pair")
  let cond = b.add_param(I32)
  b.add_result(F64)
  b.add_result(I32)
  let pair = @wasm_milkir.struct_new(b, 3, [b.fconst_f64(1.25), cond])
  let yes = b.create_block()
  let no = b.create_block()
  let join = b.create_block()
  b.brnz(cond, yes, no)
  b.switch_to_block(yes)
  @wasm_milkir.struct_set(b, 3, 0, pair, b.fconst_f64(-0.0))
  b.jump(join, [])
  b.switch_to_block(no)
  @wasm_milkir.struct_set(b, 3, 1, pair, b.iconst_i32(42))
  b.jump(join, [])
  b.switch_to_block(join)
  b.return_([
    @wasm_milkir.struct_get(b, 3, 0, pair, F64),
    @wasm_milkir.struct_get(b, 3, 1, pair, I32),
  ])
  let f = b.get_function()
  @optimize.optimize_with_level(f, local_struct_context(), O2) |> ignore
  assert_eq(remaining_struct_accesses(f), 0)
  assert_true(f.print().contains("struct_new"))
  @wasm_milkir.verify_function_with_context(f, local_struct_context())
}

///|
test "escaping allocations leave the private field budget available" {
  let b = @milkir.FunctionBuilder("private_after_escape")
  let condition = b.add_param(I32)
  let sink = b.get_function().declare_external_symbol("publish_pair")
  for _ in 0..<16 {
    let pair = @wasm_milkir.struct_new(b, 3, [b.fconst_f64(1.25), condition])
    b.call_symbol(sink, None, [pair]) |> ignore
  }
  let box = @wasm_milkir.struct_new(b, 0, [condition])
  let update = b.create_block()
  let exit = b.create_block()
  b.brnz(condition, update, exit)
  b.switch_to_block(update)
  @wasm_milkir.struct_set(b, 0, 0, box, b.iconst_i32(42))
  b.jump(exit, [])
  b.switch_to_block(exit)
  b.add_result(I32)
  b.return_([@wasm_milkir.struct_get(b, 0, 0, box, I32)])
  let f = b.get_function()
  @optimize.optimize_with_level(f, local_struct_context(), O2) |> ignore
  assert_eq(remaining_struct_accesses(f), 0)
}
