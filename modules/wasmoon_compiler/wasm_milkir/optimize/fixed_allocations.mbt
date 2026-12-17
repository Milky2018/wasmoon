///|
priv enum AllocationStage {
  Header
  Retry
  Reserve
  Prepare
}

///|
priv struct AllocationStep {
  site : Int32
  index : Int32
  body : @milkir.Function
}

///|
/// Follow the size argument from a header-writing wrapper through the first
/// allocation attempt to the checked rounding helper. Clone only this path.
/// The original retry and growth calls keep their original control flow.
fn allocation_chain(
  site : @milkir.Inst,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
) -> Array[AllocationStep]? {
  let chain : Array[AllocationStep] = []
  let mut call = site
  for
    (stage, blocks, cost) in [
      (AllocationStage::Header, 1, 24),
      (Retry, 5, 24),
      (Reserve, 12, 112),
      (Prepare, 8, 24),
    ] {
    guard @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(index)) &&
      callees.get(index) is Some(body) &&
      body.params is [(_, I64), (size, I32)] &&
      body.results is [I32] &&
      context.admits_function_body(index, body) &&
      body.blocks[0].params.is_empty() &&
      body.blocks.length() <= blocks &&
      !chain.any(entry => entry.index == index) else {
      return None
    }
    chain.push({ site: call.id, index, body, })
    let mut next : @milkir.Inst? = None
    let mut stores = 0
    let mut retry = false
    let mut budget = cost
    for block in body.blocks {
      guard block.terminator
        is Some(
          Jump(_, _)
          | Return(_)
          | Branch(_, _, _, _, _)
          | Brnz(_, _, _)
          | Brz(_, _, _)
          | Trap(_, _),
        ) else {
        return None
      }
      for id in block.instruction_ids() {
        budget -= 1
        if budget < 0 {
          return None
        }
        let inst = body.instruction_by_id(id).unwrap()
        match inst.opcode {
          Scalar(_) => ()
          GlobalValue(g) if stage is (Header | Reserve) &&
            body.global_value_data(g)
            is Some(ContextField(_, _, Heap(0) | Context)) => ()
          Memory(Load(I32 | I64) | LoadAt(I32, _)) if stage is Reserve => ()
          Memory(StoreAt(I32, _)) if stage is (Header | Reserve) => stores += 1
          Ext(_, _) if @wasm_milkir.decode_opcode(inst.opcode)
            is Some(SafepointPoll) => ()
          Ext(_, _) if !(stage is Prepare) &&
            @wasm_milkir.decode_opcode(inst.opcode) is Some(WasmCall(_)) => {
            if next is Some(first) {
              if stage is Header {
                return None
              }
              if stage is Retry &&
                inst.opcode == first.opcode &&
                inst.args == [size] {
                retry = true
              }
              continue
            }
            guard inst.args is [arg] && inst.results is [{ ty: I32, .. }] else {
              if stage is Reserve {
                continue
              }
              return None
            }
            if stage is Header {
              guard body.defining_inst(arg)
                is Some({ opcode: Scalar(IntBinary(Add)), args: [a, b], .. }) &&
                (a == size || b == size) &&
                body.defining_inst(if a == size { b } else { a })
                is Some({ opcode: Scalar(IntConst(_)), .. }) else {
                return None
              }
            } else if arg != size {
              continue
            }
            next = Some(inst)
          }
          _ => return None
        }
      }
    }
    if stage is Prepare {
      return Some(chain)
    }
    guard next is Some(child) &&
      (if stage is Retry { retry } else { stores > 0 }) else {
      return None
    }
    call = child
  }
  None
}

///|
/// Limit the larger expansion to one constant site in a loop per caller.
fn inline_fixed_allocation(
  f : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  verify_ir : Bool,
) -> Bool raise @milkir.VerifyError {
  guard f.params is [(_, I64), ..] && f.blocks.length() <= 128 else {
    return false
  }
  for block in f.blocks {
    for id in block.instruction_ids() {
      let call = f.instruction_by_id(id).unwrap()
      guard call.args is [arg] &&
        arg.ty == I32 &&
        call.results is [{ ty: I32, .. }] &&
        @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(_)) &&
        f.defining_inst(arg) is Some({ opcode: Scalar(IntConst(_)), .. }) &&
        allocation_chain(call, callees, context)
        is Some([{ index, body, .. }, .. nested]) &&
        @milkir.CFG::build(f)
        .find_loops()
        .any(loop_ => loop_.contains(block.id)) else {
        continue
      }
      if verify_ir {
        @wasm_milkir.verify_function_with_context(body, context)
        for inner in nested {
          @wasm_milkir.verify_function_with_context(inner.body, context)
        }
      }
      inline_result_call(
        f,
        block,
        call,
        body,
        index,
        Allocation(nested.to_owned()),
      )
      if verify_ir {
        @wasm_milkir.verify_function_with_context(f, context)
      }
      return true
    }
  }
  false
}
