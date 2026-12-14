///|
/// Thread only an empty dispatch whose parameter values are supplied by this
/// edge. Parameters used outside the dispatch are rejected by the caller.
fn thread_constant_branch(
  function : @milkir.Function,
  block : @milkir.Block,
  incoming : Array[@milkir.Value],
) -> (Int32, Array[@milkir.Value])? {
  let (condition, yes, yes_args, no, no_args, reversed) = match
    block.terminator {
    Some(Branch(condition, yes, yes_args, no, no_args)) =>
      (condition, yes, yes_args, no, no_args, false)
    Some(Brnz(condition, yes, no)) => (condition, yes, [], no, [], false)
    Some(Brz(condition, yes, no)) => (condition, yes, [], no, [], true)
    _ => return None
  }
  guard rewrite_jump_args_through_block(block.params, incoming, [condition])
    is Some([condition]) &&
    constant_branch_value(function, condition) is Some(taken) else {
    return None
  }
  let chosen = taken != reversed
  guard rewrite_jump_args_through_block(
      block.params,
      incoming,
      if chosen {
        yes_args
      } else {
        no_args
      },
    )
    is Some(arguments) else {
    return None
  }
  Some((if chosen { yes } else { no }, arguments))
}

///|
fn constant_branch_value(
  function : @milkir.Function,
  condition : @milkir.Value,
) -> Bool? {
  guard function.defining_inst(condition) is Some(inst) &&
    inst.opcode is Scalar(IntConst(bits)) else {
    return None
  }
  match condition.ty {
    I32 => Some(bits.to_int() != 0)
    I64 => Some(bits != 0L)
    _ => None
  }
}

///|
/// Compare a packed i64 block parameter on its incoming edges. An extended
/// i32 can never equal a sentinel outside its range. Leave the original
/// parameter available to payload users and let dead-parameter cleanup prune it.
fn fold_join_tags(f : @milkir.Function) -> Bool {
  let mut changed = false
  let mut incoming : Map[Int32, Array[@milkir.Block]]? = None
  for block in f.blocks {
    guard block.params.any(p => p.1 == I64) && block.id != f.blocks[0].id else {
      continue
    }
    for id in block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      guard inst.opcode is Scalar(IntCompare(Eq | Ne)) &&
        inst.args is [a, b] &&
        a.ty == I64 else {
        continue
      }
      let (value, sentinel) = if f.defining_inst(a)
        is Some({ opcode: Scalar(IntConst(k)), .. }) {
        (b, k)
      } else if f.defining_inst(b) is Some({ opcode: Scalar(IntConst(k)), .. }) {
        (a, k)
      } else {
        continue
      }
      guard block.params.search_by(p => p.0 == value) is Some(pos) else {
        continue
      }
      if incoming is None {
        let edges : Map[Int32, Array[@milkir.Block]] = Map([])
        for source in f.blocks {
          fn add(target : Int32) -> Unit {
            if edges.get(target) is Some(xs) {
              xs.push(source)
            } else {
              edges[target] = [source]
            }
          }
          match source.terminator {
            Some(Jump(t, _)) => add(t)
            Some(Branch(_, t, _, u, _)) => {
              add(t)
              if t != u {
                add(u)
              }
            }
            _ => ()
          }
        }
        incoming = Some(edges)
      }
      guard incoming.unwrap().get(block.id) is Some(preds) else { continue }
      fn known(v : @milkir.Value) -> Bool? {
        match f.defining_inst(v) {
          Some({ opcode: Scalar(IntConst(k)), .. }) => Some(k == sentinel)
          Some({ opcode: Scalar(Convert(SignedExtend)), args: [x], .. }) if x.ty ==
            I32 &&
            sentinel != sentinel.to_int().to_int64() => Some(false)
          Some({ opcode: Scalar(Convert(UnsignedExtend)), args: [x], .. }) if x.ty ==
            I32 &&
            (sentinel < 0L || sentinel > 0xffffffffL) => Some(false)
          _ => None
        }
      }
      guard preds.all(p => {
        match p.terminator {
          Some(Jump(_, args)) => known(args[pos]) is Some(_)
          Some(Branch(_, t, left, u, right)) =>
            (t != block.id || known(left[pos]) is Some(_)) &&
            (u != block.id || known(right[pos]) is Some(_))
          _ => false
        }
      }) else {
        continue
      }
      for pred in preds {
        fn tag(t : Int32, args : Array[@milkir.Value]) -> Array[@milkir.Value] {
          if t != block.id {
            return args
          }
          let yes = known(args[pos]).unwrap() ==
            (inst.opcode is Scalar(IntCompare(Eq)))
          let flag = f.new_value(I32)
          pred.append_inst(
            f.new_inst(Scalar(IntConst(if yes { 1L } else { 0L })), [], [flag]),
          )
          args + [flag]
        }
        let term = match pred.terminator.unwrap() {
          Jump(t, args) => @milkir.Terminator::Jump(t, tag(t, args))
          Branch(c, t, left, u, right) =>
            Branch(c, t, tag(t, left), u, tag(u, right))
          _ => abort("invalid incoming edge")
        }
        pred.set_terminator(term, metadata=pred.terminator_metadata())
      }
      inst.set_opcode(Scalar(Copy))
      inst.args.clear()
      inst.args.push(f.append_block_param(block, I32))
      changed = true
      break
    }
  }
  changed
}
