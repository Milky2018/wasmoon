///|
fn branch_edges(
  block : @milkir.Block,
) -> (@milkir.Value, Int32, Array[@milkir.Value], Int32, Array[@milkir.Value])? {
  match block.terminator {
    Some(Branch(c, a, aa, b, ba)) => Some((c, a, aa, b, ba))
    Some(Brnz(c, a, b)) => Some((c, a, [], b, []))
    Some(Brz(c, a, b)) => Some((c, b, [], a, []))
    _ => None
  }
}

///|
fn is_constant(
  function : @milkir.Function,
  v : @milkir.Value,
  n : Int64,
) -> Bool {
  function.defining_inst(v) is Some({ opcode: Scalar(IntConst(k)), .. }) &&
  k == n
}

///|
fn heap_zero_base_and_index(
  function : @milkir.Function,
  address : @milkir.Value,
) -> (@milkir.Value, @milkir.Value)? {
  guard function.defining_inst(address)
    is Some({ opcode: Scalar(IntBinary(Add)), args: [base, index], .. }) &&
    function.defining_inst(index) is Some(index_def) &&
    (
      index_def.opcode is Scalar(Convert(UnsignedExtend)) ||
      (index_def.opcode is Scalar(IntConst(k)) && k >= 0L && k <= 0xffffffffL)
    ) &&
    function.defining_inst(base)
    is Some({ opcode: Scalar(Convert(Bitcast)), args: [ptr], .. }) &&
    function.defining_inst(ptr) is Some({ opcode: GlobalValue(g), .. }) &&
    function.global_value_data(g) is Some(ContextField(_, _, Heap(0))) else {
    return None
  }
  Some((base, index))
}

///|
/// Identify a Wasm heap-zero load by its byte offset, base SSA value and
/// zero-extended index. Only constants may be equal across distinct SSA IDs.
fn heap_i32_address(
  function : @milkir.Function,
  inst : @milkir.Inst,
) -> (@milkir.Value, @milkir.Value, Int64)? {
  let (address, offset) = match (inst.opcode, inst.args) {
    (Memory(LoadAt(I32, offset)), [address])
    | (Memory(StoreAt(I32, offset)), [address, _]) => (address, offset)
    (Memory(Load(I32)), [address, off_val]) =>
      match function.defining_inst(off_val) {
        Some({ opcode: Scalar(IntConst(offset)), .. }) => (address, offset)
        _ => return None
      }
    _ => return None
  }
  guard heap_zero_base_and_index(function, address) is Some((base, index)) else {
    return None
  }
  Some((base, index, offset))
}

///|
/// Along this single-entry path i is nonnegative and i < limit. A reloaded
/// limit counts only after the header load and before the next memory effect.
fn fold_counted_body(
  function : @milkir.Function,
  cfg : @milkir.CFG,
  blocks : Map[Int32, @milkir.Block],
  header : @milkir.Block,
  body : Int32,
  index : @milkir.Value,
  limit : @milkir.Value,
) -> Bool {
  let length = function.defining_inst(limit)
  let address = if length is Some(inst) {
    heap_i32_address(function, inst)
  } else {
    None
  }
  let mut can_reload = false
  let lengths : Set[Int32] = Set([limit.id])
  let mut current = header
  let mut changed = false
  for _ in 0..<16 {
    for id in current.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      if current.id == header.id && length is Some(load) && load.id == id {
        can_reload = address is Some(_)
      } else if can_reload {
        match inst.opcode {
          Scalar(_) | GlobalValue(_) => ()
          Memory(Load(_) | LoadAt(_, _)) =>
            if address is Some((base, i, offset)) &&
              heap_i32_address(function, inst) is Some((other, j, delta)) &&
              base == other &&
              offset == delta &&
              (
                i == j ||
                (
                  function.defining_inst(i)
                  is Some({ opcode: Scalar(IntConst(k)), .. }) &&
                  is_constant(function, j, k)
                )
              ) {
              lengths.insert(inst.results[0].id)
              // The header already completed this exact read on the entered path.
              inst.set_opcode(Scalar(Copy))
              inst.args.clear()
              inst.args.push(limit)
              changed = true
            }
          _ => can_reload = false
        }
      }
    }
    let target = if current.id == header.id {
      body
    } else if branch_edges(current) is Some((c, yes, ya, no, na)) &&
      function.defining_inst(c)
      is Some({ opcode: Scalar(IntCompare(pred)), args: [i, rhs], .. }) &&
      i == index {
      let truth = if is_constant(function, rhs, 0L) {
        match pred {
          Sge => Some(true)
          Slt => Some(false)
          _ => break
        }
      } else if lengths.contains(rhs.id) {
        match pred {
          Slt => Some(true)
          Sge => Some(false)
          _ => break
        }
      } else if function.defining_inst(rhs)
        is Some({ opcode: Scalar(IntBinary(Sub)), args: [bound, one], .. }) &&
        lengths.contains(bound.id) &&
        is_constant(function, one, 1L) {
        // The entered signed loop proves limit > 0, so limit - 1 cannot wrap.
        match pred {
          Sle => Some(true)
          Sgt => Some(false)
          _ => break
        }
      } else {
        None
      }
      match truth {
        Some(taken) => {
          let (target, args) = if taken { (yes, ya) } else { (no, na) }
          current.set_terminator(
            Jump(target, args),
            metadata=current.terminator_metadata(),
          )
          changed = true
          target
        }
        // Keep the unknown bound and its trap. The same induction fact still
        // holds on its single-entry continuation.
        None if blocks[yes].terminator is Some(Trap(_, _)) => no
        None if blocks[no].terminator is Some(Trap(_, _)) => yes
        None => break
      }
    } else {
      break
    }
    if target == header.id || cfg.get_predecessors(target) != [current.id] {
      break
    }
    current = blocks[target]
  }
  changed
}

///|
fn optimize_counted_bounds(function : @milkir.Function) -> Bool {
  // Both passes require a signed comparison on an i32 header parameter.
  if function.blocks.length() < 3 ||
    function.blocks.length() > 256 ||
    !function.blocks.any(block => {
      !block.params.is_empty() &&
      branch_edges(block) is Some((cond, _, _, _, _)) &&
      function.defining_inst(cond)
      is Some({ opcode: Scalar(IntCompare(Slt | Sge)), args: [i, _], .. }) &&
      i.ty == I32 &&
      block.params.any(p => p.0 == i)
    }) {
    return false
  }
  let cfg = @milkir.CFG::build(function)
  let (dom, loops) = cfg.analyze_loops()
  if loops.is_empty() {
    return false
  }
  let blocks = Map::from_iter(function.blocks.iter().map(b => (b.id, b)))
  let mut changed = false
  for loop_ in loops {
    let header = blocks[loop_.header]
    guard header.id != function.blocks[0].id &&
      loop_.back_edges is [(latch, _)] &&
      cfg.get_predecessors(header.id).length() == 2 &&
      cfg.get_loop_preheader(loop_) is Some(pre) &&
      blocks[pre].terminator is Some(Jump(entry, initial)) &&
      entry == header.id &&
      blocks[latch].terminator is Some(Jump(back, next)) &&
      back == header.id &&
      branch_edges(header) is Some((cond, yes, _, no, _)) &&
      function.defining_inst(cond)
      is Some({ opcode: Scalar(IntCompare(pred)), args: [i, limit], .. }) &&
      i.ty == I32 else {
      continue
    }
    let (body, exit) = match pred {
      Slt => (yes, no)
      Sge => (no, yes)
      _ => continue
    }
    guard loop_.contains(body) &&
      !loop_.contains(exit) &&
      body != header.id &&
      cfg.get_predecessors(body) == [header.id] &&
      dom.dominates(body, latch) else {
      continue
    }
    for j, param in header.params {
      if param.0 == i &&
        is_constant(function, initial[j], 0L) &&
        function.defining_inst(next[j])
        is Some({ opcode: Scalar(IntBinary(Add)), args: [a, b], .. }) &&
        (
          (a == i && is_constant(function, b, 1L)) ||
          (b == i && is_constant(function, a, 1L))
        ) {
        if fold_counted_body(function, cfg, blocks, header, body, i, limit) {
          changed = true
        }
      }
    }
  }
  // Folding a branch can remove edges. Versioning must see the new graph.
  let versioned = @generic.predicate_counted_loop_bounds(
    function,
    readonly_lengths=true,
    is_poll=op => @wasm_milkir.decode_opcode(op) is Some(SafepointPoll),
    analysis=if changed { None } else { Some((cfg, dom, loops)) },
  )
  changed || versioned.changed
}
