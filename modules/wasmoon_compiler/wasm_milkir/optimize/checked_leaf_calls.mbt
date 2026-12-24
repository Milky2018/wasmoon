///|
/// Admit only small acyclic numeric functions whose control or memory reads
/// exclude them from the scalar inliner. Their polls, checked loads and traps
/// remain in the original order and control flow.
fn checked_leaf_cost(
  function : @milkir.Function,
  conditional_store~ : Bool,
) -> Int32 {
  guard function.results.is_empty() &&
    function.blocks.length() >= 2 &&
    function.blocks.length() <= 8 &&
    function.blocks[0].params.is_empty() &&
    function.params.length() >= 2 &&
    function.params.all(p => p.1 is (I32 | I64)) else {
    return -1
  }
  let cfg = @milkir.CFG::build(function)
  let order = cfg.reverse_postorder()
  if order.length() != function.blocks.length() {
    return -1
  }
  let positions : Map[Int32, Int32] = Map([])
  for i, id in order {
    positions[id] = i
  }
  let mut checked = false
  let mut loads = 0
  let mut stores = 0
  let mut calls = 0
  let mut branches = 0
  let mut cost = 0
  for block in function.blocks {
    if cfg
      .get_successors(block.id)
      .any(next => positions[next] <= positions[block.id]) {
      return -1
    }
    match block.terminator {
      Some(Trap(_, _)) if !conditional_store => checked = true
      Some(Branch(_, _, _, _, _) | Brz(_, _, _) | Brnz(_, _, _)) =>
        branches += 1
      Some(Jump(_, _) | Return(_)) => ()
      _ => return -1
    }
    cost += 1
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      cost += match inst.opcode {
        Scalar(IntBinary(SignedDiv | UnsignedDiv | SignedRem | UnsignedRem)) =>
          return -1
        Scalar(Convert(FloatToSignedInt | FloatToUnsignedInt)) if conditional_store =>
          return -1
        Scalar(_) => 1
        GlobalValue(g) if conditional_store &&
          function.global_value_data(g) is Some(ContextField(_, _, Heap(_))) =>
          1
        Memory(Load(I32) | LoadAt(I32, _)) if conditional_store &&
          block.id == function.blocks[0].id => {
          loads += 1
          3
        }
        Memory(Store(I32) | StoreAt(I32, _)) if conditional_store &&
          block.id != function.blocks[0].id => {
          stores += 1
          3
        }
        Ext(_, _) if conditional_store &&
          block.id != function.blocks[0].id &&
          @wasm_milkir.decode_opcode(inst.opcode) is Some(WasmCall(_)) &&
          inst.results.is_empty() &&
          inst.args == [function.params[1].0] => {
          calls += 1
          4
        }
        Ext(_, _) if @wasm_milkir.decode_opcode(inst.opcode)
          is Some(SafepointPoll) => 8
        _ => return -1
      }
    }
    if cost > (if conditional_store { 48 } else { 32 }) {
      return -1
    }
  }
  if checked ||
    (
      conditional_store &&
      loads == 1 &&
      stores == 1 &&
      ((branches == 1 && calls == 0) || (branches == 2 && calls == 1))
    ) {
    cost
  } else {
    -1
  }
}

///|
fn inline_metadata(
  call : @milkir.Inst,
  index : Int32,
  metadata : Array[@milkir.Metadata],
) -> Array[@milkir.Metadata] {
  let mut offset = None
  for entry in metadata {
    if entry is SourceByteOffset(value) {
      offset = Some(value)
    }
  }
  let source = call.metadata.filter(entry => {
    entry is (SourceLoc(_) | SourceByteOffset(_) | InlinedFunction(_, _))
  })
  source.push(InlinedFunction(index, offset))
  source
}

///|
priv enum InlinePlan {
  Direct
  Chain(Array[InlineStep])
  Closure(ClosurePlan)
}

///|
fn clone_callee_cfg(
  function : @milkir.Function,
  caller : @milkir.Block,
  call : @milkir.Inst,
  callee : @milkir.Function,
  inline_origin : Int32?,
  plan~ : InlinePlan = Direct,
) -> @milkir.Block {
  let continuation = function.new_block0()
  let copies : Map[Int32, @milkir.Block] = Map([])
  let values : Map[Int32, @milkir.Value] = Map([])
  values[callee.params[0].0.id] = function.params[0].0
  for i, arg in call.args {
    values[callee.params[i + 1].0.id] = arg
  }
  let callee_blocks = if callee.blocks.length() <= 1 {
    callee.blocks
  } else {
    let reachable : Set[Int32] = Set::from_iter(
      @milkir.CFG::build(callee).reverse_postorder().iter(),
    )
    callee.blocks.filter(b => reachable.contains(b.id))
  }
  for block in callee_blocks {
    let copy = function.new_block0()
    copies[block.id] = copy
    for param in block.params {
      values[param.0.id] = function.append_block_param(copy, param.1)
    }
    for id in callee.block_instruction_ids(block) {
      for result in callee.instruction_by_id(id).unwrap().results {
        values[result.id] = function.new_value(result.ty)
      }
    }
  }
  fn value(v : @milkir.Value) -> @milkir.Value {
    values[v.id]
  }
  fn target(block : Int32) -> Int32 {
    copies[block].id
  }
  for block in callee_blocks {
    let mut copy = copies[block.id]
    for id in callee.block_instruction_ids(block) {
      let inst = callee.instruction_by_id(id).unwrap()
      let opcode = match inst.opcode {
        GlobalValue(g) =>
          @milkir.Opcode::GlobalValue(
            function.declare_global_value(callee.global_value_data(g).unwrap()),
          )
        _ => inst.opcode
      }
      let cloned = function.new_inst(
        opcode,
        inst.args.map(value),
        inst.results.map(value),
      )
      if inline_origin is Some(index) &&
        (
          @effects.analyze(inst.opcode).may_trap ||
          inst.opcode is Memory(_) ||
          @wasm_milkir.decode_opcode(inst.opcode)
          is Some(WasmCall(_) | SafepointPoll)
        ) {
        for metadata in inline_metadata(call, index, inst.metadata) {
          cloned.add_metadata(metadata)
        }
      } else {
        for metadata in inst.metadata {
          cloned.add_metadata(metadata)
        }
      }
      if plan is Chain([{ site, index, body, }, .. rest]) && site == id {
        copy = clone_callee_cfg(
          function,
          copy,
          cloned,
          body,
          Some(index),
          plan=Chain(rest.to_owned()),
        )
        if cloned.results.is_empty() {
          function.discard_inst(cloned)
        }
      } else {
        if plan is Closure(closure) {
          copy = resolve_closure_instruction(
            function,
            copy,
            cloned,
            closure,
            source_id=id,
            first=id == closure.first,
            call,
            continuation,
          )
        }
        copy.append_inst(cloned)
      }
    }
    let term : @milkir.Terminator = match block.terminator.unwrap() {
      Jump(next, args) => Jump(target(next), args.map(value))
      Branch(cond, yes, yes_args, no, no_args) =>
        Branch(
          value(cond),
          target(yes),
          yes_args.map(value),
          target(no),
          no_args.map(value),
        )
      Brz(cond, yes, no) => Brz(value(cond), target(yes), target(no))
      Brnz(cond, yes, no) => Brnz(value(cond), target(yes), target(no))
      BrTable(index, targets, default_) =>
        BrTable(value(index), targets.map(target), target(default_))
      Trap(_, _) as trap => trap
      Return(args) => Jump(continuation.id, args.map(value))
      _ => abort("checked leaf contains an unadmitted terminator")
    }
    let metadata = if term is Trap(_, _) && inline_origin is Some(index) {
      inline_metadata(call, index, block.terminator_metadata())
    } else {
      block.terminator_metadata()
    }
    copy.set_terminator(term, metadata~)
  }
  caller.set_terminator(
    Jump(copies[callee.blocks[0].id].id, []),
    metadata=call.metadata.copy(),
  )
  if call.results is [result] {
    let joined = function.append_block_param(continuation, result.ty)
    call.set_opcode(Scalar(Copy))
    call.args.clear()
    call.args.push(joined)
    continuation.append_inst(call)
  }
  continuation
}

///|
fn inline_checked_leaf_calls(
  function : @milkir.Function,
  templates : Map[Int32, (@milkir.Function, Int32)],
  expand_checked_leaves : Bool,
  loops : Array[@milkir.Loop],
) -> Bool {
  if loops.is_empty() {
    return false
  }
  // Leave room for a range check and an incref/decref pair with entry polls.
  let allowance = if expand_checked_leaves { 96 } else { 24 }
  let mut budget = allowance
  let small : Array[@milkir.Block] = []
  let wide : Array[@milkir.Block] = []
  for block in function.blocks {
    if loops.any(loop_ => {
        loop_.blocks.length() <= SMALL_INLINE_LOOP_BLOCK_LIMIT &&
        loop_.contains(block.id)
      }) {
      small.push(block)
    } else if expand_checked_leaves &&
      loops.any(loop_ => loop_.blocks.length() <= 10 && loop_.contains(block.id)) {
      wide.push(block)
    }
  }
  let blocks = small + wide
  // Select before splitting blocks: range checks retain their existing
  // small-loop and wide-loop priority regardless of the RC call's position.
  let selected : Map[Int32, (@milkir.Function, Int32, InlinePlan)] = Map([])
  for stores in [false, true] {
    if stores && !expand_checked_leaves {
      break
    }
    for block in blocks {
      if budget <= 0 {
        break
      }
      for id in block.instruction_ids() {
        let call = function.instruction_by_id(id).unwrap()
        guard (if stores {
            call.args.length() == 1
          } else {
            call.args is [_, lower, _] &&
            function.defining_inst(lower)
            is Some({ opcode: Scalar(IntConst(_)), .. })
          }) &&
          @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(index)) &&
          templates.get(index) is Some((callee, cost)) &&
          cost <= budget else {
          continue
        }
        selected[id] = (callee, index, Direct)
        budget -= cost
      }
    }
  }
  for block in blocks {
    if !block.instruction_ids().any(id => selected.contains(id)) {
      continue
    }
    inline_selected_calls(function, block, selected, expand_checked_leaves)
  }
  !selected.is_empty()
}

///|
fn inline_result_call(
  f : @milkir.Function,
  block : @milkir.Block,
  call : @milkir.Inst,
  body : @milkir.Function,
  index : Int32,
  plan : InlinePlan,
) -> Unit {
  inline_selected_calls(f, block, Map([(call.id, (body, index, plan))]), true)
}

///|
fn inline_selected_calls(
  f : @milkir.Function,
  block : @milkir.Block,
  selected : Map[Int32, (@milkir.Function, Int32, InlinePlan)],
  track_origin : Bool,
) -> Unit {
  let ids = block.instruction_ids().to_owned()
  let term = block.terminator.unwrap()
  let metadata = block.terminator_metadata()
  block.clear_instructions_for_move()
  let mut current = block
  for id in ids {
    let call = f.instruction_by_id(id).unwrap()
    if selected.get(id) is Some((body, index, plan)) {
      current = clone_callee_cfg(
        f,
        current,
        call,
        body,
        if track_origin {
          Some(index)
        } else {
          None
        },
        plan~,
      )
      if call.results.is_empty() {
        f.discard_inst(call)
      }
    } else {
      current.append_inst(call)
    }
  }
  current.set_terminator(term, metadata~)
}
