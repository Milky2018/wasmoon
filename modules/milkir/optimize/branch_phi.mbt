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
