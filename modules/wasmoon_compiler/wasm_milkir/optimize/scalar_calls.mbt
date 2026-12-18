///|
priv enum LeafKind {
  ScalarLeafBody
  WideProduct
  LoopLoad(simple~ : Bool, accessor~ : Bool)
  Accessor
  IndirectWrapper(needs_store~ : Bool)
}

///|
/// Preserve the 24-unit scalar budget. A tuned accessor has up to 32 units
/// to accommodate a second address calculation and an eight-unit entry poll.
fn classify_leaf(
  function : @milkir.Function,
  expand_accessors : Bool,
  private_table~ : (Int32) -> Bool = _ => false,
  reference_target~ : Bool = false,
  allow_direct_wrapper~ : Bool = false,
) -> (Int32, LeafKind)? {
  guard function.blocks is [block] &&
    block.params.is_empty() &&
    function.params is [(env, _), .. args] &&
    block.terminator is Some(Return(results)) &&
    results.length() <= 1 &&
    !(results is [v] && v == env) else {
    return None
  }
  let returns_void = results.is_empty()
  let mut accessor = (expand_accessors || returns_void) &&
    env.ty == I64 &&
    args.all(p => p.1 is (I32 | I64 | F32 | F64)) &&
    (
      returns_void ||
      (
        !args.is_empty() &&
        args.length() <= 3 &&
        results[0].ty is (I32 | I64 | F32 | F64)
      )
    )
  if returns_void && !accessor {
    return None
  }
  let mut indirect = 0
  let mut direct_calls = 0
  let mut needs_store = true
  let mut cost = 0
  let mut accesses = 0
  let mut product_stores = 0
  let mut high_product = false
  let mut references_heap = false
  for id in block.instruction_ids() {
    let inst = function.instruction_by_id(id).unwrap()
    if !(inst.opcode is GlobalValue(_)) && inst.args.contains(env) {
      return None
    }
    cost += match inst.opcode {
      Scalar(IntBinary(SignedDiv | UnsignedDiv | SignedRem | UnsignedRem)) => {
        accessor = false
        12
      }
      Scalar(Convert(FloatToSignedInt | FloatToUnsignedInt)) => {
        accessor = false
        1
      }
      Scalar(IntBinary(UnsignedMulHigh)) => {
        high_product = true
        1
      }
      Scalar(_) => 1
      Vector(_) => {
        accessor = false
        4
      }
      Memory(
        Load(_)
        | LoadAt(_, _)
        | LoadNarrow(_, _, _)
        | LoadNarrowAt(_, _, _, _),
      ) => {
        accesses += 1
        3
      }
      Memory(Store(_) | StoreAt(_, _) | StoreNarrow(_) | StoreNarrowAt(_, _)) if returns_void &&
        accessor => {
        accesses += 1
        if inst.opcode is Memory(Store(I64) | StoreAt(I64, _)) {
          product_stores += 1
        }
        3
      }
      GlobalValue(g) if function.global_value_data(g)
        is Some(ContextField(_, _, Heap(_))) => {
        references_heap = true
        1
      }
      Ext(_, _) =>
        match @wasm_milkir.decode_opcode(inst.opcode) {
          Some(WasmCallIndirect(_, t)) if private_table(t) && !returns_void => {
            indirect += 1
            if !(function.defining_inst(inst.args[0])
              is Some({ opcode: Memory(Load(I32) | LoadAt(I32, _)), .. })) {
              needs_store = false
            }
            4
          }
          Some(SafepointPoll) => 8
          Some(RefCast(_, _)) if reference_target => 3
          Some(WasmCall(_)) if reference_target &&
            allow_direct_wrapper &&
            !returns_void &&
            direct_calls == 0 => {
            direct_calls += 1
            accessor = false
            4
          }
          Some(
            StructNew(_)
            | StructGet(_, _)
            | StructGetS(_, _, _)
            | StructGetU(_, _, _)
            | ArrayGet(_)
            | ArrayGetS(_, _)
            | ArrayGetU(_, _)
            | ArrayLen,
          ) => {
            accessor = false
            2
          }
          _ => return None
        }
      _ => return None
    }
    if accesses > 2 || cost > (if accessor { 32 } else { 24 }) {
      return None
    }
  }
  if accessor &&
    references_heap &&
    high_product &&
    product_stores == 2 &&
    block.instruction_count() <= 12 {
    return Some((cost, WideProduct))
  }
  if indirect > 0 {
    return if accessor &&
      indirect <= 2 &&
      block.instruction_count() <= 16 &&
      cost <= 32 {
      Some((cost, IndirectWrapper(needs_store~)))
    } else {
      None
    }
  }
  if !returns_void && cost <= 24 {
    if !references_heap && accesses == 0 {
      return Some((cost.max(1), ScalarLeafBody))
    }
    if references_heap &&
      accesses == 1 &&
      args is [(_, I32)] &&
      block.instruction_count() <= 12 {
      return Some(
        (cost, LoopLoad(simple=is_single_load_accessor(function), accessor~)),
      )
    }
  }
  // Expanded leaves may perform up to two ordered memory accesses. A void
  // leaf with no accesses may still carry a semantic entry poll.
  if expand_accessors &&
    accessor &&
    references_heap == (accesses > 0) &&
    (returns_void || accesses > 0) {
    Some((cost.max(1), Accessor))
  } else {
    None
  }
}

///|
/// Called for a single checked linear-memory load.
/// Only simple reads get repeated sites in the priority rounds. The tuned
/// accessor round may spend remaining budget on larger or polling reads.
fn is_single_load_accessor(callee : @milkir.Function) -> Bool {
  let block = callee.blocks[0]
  block.terminator is Some(Return([result])) &&
  callee.defining_inst(result) is Some(read) &&
  read.opcode
  is Memory(
    Load(_)
    | LoadNarrow(_, _, _)
    | LoadAt(_, _)
    | LoadNarrowAt(_, _, _, _),
  ) &&
  callee
  .block_instruction_ids(block)
  .all(id => {
    match callee.instruction_by_id(id).unwrap().opcode {
      Scalar(
        IntConst(_)
        | IntBinary(Add | Sub)
        | Convert(Bitcast | UnsignedExtend),
      )
      | GlobalValue(_)
      | Memory(
        Load(_)
        | LoadNarrow(_, _, _)
        | LoadAt(_, _)
        | LoadNarrowAt(_, _, _, _),
      ) => true
      _ => false
    }
  })
}

///|
fn inline_leaf_calls(
  function : @milkir.Function,
  templates : Map[Int32, ScalarLeaf],
  context : @wasm_milkir.WasmValidationContext,
  expand_accessors : Bool,
  budget : Ref[Int32],
  sites? : Set[Int32],
  fresh_sites? : Set[Int32],
  product_limit~ : Int32 = 0,
) -> Bool raise @milkir.VerifyError {
  let needs_loop_sizes = templates
    .values()
    .any(leaf => !(leaf.kind is (ScalarLeafBody | WideProduct)))
  let smallest_loop : Map[Int32, Int32] = Map([])
  if needs_loop_sizes {
    for loop_ in @milkir.CFG::build(function).find_loops() {
      let size = loop_.blocks.length()
      if !expand_accessors && size > SMALL_INLINE_LOOP_BLOCK_LIMIT {
        continue
      }
      for id in loop_.blocks {
        smallest_loop[id] = size.min(smallest_loop.get(id).unwrap_or(size))
      }
    }
  }
  let initial_budget = budget.val
  let mut products_left = product_limit
  let mut inlined_memory = false
  let deferred : Array[@milkir.Block] = []
  fn inline_block(block : @milkir.Block, admit : (LeafKind) -> Bool) -> Unit {
    let ids = function.block_instruction_ids(block).to_owned()
    block.clear_instructions_for_move()
    let mut has_slot_store = false
    for id in ids {
      let inst = function.instruction_by_id(id).unwrap()
      if inst.opcode is Memory(Store(I32) | StoreAt(I32, _)) {
        has_slot_store = true
      }
      if budget.val > 0 &&
        @wasm_milkir.decode_opcode(inst.opcode) is Some(WasmCall(index)) &&
        !(sites is Some(eligible) && !eligible.contains(id)) &&
        templates.get(index) is Some({ body: callee, cost, kind, }) &&
        admit(kind) &&
        (if kind is WideProduct {
          products_left > 0
        } else {
          cost <= budget.val
        }) &&
        // A loaded closure slot needs a preceding store for local forwarding.
        (has_slot_store || !(kind is IndirectWrapper(needs_store=true))) &&
        (match (inst.results, callee.results) {
          ([], []) => true
          ([result], [ty]) => result.ty == ty
          _ => false
        }) &&
        inst.args.length() + 1 == callee.params.length() {
        let values : Map[Int32, @milkir.Value] = Map([])
        if !(kind is ScalarLeafBody) {
          values[callee.params[0].0.id] = function.params[0].0
        }
        let mut matches = true
        for i, argument in inst.args {
          let (parameter, ty) = callee.params[i + 1]
          if argument.ty != ty {
            matches = false
          }
          values[parameter.id] = argument
        }
        if matches {
          let body = callee.blocks[0]
          for callee_id in callee.block_instruction_ids(body) {
            let original = callee.instruction_by_id(callee_id).unwrap()
            // The receiver escapes on the guard miss only. Within the hit
            // arm the constructor fields still have their initial values.
            if fresh_sites is Some(fresh) &&
              fresh.contains(id) &&
              @wasm_milkir.decode_opcode(original.opcode)
              is Some(StructGet(t, field)) &&
              original.args is [ref_] &&
              values[ref_.id] == inst.args[0] &&
              function.defining_inst(inst.args[0]) is Some(ctor) &&
              @wasm_milkir.decode_opcode(ctor.opcode) is Some(StructNew(actual)) &&
              t == actual &&
              ctor.args.get(field) is Some(initial) &&
              initial.ty == original.results[0].ty {
              values[original.results[0].id] = initial
              continue
            }
            if @wasm_milkir.decode_opcode(original.opcode)
              is Some(RefCast(t, _)) &&
              original.args is [ref_] &&
              function.defining_inst(values[ref_.id]) is Some(ctor) &&
              @wasm_milkir.decode_opcode(ctor.opcode) is Some(StructNew(actual)) &&
              t == actual {
              values[original.results[0].id] = values[ref_.id]
              continue
            }
            let results = original.results.map(r => function.new_value(r.ty))
            let opcode : @milkir.Opcode = match original.opcode {
              GlobalValue(global) =>
                GlobalValue(
                  function.declare_global_value(
                    callee.global_value_data(global).unwrap(),
                  ),
                )
              _ => original.opcode
            }
            let cloned = function.new_inst(
              opcode,
              original.args.map(argument => values[argument.id]),
              results,
            )
            for metadata in inst.metadata {
              if metadata
                is (SourceLoc(_) | SourceByteOffset(_) | InlinedFunction(_, _)) {
                cloned.add_metadata(metadata)
              }
            }
            if kind is IndirectWrapper(..) ||
              sites is Some(_) ||
              @effects.analyze(original.opcode).may_trap {
              let mut offset = None
              for entry in original.metadata {
                if entry is SourceByteOffset(value) {
                  offset = Some(value)
                }
              }
              cloned.add_metadata(InlinedFunction(index, offset))
            }
            block.append_inst(cloned)
            for i, result in original.results {
              values[result.id] = results[i]
            }
          }
          if kind is WideProduct {
            products_left -= 1
          } else {
            budget.val -= cost
          }
          inlined_memory = inlined_memory || !(kind is ScalarLeafBody)
          if body.terminator is Some(Return([returned])) {
            inst.args.clear()
            inst.args.push(values[returned.id])
            inst.set_opcode(Scalar(Copy))
          } else {
            function.discard_inst(inst)
            continue
          }
        }
      }
      block.append_inst(inst)
    }
  }
  for block in function.blocks {
    let loop_size = smallest_loop.get(block.id).unwrap_or(0)
    let in_small_loop = loop_size > 0 &&
      loop_size <= SMALL_INLINE_LOOP_BLOCK_LIMIT
    inline_block(block, kind => {
      match kind {
        ScalarLeafBody | WideProduct => true
        LoopLoad(simple~, ..) => in_small_loop && (!inlined_memory || simple)
        Accessor | IndirectWrapper(..) => false
      }
    })
    if expand_accessors &&
      loop_size > SMALL_INLINE_LOOP_BLOCK_LIMIT &&
      loop_size <= 10 &&
      budget.val > 0 {
      deferred.push(block)
    }
  }
  // Give the existing scalar and memory candidates first use of the budget.
  for block in deferred {
    if budget.val <= 0 {
      break
    }
    inline_block(block, kind => kind is LoopLoad(simple=true, ..))
  }
  // Spend the remaining caller budget on straight-line sites and new leaf shapes.
  if expand_accessors &&
    templates
    .values()
    .any(t => {
      t.kind is (Accessor | IndirectWrapper(..) | LoopLoad(accessor=true, ..))
    }) {
    for block in function.blocks {
      if budget.val <= 0 {
        break
      }
      if smallest_loop.get(block.id).unwrap_or(0) <= 10 {
        inline_block(block, kind => {
          kind is (Accessor | IndirectWrapper(..) | LoopLoad(accessor=true, ..))
        })
      }
    }
  }
  if inlined_memory {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  inlined_memory || budget.val < initial_budget
}
