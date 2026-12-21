///|
/// Block parameters after the explicit results, in branch argument order.
#valtype
priv struct CarriedParams {
  locals : Array[Int32]
  prefix : Int32
}

///|
fn Translator::region_local_params(
  self : Translator,
  prefix? : Int32,
) -> CarriedParams {
  let region = self.local_regions[self.region_cursor]
  // Only labels enclosing the OSR entry can receive a different stack prefix.
  let count = if self.osr is Some(entry) &&
    self.region_cursor <= entry.region &&
    entry.region < region.subtree_end {
    prefix.unwrap_or(self.value_stack.length())
  } else {
    0
  }
  self.region_cursor += 1
  { locals: region.params, prefix: count, }
}

///|
fn Translator::add_local_block_params(
  self : Translator,
  block : Block,
  params : CarriedParams,
) -> Unit {
  for idx in params.locals {
    self.builder.add_block_param(block, self.locals[idx].ty) |> ignore
  }
  for i in 0..<params.prefix {
    self.builder.add_block_param(block, self.value_stack[i].ty) |> ignore
  }
}

///|
fn Translator::push_local_args(
  self : Translator,
  args : Array[Value],
  params : CarriedParams,
) -> Unit {
  for idx in params.locals {
    args.push(self.locals[idx])
  }
  if params.prefix > 0 {
    args.append(self.value_stack[:params.prefix])
  }
}

///|
fn Translator::adopt_local_params(
  self : Translator,
  block : Block,
  params : CarriedParams,
  start : Int32,
) -> Unit {
  for i, idx in params.locals {
    self.locals[idx] = block.params[start + i].0
  }
  let prefix_start = start + params.locals.length()
  for i in 0..<params.prefix {
    self.value_stack[i] = block.params[prefix_start + i].0
  }
}
