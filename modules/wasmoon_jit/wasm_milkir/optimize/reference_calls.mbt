///|
// Keep the original indirect operation (including its traps) on a miss.
fn guarded_call(
  function : @milkir.Function,
  current : @milkir.Block,
  call : @milkir.Inst,
  index : Int32,
  expected : @milkir.Value,
) -> @milkir.Block {
  let result = call.results[0]
  let fast = function.new_block0()
  let slow = function.new_block0()
  let join = function.new_block0()
  let joined = function.append_block_param(join, result.ty)
  let condition = function.new_value(I32)
  let guard_ = function.new_inst(
    if expected.ty == I32 {
      Scalar(IntCompare(Eq))
    } else {
      Ext(
        @wasm_milkir.encode(ExecutableFuncRefEq),
        Signature([CallableRef, CallableRef], [I32]),
      )
    },
    [call.args[0], expected],
    [condition],
  )
  let fast_result = function.new_value(result.ty)
  let args = call.args[1:].to_owned()
  let direct = function.new_inst(
    Ext(
      @wasm_milkir.encode(WasmCall(index)),
      Signature(args.map(value => value.ty), [result.ty]),
    ),
    args,
    [fast_result],
  )
  let slow_result = function.new_value(result.ty)
  let indirect = function.new_inst(call.opcode, call.args.copy(), [slow_result])
  for item in call.metadata {
    guard_.add_metadata(item)
    direct.add_metadata(item)
    indirect.add_metadata(item)
  }
  current.append_inst(guard_)
  current.set_terminator(
    Branch(condition, fast.id, [], slow.id, []),
    metadata=call.metadata.copy(),
  )
  fast.append_inst(direct)
  fast.set_terminator(Jump(join.id, [fast_result]))
  slow.append_inst(indirect)
  slow.set_terminator(Jump(join.id, [slow_result]))
  call.set_opcode(Scalar(Copy))
  call.operands.clear()
  call.operands.push(joined)
  join.append_inst(call)
  join
}

///|
/// A unique small scalar implementation can be guarded by function identity.
/// The checked comparison still resolves the original executable target. Misses
/// retain call_ref. Field reads and polls execute on hits in callee order.
fn inline_guarded_reference_calls(
  function : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  templates : Map[Int32, ScalarLeaf],
  verify_ir~ : Bool = true,
) -> Bool raise @milkir.VerifyError {
  if callees.is_empty() ||
    function.params.is_empty() ||
    function.params[0].1 != I64 {
    return false
  }
  let candidates : Map[Int32, Int32] = Map([])
  let known_sites : Map[Int32, Int32] = Map([])
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let call = function.instruction_by_id(id).unwrap()
      guard @wasm_milkir.decode_opcode(call.opcode) is Some(CallRef(type_index)) else {
        continue
      }
      // The extra executable lookup on a miss costs more than the getter.
      // Only extend the old scalar policy when this site names the target.
      if known_sites.length() < 4 &&
        call.args is [ref_, ..] &&
        function.defining_inst(ref_) is Some(def) &&
        @wasm_milkir.decode_opcode(def.opcode) is Some(GetFuncRef(index)) &&
        context.function_has_type_index(index, type_index) &&
        callees.get(index) is Some(callee) &&
        context.admits_function_body(index, callee) &&
        classify_leaf(callee, false) is Some((cost, ScalarLeafBody)) &&
        callee.blocks[0]
        .instruction_ids()
        .all(i => {
          let op = callee.instruction_by_id(i).unwrap().opcode
          op is Scalar(_) ||
          @wasm_milkir.decode_opcode(op)
          is Some(SafepointPoll | StructGet(_, _))
        }) {
        if verify_ir {
          @wasm_milkir.verify_function_with_context(callee, context)
        }
        templates[index] = { body: callee, cost, kind: ScalarLeafBody, }
        known_sites[id] = index
        continue
      }
      if candidates.contains(type_index) || candidates.length() >= 4 {
        continue
      }
      let mut selected = -1
      let mut selected_cost = 0
      for index, callee in callees {
        if !context.function_has_type_index(index, type_index) ||
          !context.admits_function_body(index, callee) {
          continue
        }
        if verify_ir {
          callee.verify()
        }
        guard classify_leaf(callee, false) is Some((cost, ScalarLeafBody)) &&
          callee.blocks[0]
          .instruction_ids()
          .all(id => callee.instruction_by_id(id).unwrap().opcode is Scalar(_)) else {
          continue
        }
        if verify_ir {
          @wasm_milkir.verify_function_with_context(callee, context)
        }
        if selected >= 0 {
          selected = -1
          break
        }
        selected = index
        selected_cost = cost
      }
      if selected >= 0 {
        templates[selected] = {
          body: callees[selected],
          cost: selected_cost,
          kind: ScalarLeafBody,
        }
      }
      candidates[type_index] = selected
    }
  }
  if known_sites.is_empty() && !candidates.values().any(index => index >= 0) {
    return false
  }
  let entry = function.blocks[0]
  if !@milkir.CFG::build(function).get_predecessors(entry.id).is_empty() {
    return false
  }
  fn target(id : Int32, ty : Int32) -> Int32? {
    match known_sites.get(id) {
      Some(index) => Some(index)
      None =>
        match candidates.get(ty) {
          Some(index) if index >= 0 => Some(index)
          _ => None
        }
    }
  }
  let expected : Map[Int32, @milkir.Value] = Map([])
  let queries : Array[@milkir.Inst] = []
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      if @wasm_milkir.decode_opcode(
          function.instruction_by_id(id).unwrap().opcode,
        )
        is Some(CallRef(type_index)) &&
        target(id, type_index) is Some(index) &&
        !expected.contains(index) {
        let value = function.new_value(CallableRef)
        queries.push(
          function.new_inst(
            Ext(
              @wasm_milkir.encode(GetFuncRef(index)),
              Signature([], [CallableRef]),
            ),
            [],
            [value],
          ),
        )
        expected[index] = value
      }
    }
  }
  let mut inserted_queries = false
  let mut expanded = 0
  for block in function.blocks.copy() {
    let ids = function.block_instruction_ids(block).to_owned()
    let term = block.terminator.unwrap()
    let metadata = block.terminator_metadata()
    block.clear_instructions_for_move()
    let mut current = block
    for id in ids {
      let call = function.instruction_by_id(id).unwrap()
      guard expanded < 4 &&
        @wasm_milkir.decode_opcode(call.opcode) is Some(CallRef(type_index)) &&
        target(id, type_index) is Some(index) &&
        call.results is [_] else {
        current.append_inst(call)
        continue
      }
      if block.id == entry.id && !inserted_queries {
        for query in queries {
          current.append_inst(query)
        }
        inserted_queries = true
      }
      current = guarded_call(function, current, call, index, expected[index])
      expanded += 1
    }
    if block.id == entry.id && !inserted_queries {
      for query in queries {
        current.append_inst(query)
      }
      inserted_queries = true
    }
    current.set_terminator(term, metadata~)
  }
  expanded > 0
}

///|
/// The embedding owns the slot proof. Exact type identity is sufficient;
/// unknown slots and calls requiring a subtype check keep their original traps.
fn specialize_constant_table_calls(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  tables : Map[Int32, Map[Int32, Int32]],
  callees : Map[Int32, @milkir.Function],
  scalar_budget : Ref[Int32],
  expand_accessors : Bool,
  verify_ir~ : Bool = true,
) -> Bool raise @milkir.VerifyError {
  let guarded : Map[Int32, (Int32, @milkir.Value)] = Map([])
  let sites : Set[Int32] = Set([])
  let templates : Map[Int32, ScalarLeaf] = Map([])
  let seen : Set[Int32] = Set([])
  let has_environment = function.params is [(_, I64), ..]
  let mut changed = false
  for block in function.blocks {
    let slots : Set[Int32] = Set([])
    for id in block.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      if @wasm_milkir.decode_opcode(inst.opcode) is Some(WasmCallIndirect(_, t)) &&
        tables.contains(t) &&
        inst.args is [slot, ..] {
        slots.insert(slot.id) |> ignore
      }
    }
    if slots.is_empty() {
      continue
    }
    let mut stored : (@milkir.Value, Int64, @milkir.Value)? = None
    let mut needs_guard = false
    let hints : Map[Int32, @milkir.Value] = Map([])
    for id in block.instruction_ids() {
      let call = function.instruction_by_id(id).unwrap()
      // A successful store covers precisely this load. Keep the fact local
      // to a single block and invalidate it on unknown effects or aliasing writes.
      match (call.opcode, call.args) {
        (Memory(StoreAt(I32, off)), [address, value]) if context.has_single_unshared_memory() &&
          heap_i32_address(function, call) is Some(_) => {
          // A closure's capture fields can follow its table slot.
          if stored is Some((prev, delta, _)) &&
            (off + 4L <= delta || delta + 4L <= off) &&
            @generic.same_address_expression(function, prev, address, 6) {
            continue
          }
          needs_guard = false
          stored = match function.defining_inst(value) {
            Some({ opcode: Scalar(IntConst(_)), .. }) =>
              Some((address, off, value))
            _ => None
          }
          continue
        }
        (Memory(LoadAt(I32, off)), [address]) => {
          if call.results is [value] &&
            slots.contains(value.id) &&
            stored is Some((prev, delta, expected)) &&
            off == delta &&
            @generic.same_address_expression(function, prev, address, 6) {
            if needs_guard {
              hints[value.id] = expected
              continue
            }
            call.set_opcode(function.defining_inst(expected).unwrap().opcode)
            call.args.clear()
            changed = true
          }
          continue
        }
        (Scalar(_) | GlobalValue(_), _) => continue
        _ => ()
      }
      // Suspending invalidates the proof, but the previous slot is still
      // a useful prediction. Only the actual loaded index controls the call.
      if @wasm_milkir.decode_opcode(call.opcode) is Some(SafepointPoll) {
        needs_guard = true
        continue
      }
      guard @wasm_milkir.decode_opcode(call.opcode)
        is Some(WasmCallIndirect(ty, t)) &&
        tables.get(t) is Some(targets) &&
        call.args is [slot, .. args] &&
        slot.ty == I32 &&
        function.defining_inst(hints.get(slot.id).unwrap_or(slot))
        is Some({ opcode: Scalar(IntConst(k)), .. }) &&
        targets.get(k.to_int()) is Some(index) &&
        context.function_has_type_index(index, ty) else {
        stored = None
        continue
      }
      if !context.preserves_linear_memory(index, ignoring_polls=false) {
        if context.preserves_linear_memory(index, ignoring_polls=true) {
          needs_guard = true
        } else {
          stored = None
        }
      }
      if hints.get(slot.id) is Some(expected) {
        // The miss may call a different, writing target.
        needs_guard = true
        if guarded.length() < 4 && call.results is [_] {
          guarded[id] = (index, expected)
        }
        continue
      }
      changed = true
      let params = args.to_owned()
      call.set_opcode(
        Ext(
          @wasm_milkir.encode(WasmCall(index)),
          Signature(params.map(v => v.ty), call.results.map(v => v.ty)),
        ),
      )
      call.args.clear()
      call.args.append(params)
      // Source sites encode one logical callee. A potentially trapping inner
      // target keeps its physical frame when the wrapper is already inlined.
      if call.metadata.any(m => m is InlinedFunction(_, _)) &&
        !(callees.get(index) is Some(body) &&
        body.blocks is [b] &&
        b
        .instruction_ids()
        .all(i => {
          body.instruction_by_id(i).unwrap().opcode
          is Scalar(
            IntConst(_)
            | IntBinary(Add | Sub | Mul | And | Or | Xor)
            | IntCompare(_)
            | Copy,
          )
        })) {
        continue
      }
      sites.insert(id)
      if scalar_budget.val > 0 &&
        !seen.contains(index) &&
        callees.get(index) is Some(callee) {
        seen.insert(index)
        if verify_ir {
          callee.verify()
        }
        if scalar_leaf(
            index,
            callee,
            has_environment,
            context,
            expand_accessors,
            verify_ir~,
          )
          is Some(leaf) {
          templates[index] = leaf
        }
      }
    }
  }
  if !guarded.is_empty() {
    for block in function.blocks.copy() {
      if !block.instruction_ids().any(id => guarded.contains(id)) {
        continue
      }
      let ids = block.instruction_ids().to_owned()
      let term = block.terminator.unwrap()
      let metadata = block.terminator_metadata()
      block.clear_instructions_for_move()
      let mut current = block
      for id in ids {
        let call = function.instruction_by_id(id).unwrap()
        if guarded.get(id) is Some((index, expected)) {
          current = guarded_call(function, current, call, index, expected)
        } else {
          current.append_inst(call)
        }
      }
      current.set_terminator(term, metadata~)
    }
    changed = true
  }
  // Only the newly direct sites can spend what remains of this caller's budget.
  if !templates.is_empty() {
    inline_leaf_calls(
      function,
      templates,
      context,
      expand_accessors,
      scalar_budget,
      sites~,
    )
    |> ignore
  }
  changed
}
