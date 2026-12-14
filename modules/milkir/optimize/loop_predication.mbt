///|
fn induction_step(
  function : @milkir.Function,
  next : @milkir.Value,
  previous : @milkir.Value,
  increasing : Bool,
) -> Bool {
  guard function.defining_inst(next) is Some(inst) && inst.args is [a, b] else {
    return false
  }
  let (step, expected) = match inst.opcode {
    Scalar(IntBinary(Add)) => {
      let step = if a == previous {
        b
      } else if b == previous {
        a
      } else {
        return false
      }
      (step, if increasing { 1L } else { -1L })
    }
    Scalar(IntBinary(Sub)) if !increasing && a == previous => (b, 1L)
    _ => return false
  }
  function
  .defining_inst(step)
  .map(inst => inst.opcode is Scalar(IntConst(value)) && value == expected)
  .unwrap_or(false)
}

///|
fn bounds_induction(
  function : @milkir.Function,
  index : @milkir.Value,
  inductions : Map[Int32, @milkir.Value],
  increasing : Bool,
) -> (@milkir.Value, Int32)? {
  if inductions.get(index.id) is Some(initial) {
    return Some((initial, 0))
  }
  if increasing {
    return None
  }
  guard function.defining_inst(index) is Some(inst) &&
    inst.opcode is Scalar(IntBinary(Sub)) &&
    inst.args is [base, step] &&
    inductions.get(base.id) is Some(initial) &&
    function.defining_inst(step) is Some(constant) &&
    constant.opcode is Scalar(IntConst(1L)) else {
    return None
  }
  Some((initial, -1))
}

///|
fn predication_value(
  function : @milkir.Function,
  block : @milkir.Block,
  opcode : @milkir.ScalarOp,
  args : Array[@milkir.Value],
) -> @milkir.Value {
  let value = function.new_value(I32)
  block.append_inst(function.new_inst(Scalar(opcode), args, [value]))
  value
}

///|
fn predication_term(
  block : @milkir.Block,
  guards : Map[Int32, (Int32, Array[@milkir.Value])],
) -> @milkir.Terminator {
  match guards.get(block.id) {
    Some((target, args)) => Jump(target, args)
    None => block.terminator.unwrap()
  }
}

///|
fn predication_reached(
  loop_ : @milkir.Loop,
  body : Array[@milkir.Block],
  guards : Map[Int32, (Int32, Array[@milkir.Value])],
) -> Map[Int32, Bool] {
  let blocks : Map[Int32, @milkir.Block] = Map([])
  for block in body {
    blocks[block.id] = block
  }
  let reached : Map[Int32, Bool] = Map([])
  let pending = [loop_.header]
  while !pending.is_empty() {
    let id = pending.pop().unwrap()
    if !loop_.contains(id) || reached.contains(id) {
      continue
    }
    reached[id] = true
    pending.append(predication_term(blocks[id], guards).targets())
  }
  reached
}

///|
fn predication_resolve(
  value : @milkir.Value,
  aliases : Map[Int32, @milkir.Value],
) -> @milkir.Value {
  let mut current = value
  for _ in 0..<=aliases.length() {
    guard aliases.get(current.id) is Some(next) && next != current else {
      return current
    }
    current = next
  }
  value
}

///|
/// Analyze only the selected edges. Header parameters remain varying, while
/// a compatibility join can become one identity after an invariant guard.
fn predication_aliases(
  header : Int32,
  body : Array[@milkir.Block],
  reached : Map[Int32, Bool],
  guards : Map[Int32, (Int32, Array[@milkir.Value])],
) -> Map[Int32, @milkir.Value] {
  let blocks : Map[Int32, @milkir.Block] = Map([])
  for block in body {
    blocks[block.id] = block
  }
  let aliases : Map[Int32, @milkir.Value] = Map([])
  for _ in 0..<body.length() {
    let incoming : Map[Int32, @milkir.Value] = Map([])
    let conflicts : Map[Int32, Bool] = Map([])
    for block in body {
      if !reached.contains(block.id) {
        continue
      }
      let edges = match predication_term(block, guards) {
        Jump(target, args) => [(target, args)]
        Branch(_, yes, aa, no, ba) => [(yes, aa), (no, ba)]
        _ => []
      }
      for (target, args) in edges {
        if target == header || !reached.contains(target) {
          continue
        }
        for i, (parameter, _) in blocks[target].params {
          let actual = predication_resolve(args[i], aliases)
          if incoming.get(parameter.id) is Some(old) && old != actual {
            conflicts[parameter.id] = true
          }
          incoming[parameter.id] = actual
        }
      }
    }
    let mut changed = false
    for id, actual in incoming {
      if !conflicts.contains(id) &&
        id != actual.id &&
        aliases.get(id) != Some(actual) {
        aliases[id] = actual
        changed = true
      }
    }
    if !changed {
      break
    }
  }
  aliases
}

///|
pub fn same_address_expression(
  f : @milkir.Function,
  a : @milkir.Value,
  b : @milkir.Value,
  depth : Int32,
) -> Bool {
  if a == b {
    return true
  }
  guard depth > 0 &&
    a.ty == b.ty &&
    f.defining_inst(a) is Some(x) &&
    f.defining_inst(b) is Some(y) &&
    x.opcode == y.opcode &&
    x.opcode
    is Scalar(
      IntConst(_)
      | IntBinary(Add | Sub)
      | Convert(UnsignedExtend | Bitcast),
    ) &&
    x.args.length() == y.args.length() else {
    return false
  }
  for i, v in x.args {
    if !same_address_expression(f, v, y.args[i], depth - 1) {
      return false
    }
  }
  true
}

///|
fn predication_readonly(op : @milkir.Opcode) -> Bool {
  op
  is (Scalar(_)
  | GlobalValue(_)
  | Memory(
    Load(_)
    | LoadAt(_, _)
    | LoadNarrow(_, _, _)
    | LoadNarrowAt(_, _, _, _),
  ))
}

///|
/// Expand a proven constant trip count only when the selected path runs
/// straight through to the latch. The final header still runs on loop exit.
fn unroll_readonly_fast_path(
  f : @milkir.Function,
  dispatch : @milkir.Block,
  header : @milkir.Block,
  latch : @milkir.Block,
  initial : Array[@milkir.Value],
  trips : Int32,
) -> Unit {
  guard conditional_edges(header, true) is Some((_, body, [], exit, exit_args)) &&
    latch.terminator is Some(Jump(_, latch_args)) else {
    return
  }
  let blocks = [header]
  let mut id = body
  while true {
    guard find_unroll_block(f, id) is Some(block) &&
      block.params.is_empty() &&
      block.terminator is Some(Jump(next, args)) else {
      return
    }
    blocks.push(block)
    if id == latch.id {
      break
    }
    guard args.is_empty() else { return }
    id = next
  }
  // Drop the comparisons and address expressions made dead by versioning
  // before charging the existing full-unroll instruction budget.
  eliminate_dead_code(f) |> ignore
  let size = blocks.fold(init=0, (n, b) => n + b.instruction_count())
  if size * trips <= MAX_FULL_UNROLL_CLONED_INSTRUCTIONS {
    apply_full_unroll(f, {
      preheader: dispatch,
      header,
      latch,
      header_params: header.params.map(p => p.0),
      initial_args: initial,
      iteration_blocks: blocks,
      latch_args,
      trip_count: trips,
    })
    |> ignore
    header.set_terminator(
      Jump(exit, exit_args),
      metadata=header.terminator_metadata(),
    )
    eliminate_unreachable_code(f) |> ignore
  }
}

///|
/// Version a unit-step i32 loop when its entry values prove repeated
/// signed and unsigned bounds checks. The original loop remains the complete fallback.
/// For readonly_lengths the caller must guarantee unshared memory. This mode
/// only versions zero-based read-only loops with two preloaded bounds.
/// Supply analysis only for the current, unchanged control-flow graph.
pub fn predicate_counted_loop_bounds(
  function : @milkir.Function,
  readonly_lengths~ : Bool = false,
  is_poll~ : (@milkir.Opcode) -> Bool = _ => false,
  analysis~ : (@milkir.CFG, @milkir.Dominance, Array[@milkir.Loop])? = None,
) -> OptResult {
  let result = OptResult()
  if function.blocks.length() > 256 || function.next_block_id > 512 {
    return result
  }
  // Skip CFG and dominance construction for functions without a possible
  // preheader containing two i32 reads.
  if readonly_lengths &&
    !function.blocks.any(block => {
      guard block.terminator is Some(Jump(_, _)) else { return false }
      let mut count = 0
      for id in block.instruction_ids() {
        if function.instruction_by_id(id).unwrap().opcode
          is Memory(Load(I32) | LoadAt(I32, _)) {
          count += 1
          if count == 2 {
            return true
          }
        }
      }
      false
    }) {
    return result
  }
  let (cfg, dominance, loops) = match analysis {
    Some(existing) => existing
    None => {
      let cfg = @milkir.CFG::build(function)
      let (dominance, loops) = cfg.analyze_loops()
      (cfg, dominance, loops)
    }
  }
  if loops.is_empty() {
    return result
  }
  let definitions = loop_definition_blocks(function)
  let sources = function.blocks.copy()
  for loop_ in loops {
    guard loop_.blocks.length() <= 48 &&
      loop_.back_edges is [(latch_id, _)] &&
      cfg.get_loop_preheader(loop_) is Some(preheader_id) &&
      find_unroll_block(function, preheader_id) is Some(preheader) &&
      preheader.terminator is Some(Jump(header_id, initial)) &&
      header_id == loop_.header &&
      find_unroll_block(function, header_id) is Some(header) &&
      find_unroll_block(function, latch_id) is Some(latch) &&
      latch.terminator is Some(Jump(back, next)) &&
      back == header_id &&
      header.params.length() == initial.length() &&
      next.length() == initial.length() else {
      continue
    }
    if loops.any(inner => {
        inner.header != header_id && loop_.contains(inner.header)
      }) {
      continue
    }
    let (condition, body_entry, loop_exit) = match
      conditional_edges(header, readonly_lengths) {
      Some((condition, yes, _, no, _)) if loop_.contains(yes) &&
        !loop_.contains(no) => (condition, yes, no)
      _ => continue
    }
    guard function.defining_inst(condition) is Some(comparison) &&
      comparison.opcode is Scalar(IntCompare(predicate)) &&
      comparison.args is [primary, limit] &&
      primary.ty == I32 &&
      limit.ty == I32 else {
      continue
    }
    let limit_dominates = !loop_.contains(definitions[limit.id]) &&
      (
        definitions[limit.id] < 0 ||
        dominance.dominates(definitions[limit.id], preheader.id)
      )
    // A zero-based loop with at most one iteration cannot amortize the guard.
    // Larger constants may have been sunk into the header; rematerialize
    // those at dispatch only after all the versioning checks succeed.
    let sunk_limit : Int64? = match function.defining_inst(limit) {
      Some({ opcode: Scalar(IntCompare(_) | FloatCompare(_)), .. }) if readonly_lengths =>
        continue
      Some({ opcode: Scalar(IntConst(bits)), .. }) if readonly_lengths => {
        if bits.to_int() <= 1 {
          continue
        }
        if limit_dominates {
          None
        } else {
          Some(bits)
        }
      }
      _ if limit_dominates => None
      _ => continue
    }
    let increasing = match predicate {
      Slt => true
      Sge if function
        .defining_inst(limit)
        .map(inst => inst.opcode is Scalar(IntConst(0L)))
        .unwrap_or(false) => false
      _ => continue
    }
    let inductions : Map[Int32, @milkir.Value] = Map([])
    for index, (parameter, type_) in header.params {
      if type_ == I32 &&
        induction_step(function, next[index], parameter, increasing) {
        inductions[parameter.id] = initial[index]
      }
    }
    guard inductions.get(primary.id) is Some(start) else { continue }
    let body = sources.filter(block => loop_.contains(block.id))
    let size = body.fold(init=0, fn(total, block) {
      total + block.instruction_count()
    })
    if size < 8 ||
      size > 160 ||
      body.any(block => {
        block.id != header_id &&
        cfg.get_predecessors(block.id).any(id => !loop_.contains(id))
      }) {
      continue
    }
    let guards : Map[Int32, (Int32, Array[@milkir.Value])] = Map([])
    let invariant_guards : Map[Int32, @milkir.Value] = Map([])
    for block in body {
      if block.id == header_id || invariant_guards.length() == 4 {
        continue
      }
      if block.terminator is Some(Branch(condition, yes, args, _, _)) &&
        !loop_.contains(definitions[condition.id]) &&
        (
          definitions[condition.id] < 0 ||
          dominance.dominates(definitions[condition.id], preheader.id)
        ) {
        guards[block.id] = (yes, args)
        invariant_guards[block.id] = condition
      }
    }
    let provisional = predication_reached(loop_, body, guards)
    let aliases = predication_aliases(header_id, body, provisional, guards)
    let lengths : Map[Int32, @milkir.Value] = Map([])
    let secondaries : Map[Int32, @milkir.Value] = Map([])
    let decreasing_bounds : Array[(@milkir.Value, Int32, @milkir.Value)] = []
    let reloads : Map[Int32, @milkir.Value] = Map([])
    let available : Array[@milkir.Inst] = []
    let mut polling = false
    if readonly_lengths {
      if !increasing ||
        !(function.defining_inst(start)
        is Some({ opcode: Scalar(IntConst(0L)), .. })) ||
        preheader.instruction_count() > 160 ||
        body.any(block => {
          block
          .instruction_ids()
          .any(id => {
            let op = function.instruction_by_id(id).unwrap().opcode
            if is_poll(op) {
              polling = true
              false
            } else {
              !predication_readonly(op)
            }
          })
        }) {
        continue
      }
      for id in preheader.instruction_ids() {
        let inst = function.instruction_by_id(id).unwrap()
        if !predication_readonly(inst.opcode) {
          available.clear()
        } else if inst.opcode is Memory(Load(I32) | LoadAt(I32, _)) {
          available.push(inst)
        }
      }
      if available.length() < 2 {
        continue
      }
    }
    let mut bounds_count = 0
    for block in body {
      if !provisional.contains(block.id) ||
        !dominance.dominates(body_entry, block.id) {
        continue
      }
      guard conditional_edges(block, readonly_lengths)
        is Some((bounds_condition, yes, aa, _, _)) &&
        function.defining_inst(bounds_condition) is Some(check) &&
        check.opcode is Scalar(IntCompare(pred)) &&
        check.args is [index, rhs] &&
        bounds_count < 4 else {
        continue
      }
      if readonly_lengths && index != primary {
        continue
      }
      let raw_length = match pred {
        Slt | Ult => rhs
        Sge if readonly_lengths &&
          index == primary &&
          function.defining_inst(rhs)
          is Some({ opcode: Scalar(IntConst(0L)), .. }) => {
          guards[block.id] = (yes, aa)
          continue
        }
        Sle if readonly_lengths &&
          function.defining_inst(rhs)
          is Some({ opcode: Scalar(IntBinary(Sub)), args: [len, one], .. }) &&
          function.defining_inst(one)
          is Some({ opcode: Scalar(IntConst(1L)), .. }) => len
        _ => continue
      }
      let mut length = predication_resolve(raw_length, aliases)
      // SSA lengths captured before the loop survive suspension. A fresh
      // read after a poll must still observe changes made by the host.
      if readonly_lengths &&
        !polling &&
        loop_.contains(definitions[length.id]) &&
        function.defining_inst(length) is Some(load) &&
        load.args is [addr] {
        for previous in available {
          if previous.opcode == load.opcode &&
            previous.args is [before] &&
            same_address_expression(function, before, addr, 6) {
            length = previous.results[0]
            reloads[load.id] = length
            break
          }
        }
      }
      if readonly_lengths && !available.any(load => load.results[0] == length) {
        continue
      }
      if length.ty == I32 &&
        bounds_induction(function, index, inductions, increasing)
        is Some((initial_index, offset)) &&
        !loop_.contains(definitions[length.id]) &&
        (
          definitions[length.id] < 0 ||
          dominance.dominates(definitions[length.id], preheader.id)
        ) {
        guards[block.id] = (yes, aa)
        bounds_count += 1
        lengths[length.id] = length
        if increasing {
          if index != primary {
            secondaries[index.id] = initial_index
          }
        } else {
          decreasing_bounds.push((initial_index, offset, length))
        }
      }
    }
    if bounds_count < 2 || (readonly_lengths && lengths.length() < 2) {
      continue
    }
    let return_exit = if readonly_lengths &&
      find_unroll_block(function, loop_exit) is Some(exit_block) &&
      exit_block.instruction_count() == 0 &&
      exit_block.terminator is Some(Return(_)) &&
      // A side exit through an external predecessor still targets the original
      // return and therefore needs the normal live-out dominance check.
      cfg.get_predecessors(loop_exit).all(id => loop_.contains(id)) {
      Some(exit_block)
    } else {
      None
    }
    let mut valid = true
    for block in sources {
      if loop_.contains(block.id) ||
        (return_exit is Some(e) && e.id == block.id) {
        continue
      }
      let used : Array[@milkir.Value] = []
      rewrite_terminator_values(block.terminator.unwrap(), value => {
        used.push(value)
        value
      })
      |> ignore
      for id in function.block_instruction_ids(block) {
        used.append(function.instruction_by_id(id).unwrap().args)
      }
      if used.any(value => loop_.contains(definitions[value.id])) {
        valid = false
      }
    }
    if !valid {
      continue
    }
    let reached = predication_reached(loop_, body, guards)
    if !reached.contains(latch_id) {
      continue
    }
    let fast_body = body.filter(block => reached.contains(block.id))
    // Polling paths retain the original polls and never substitute a reload.
    if fast_body.any(block => {
        function
        .block_instruction_ids(block)
        .any(id => {
          let opcode = function.instruction_by_id(id).unwrap().opcode
          opcode is Call(_) ||
          (
            opcode is Ext(op, _) &&
            !(polling && is_poll(opcode)) &&
            (op.effects is None || op.effects.unwrap().invalidates_addresses)
          )
        })
      }) {
      continue
    }
    if return_exit is Some(exit_block) {
      fast_body.push(exit_block)
    }
    let copies = clone_region(
      function,
      fast_body,
      replace_instruction=inst => {
        match reloads.get(inst.id) {
          Some(value) => Some((Scalar(Copy), [value]))
          None => None
        }
      },
      select_terminator=block => predication_term(block, guards),
    )
    let checks : Array[@milkir.Value] = []
    let zero = if readonly_lengths {
      start
    } else {
      let zero = predication_value(function, preheader, IntConst(0L), [])
      checks.push(
        predication_value(function, preheader, IntCompare(Sge), [start, zero]),
      )
      zero
    }
    for id, condition in invariant_guards {
      if reached.contains(id) {
        checks.push(condition)
      }
    }
    // Signed guards can share the same proof only in the nonnegative domain.
    // Every rejected domain retains the complete original loop.
    if !readonly_lengths {
      for _, length in lengths {
        checks.push(
          predication_value(function, preheader, IntCompare(Sge), [length, zero]),
        )
      }
    }
    if readonly_lengths {
      // On entry to any iteration 0 <= i < limit, so length >= limit
      // implies length - 1 cannot wrap. A negative limit runs zero iterations.
      let entry_limit = match sunk_limit {
        Some(bits) => predication_value(function, preheader, IntConst(bits), [])
        None => limit
      }
      for _, length in lengths {
        checks.push(
          predication_value(function, preheader, IntCompare(Sle), [
            entry_limit, length,
          ]),
        )
      }
    } else if increasing {
      checks.push(
        predication_value(function, preheader, IntCompare(Sge), [limit, zero]),
      )
      for _, length in lengths {
        checks.push(
          predication_value(function, preheader, IntCompare(Ule), [
            limit, length,
          ]),
        )
      }
      for _, initial_index in secondaries {
        checks.push(
          predication_value(function, preheader, IntCompare(Sge), [
            initial_index, zero,
          ]),
        )
        checks.push(
          predication_value(function, preheader, IntCompare(Ule), [
            initial_index, start,
          ]),
        )
      }
    } else {
      for (initial_index, offset, length) in decreasing_bounds {
        checks.push(
          predication_value(
            function,
            preheader,
            IntCompare(if offset == 0 { Sge } else { Sgt }),
            [initial_index, zero],
          ),
        )
        let first = if offset == 0 {
          initial_index
        } else {
          let one = predication_value(function, preheader, IntConst(1L), [])
          predication_value(function, preheader, IntBinary(Sub), [
            initial_index, one,
          ])
        }
        checks.push(
          predication_value(function, preheader, IntCompare(Sge), [first, start]),
        )
        checks.push(
          predication_value(function, preheader, IntCompare(Ult), [
            first, length,
          ]),
        )
      }
    }
    let mut dispatch = preheader
    for check in checks {
      let next = function.new_block0()
      dispatch.set_terminator(Branch(check, next.id, [], header_id, initial))
      dispatch = next
    }
    dispatch.set_terminator(Jump(copies[header_id].id, initial))
    if readonly_lengths &&
      !polling &&
      function.defining_inst(limit)
      is Some({ opcode: Scalar(IntConst(bits)), .. }) &&
      bits.to_int() > 1 &&
      bits.to_int() <= MAX_FULL_UNROLL_TRIP_COUNT {
      unroll_readonly_fast_path(
        function,
        dispatch,
        copies[header_id],
        copies[latch_id],
        initial,
        bits.to_int(),
      )
    }
    result.mark_changed()
    return result
  }
  result
}
