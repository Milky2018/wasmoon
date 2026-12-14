///|
/// A freshly constructed receiver cannot be mutated between calls if neither
/// the wrapper nor the referenced body writes, suspends, or calls out.
fn first_closure_call(
  wrapper : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  target : Int32,
) -> Int32? {
  guard wrapper.params is [(_, I64), (receiver, Ref), ..] &&
    wrapper.blocks.length() <= 5 &&
    wrapper.blocks[0].params.is_empty() &&
    wrapper.results.length() == 1 else {
    return None
  }
  let calls : Array[(Int32, Int32)] = []
  for block in wrapper.blocks {
    guard block.terminator
      is Some(
        Brnz(_, _, _)
        | Brz(_, _, _)
        | Jump(_, _)
        | Trap(_, _)
        | Return(_),
      ) else {
      return None
    }
    for id in block.instruction_ids() {
      let inst = wrapper.instruction_by_id(id).unwrap()
      if inst.opcode is Scalar(_) {
        continue
      }
      match @wasm_milkir.decode_opcode(inst.opcode) {
        Some(StructGet(_, 0)) if inst.args == [receiver] &&
          inst.results is [{ ty: CallableRef, .. }] => ()
        Some(CallRef(ty)) if context.function_has_type_index(target, ty) &&
          inst.args is [slot, self, ..] &&
          self == receiver &&
          wrapper.defining_inst(slot) is Some(read) &&
          @wasm_milkir.decode_opcode(read.opcode) is Some(StructGet(_, 0)) =>
          calls.push((block.id, id))
        _ => return None
      }
    }
  }
  match calls {
    [(_, first)] => Some(first)
    [(a, first), (b, _)] if a == b ||
      @milkir.CFG::build(wrapper).compute_dominance().dominates(a, b) =>
      Some(first)
    _ => None
  }
}

///|
priv struct ClosurePlan {
  reference : @milkir.Value
  target : Int32
  first : Int32
  sites : Set[Int32]
}

///|
/// Check at the first call, after any preceding traps. On a miss, replay
/// the read-only prefix in the original wrapper so subsequent slot reads
/// observe any mutations made by the replacement.
fn resolve_closure_instruction(
  f : @milkir.Function,
  block : @milkir.Block,
  inst : @milkir.Inst,
  plan : ClosurePlan,
  first~ : Bool,
  wrapper : @milkir.Inst,
  continuation : @milkir.Block,
) -> @milkir.Block {
  let { reference, target, sites, .. } = plan
  let mut current = block
  match @wasm_milkir.decode_opcode(inst.opcode) {
    Some(StructGet(_, 0)) => {
      inst.set_opcode(Scalar(Copy))
      inst.args[0] = reference
    }
    Some(CallRef(_)) => {
      if first {
        let condition = f.new_value(I32)
        let check = f.new_inst(
          Ext(
            @wasm_milkir.encode(ExecutableFuncRefEq(target)),
            Signature([CallableRef, CallableRef], [I32]),
          ),
          [inst.args[0], reference],
          [condition],
        )
        for item in inst.metadata {
          check.add_metadata(item)
        }
        block.append_inst(check)
        let hit = f.new_block0()
        let miss = f.new_block0()
        block.set_terminator(
          Branch(condition, hit.id, [], miss.id, []),
          metadata=inst.metadata.copy(),
        )
        let result = f.new_value(wrapper.results[0].ty)
        let original = f.new_inst(wrapper.opcode, wrapper.args.copy(), [result])
        for item in wrapper.metadata {
          original.add_metadata(item)
        }
        miss.append_inst(original)
        miss.set_terminator(Jump(continuation.id, [result]))
        current = hit
      }
      sites.insert(inst.id)
      let args = inst.args[1:].to_owned()
      inst.args.clear()
      inst.args.append(args)
      inst.set_opcode(
        Ext(
          @wasm_milkir.encode(WasmCall(target)),
          Signature(inst.args.map(v => v.ty), inst.results.map(v => v.ty)),
        ),
      )
    }
    _ => ()
  }
  current
}

///|
fn inline_fresh_closures(
  f : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  templates : Map[Int32, ScalarLeaf],
  sites : Set[Int32],
  verify_ir : Bool,
) -> Bool raise @milkir.VerifyError {
  let mut expanded = 0
  for block in f.blocks.copy() {
    if expanded == 4 {
      break
    }
    let ids = block.instruction_ids()
    for pos, id in ids {
      let call = f.instruction_by_id(id).unwrap()
      guard pos > 0 &&
        call.args is [receiver, ..] &&
        receiver.ty == Ref &&
        @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(index)) &&
        f.defining_inst(receiver) is Some(box) &&
        box.id == ids[pos - 1] &&
        @wasm_milkir.decode_opcode(box.opcode) is Some(StructNew(_)) &&
        box.args is [reference, ..] &&
        reference.ty == CallableRef &&
        f.defining_inst(reference) is Some(def) &&
        @wasm_milkir.decode_opcode(def.opcode) is Some(GetFuncRef(target)) &&
        callees.get(index) is Some(wrapper) &&
        context.admits_function_body(index, wrapper) &&
        first_closure_call(wrapper, context, target) is Some(first) &&
        callees.get(target) is Some(body) &&
        context.admits_function_body(target, body) &&
        reference_leaf_cost(body, polling=false) is Some(cost) else {
        continue
      }
      if verify_ir {
        @wasm_milkir.verify_function_with_context(wrapper, context)
        @wasm_milkir.verify_function_with_context(body, context)
      }
      templates[target] = { body, cost, kind: ScalarLeafBody, }
      inline_result_call(
        f,
        block,
        call,
        wrapper,
        index,
        Closure({ reference, target, first, sites, }),
      )
      expanded += 1
      break
    }
  }
  expanded > 0
}
