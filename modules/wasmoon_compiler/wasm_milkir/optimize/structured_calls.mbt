///|
priv enum StructuredCalleeKind {
  Acyclic
  ShortLoop
}

///|
priv struct StructuredCallee {
  body : @milkir.Function
  cost : Int32
  kind : StructuredCalleeKind
  has_non_memory_trap : Bool
  wrapper_forwards_const : Bool
  nested : Array[InlineStep]
}

///|
priv struct CallerCfgSummary {
  reachable : Set[Int32]
  loops : Array[@milkir.Loop]
}

///|
fn CallerCfgSummary::build(function : @milkir.Function) -> CallerCfgSummary {
  let cfg = @milkir.CFG::build(function)
  {
    reachable: Set::from_iter(cfg.reverse_postorder().iter()),
    loops: cfg.find_loops(),
  }
}

///|
/// Classify small multi-block acyclic helpers (`if/else`, `block/br_if`, small
/// `br_table` diamonds, 128-bit shifts, pure multi-block store helpers) and
/// short single-loop scalar or read-only linear-memory helpers (such as counted
/// scalar loops or short `memcmp`-style scans).
fn classify_structured_callee(function : @milkir.Function) -> StructuredCallee? {
  let raw_blocks = function.blocks.length()
  guard raw_blocks >= 2 &&
    raw_blocks <= 14 &&
    function.blocks[0].params.is_empty() &&
    function.params is [(env, I64), ..] &&
    function.results.length() <= 1 else {
    return None
  }
  let cfg = @milkir.CFG::build(function)
  if !cfg.get_predecessors(function.blocks[0].id).is_empty() {
    return None
  }
  let order = cfg.reverse_postorder()
  let reachable_count = order.length()
  if reachable_count < 2 || reachable_count > 12 {
    return None
  }
  let reachable : Set[Int32] = Set::from_iter(order.iter())
  let loops = cfg.find_loops()
  if loops.length() > 1 {
    return None
  }
  let has_loop = loops.length() == 1
  if has_loop && reachable_count > 8 {
    return None
  }
  let mut active_blocks = 0
  let mut branches = 0
  let mut has_return = false
  let mut has_exit_return = false
  let mut has_non_memory_trap = false
  let mut loads = 0
  let mut stores = 0
  let mut polls = 0
  let mut base_cost = 0
  let mut poll_cost = 0
  let mut references_heap = false
  for block in function.blocks {
    if !reachable.contains(block.id) {
      continue
    }
    let empty_jump = block.instruction_count() == 0 &&
      block.terminator is Some(Jump(_, _))
    if !empty_jump {
      active_blocks += 1
      base_cost += 1
    }
    match block.terminator {
      Some(Jump(_, _)) => ()
      Some(Branch(_, _, _, _, _) | Brz(_, _, _) | Brnz(_, _, _)) =>
        branches += 1
      Some(BrTable(_, targets, _)) =>
        if has_loop || targets.length() > 8 {
          return None
        } else {
          branches += 1
          base_cost += 2
        }
      Some(Trap(_, _)) => has_non_memory_trap = true
      Some(Return(results)) => {
        if results.length() != function.results.length() ||
          (results is [v] && v == env) {
          return None
        }
        has_return = true
        if !has_loop || !loops[0].contains(block.id) {
          has_exit_return = true
        }
      }
      Some(TrapExit(_)) | None => return None
    }
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_by_id(id).unwrap()
      if !(inst.opcode is GlobalValue(_)) && inst.args.contains(env) {
        return None
      }
      if !(inst.opcode is Memory(_)) && @effects.analyze(inst.opcode).may_trap {
        has_non_memory_trap = true
      }
      match inst.opcode {
        Scalar(IntBinary(SignedDiv | UnsignedDiv | SignedRem | UnsignedRem)) =>
          return None
        Scalar(_) => base_cost += 1
        Vector(_) => if has_loop { return None } else { base_cost += 4 }
        GlobalValue(g) if function.global_value_data(g)
          is Some(ContextField(_, _, Heap(_))) => {
          references_heap = true
          base_cost += 1
        }
        Memory(
          Load(_)
          | LoadAt(_, _)
          | LoadNarrow(_, _, _)
          | LoadNarrowAt(_, _, _, _),
        ) => {
          loads += 1
          base_cost += 3
        }
        Memory(Store(_) | StoreAt(_, _) | StoreNarrow(_) | StoreNarrowAt(_, _)) =>
          if has_loop {
            return None
          } else {
            stores += 1
            base_cost += 3
          }
        Ext(_, _) =>
          match @wasm_milkir.decode_opcode(inst.opcode) {
            Some(SafepointPoll) => {
              polls += 1
              poll_cost += 8
            }
            Some(
              StructGet(_, _)
              | StructGetS(_, _, _)
              | StructGetU(_, _, _)
              | ArrayGet(_)
              | ArrayGetS(_, _)
              | ArrayGetU(_, _)
              | ArrayLen
              | RefTest(_, _)
              | RefCast(_, _)
              | RefEq
              | I31New
              | I31GetS
              | I31GetU
              | AnyConvertExtern
              | ExternConvertAny,
            ) if !has_loop => base_cost += 2
            _ => return None
          }
        _ => return None
      }
    }
    if has_loop {
      if active_blocks > 6 || loads > 2 || polls > 2 || base_cost > 32 {
        return None
      }
    } else if active_blocks > 8 ||
      loads + stores > 4 ||
      polls > 2 ||
      base_cost > 44 ||
      base_cost + poll_cost > 52 {
      return None
    }
  }
  if branches == 0 ||
    !has_return ||
    !has_exit_return ||
    (loads + stores > 0 && !references_heap) ||
    (
      function.results.is_empty() &&
      (loads > 0 || has_non_memory_trap || polls > 0 || stores == 0)
    ) {
    return None
  }
  let cost = (base_cost + poll_cost).max(2)
  Some({
    body: function,
    cost,
    kind: if has_loop {
      ShortLoop
    } else {
      Acyclic
    },
    has_non_memory_trap,
    wrapper_forwards_const: false,
    nested: [],
  })
}

///|
fn call_has_constant_argument(
  function : @milkir.Function,
  call : @milkir.Inst,
) -> Bool {
  call.args.any(arg => {
    unwrap_copy_def(function, arg) is Some({ opcode: Scalar(IntConst(_)), .. })
  })
}

///|
/// Inline bounded multi-block acyclic helpers and short single-loop callees
/// while keeping caller CFG size and register pressure strictly bounded.
fn inline_structured_calls(
  function : @milkir.Function,
  templates : Map[Int32, StructuredCallee],
  scalar_budget : Ref[Int32],
  summary : CallerCfgSummary,
) -> Bool {
  if templates.is_empty() ||
    scalar_budget.val <= 0 ||
    function.blocks.length() > 400 {
    return false
  }
  let caller_insts = @generic.instruction_count(function)
  if caller_insts > 2400 {
    return false
  }
  let large_caller = function.blocks.length() > 64 || caller_insts > 600
  let smallest_loop : Map[Int32, (Int32, Int32)] = Map([])
  let blocks_by_id : Map[Int32, @milkir.Block] = Map([])
  for block in function.blocks {
    blocks_by_id[block.id] = block
  }
  for loop_ in summary.loops {
    let loop_blocks = loop_.blocks.length()
    let mut loop_insts = 0
    for id in loop_.blocks {
      if blocks_by_id.get(id) is Some(b) {
        loop_insts += b.instruction_count()
      }
    }
    for id in loop_.blocks {
      match smallest_loop.get(id) {
        Some((prev_blocks, _)) if prev_blocks <= loop_blocks => ()
        _ => smallest_loop[id] = (loop_blocks, loop_insts)
      }
    }
  }
  let mut structured_budget = scalar_budget.val.min(
    if large_caller {
      96
    } else {
      168
    },
  )
  let max_sites = if large_caller { 4 } else { 6 }
  let mut selected_sites = 0
  let mut loop_callees_selected = 0
  let selected : Map[Int32, (@milkir.Function, Int32, InlinePlan)] = Map([])
  let small_loop_blocks : Array[@milkir.Block] = []
  let other_blocks : Array[@milkir.Block] = []
  for block in function.blocks {
    if !summary.reachable.contains(block.id) {
      continue
    }
    match smallest_loop.get(block.id) {
      Some((size, _)) if size <= SMALL_INLINE_LOOP_BLOCK_LIMIT =>
        small_loop_blocks.push(block)
      Some((size, _)) if !large_caller && size <= 12 => other_blocks.push(block)
      None if !large_caller => other_blocks.push(block)
      _ => ()
    }
  }
  for round in [0, 1] {
    if round == 1 && large_caller {
      break
    }
    let candidate_blocks = if round == 0 {
      small_loop_blocks
    } else {
      other_blocks
    }
    for block in candidate_blocks {
      if structured_budget <= 0 || selected_sites >= max_sites {
        break
      }
      let loop_info = smallest_loop.get(block.id)
      for id in block.instruction_ids() {
        if structured_budget <= 0 || selected_sites >= max_sites {
          break
        }
        let call = function.instruction_by_id(id).unwrap()
        guard @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(index)) &&
          templates.get(index)
          is Some(
            {
              body: callee,
              cost,
              kind,
              has_non_memory_trap,
              wrapper_forwards_const,
              nested,
            },
          ) &&
          (!has_non_memory_trap || loop_info is Some(_)) &&
          cost <= structured_budget &&
          call_matches_callee_signature(call, callee) else {
          continue
        }
        let has_const = wrapper_forwards_const ||
          call_has_constant_argument(function, call)
        match kind {
          Acyclic => if round == 1 && !has_const && cost > 20 { continue }
          ShortLoop => {
            if loop_callees_selected >= 2 {
              continue
            }
            let admit_loop_callee = match loop_info {
              Some((loop_blocks, loop_insts)) =>
                (loop_blocks <= 6 && loop_insts <= 40) ||
                (
                  has_const &&
                  loop_blocks <= SMALL_INLINE_LOOP_BLOCK_LIMIT &&
                  loop_insts <= 48
                )
              None => has_const
            }
            if !admit_loop_callee {
              continue
            }
            loop_callees_selected += 1
          }
        }
        let plan = if nested.is_empty() { Direct } else { Chain(nested.copy()) }
        selected[id] = (callee, index, plan)
        selected_sites += 1
        structured_budget -= cost
        scalar_budget.val = (scalar_budget.val - cost).max(0)
      }
    }
  }
  if selected.is_empty() {
    return false
  }
  for block in function.blocks.copy() {
    if !block.instruction_ids().any(id => selected.contains(id)) {
      continue
    }
    inline_selected_calls(function, block, selected, true)
  }
  true
}
