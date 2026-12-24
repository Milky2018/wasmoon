///|
fn count_non_trapping_word_loads(function : @milkir.Function) -> Int32 {
  let mut count = 0
  for block in function.blocks {
    for id in block.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      if inst.opcode is Memory(LoadAt(I32, _)) &&
        inst.metadata.contains(NonTrappingUnshared) {
        count += 1
      }
    }
  }
  count
}

///|
fn build_operand_offset_probe(
  neg_offset : Bool,
  dynamic_offset : Bool,
) -> @milkir.Function {
  let b = @milkir.FunctionBuilder("operand_offset_probe")
  let vmctx = b.add_param(I64)
  let wasm_idx = b.add_param(I32)
  let dyn_off = b.add_param(I64)
  b.add_result(I32)
  let entry = b.create_block()
  b.switch_to_block(entry)
  let mem_base = @wasm_milkir.load_mem_base(b, vmctx, 0, Stable)
  let addr = b.iadd(mem_base, b.uextend(I64, wasm_idx))
  let off_val = if dynamic_offset {
    dyn_off
  } else if neg_offset {
    b.iconst(I64, -8L)
  } else {
    b.iconst(I64, 8L)
  }
  b.load_ptr(I64, addr, off_val) |> ignore
  let lo = b.load_ptr_at(I32, addr, 0L)
  let hi = b.load_ptr_at(I32, addr, 4L)
  b.return_([b.iadd(lo, hi)])
  b.get_function()
}

///|
test "non-At Heap(0) memory ops require nonnegative u32 constant offset operands for coverage" {
  let neg_fn = build_operand_offset_probe(true, false)
  simplify_linear_accesses(neg_fn, 65536L) |> ignore
  inspect(count_non_trapping_word_loads(neg_fn), content="0")

  let dyn_fn = build_operand_offset_probe(false, true)
  simplify_linear_accesses(dyn_fn, 65536L) |> ignore
  inspect(count_non_trapping_word_loads(dyn_fn), content="0")

  let pos_fn = build_operand_offset_probe(false, false)
  simplify_linear_accesses(pos_fn, 65536L) |> ignore
  inspect(count_non_trapping_word_loads(pos_fn), content="2")
}

///|
test "non-address scalar ops preserve bounds coverage without widening formbt store forwarding" {
  let b = @milkir.FunctionBuilder("rotl_store_forward_gate")
  let vmctx = b.add_param(I64)
  let x = b.add_param(I32)
  b.add_result(I32)
  let entry = b.create_block()
  b.switch_to_block(entry)
  let mem_base = @wasm_milkir.load_mem_base(b, vmctx, 0, Stable)
  let addr = b.iadd(mem_base, b.iconst(I64, 16L))
  b.store_ptr_at(I32, addr, b.iconst_i32(-1), 0L)
  let rotated = b.emit_inst(I32, Scalar(IntBinary(RotateLeft)), [
    x,
    b.iconst_i32(7),
  ])
  let reloaded = b.load_ptr_at(I32, addr, 0L)
  b.return_([b.iadd(rotated, reloaded)])
  let function = b.get_function()
  simplify_linear_accesses(function, 65536L, formbt_profile=true) |> ignore
  inspect(function.print().contains("load.i32"), content="true")
  inspect(count_non_trapping_word_loads(function), content="1")
}

///|
test "immediate constant store-to-load forwarding stays gated behind formbt_profile" {
  let make_fn = () => {
    let b = @milkir.FunctionBuilder("const_forward_gate")
    let vmctx = b.add_param(I64)
    b.add_result(I32)
    let entry = b.create_block()
    b.switch_to_block(entry)
    let mem_base = @wasm_milkir.load_mem_base(b, vmctx, 0, Stable)
    let addr = b.iadd(mem_base, b.iconst(I64, 16L))
    b.store_ptr_at(I32, addr, b.iconst_i32(-1), 0L)
    let loaded = b.load_ptr_at(I32, addr, 0L)
    b.return_([loaded])
    b.get_function()
  }
  let default_fn = make_fn()
  simplify_linear_accesses(default_fn, 65536L, formbt_profile=false) |> ignore
  inspect(default_fn.print().contains("load.i32"), content="true")

  let formbt_fn = make_fn()
  simplify_linear_accesses(formbt_fn, 65536L, formbt_profile=true) |> ignore
  inspect(formbt_fn.print().contains("load.i32"), content="false")
}
