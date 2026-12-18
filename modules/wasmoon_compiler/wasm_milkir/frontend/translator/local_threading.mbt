///|
/// Locals written in the region and live at its branch target, in index order.
fn Translator::region_local_params(
  self : Translator,
  prefix? : Int32,
) -> Array[Int32] {
  let region = self.local_regions[self.region_cursor]
  let params = region.params
  // On the path to the OSR loop the stack below each label can also
  // arrive from the new entry. Negative indices encode these stack slots.
  if self.osr is Some(entry) &&
    self.region_cursor <= entry.region &&
    entry.region < region.subtree_end {
    for i in 0..<prefix.unwrap_or(self.value_stack.length()) {
      params.push(-1 - i)
    }
  }
  self.region_cursor += 1
  params
}

///|
fn Translator::carried(self : Translator, idx : Int32) -> Value {
  if idx < 0 {
    self.value_stack[-1 - idx]
  } else {
    self.locals[idx]
  }
}

///|
/// Give `block` one parameter per carried local, typed from the local it
/// stands for. Call once, right after the block's explicit parameters.
fn Translator::add_local_block_params(
  self : Translator,
  block : Block,
  local_params : Array[Int32],
) -> Unit {
  for idx in local_params {
    self.builder.add_block_param(block, self.carried(idx).ty) |> ignore
  }
}

///|
/// Append the current value of each local the target block carries, in
/// parameter order, to a branch's argument list.
fn Translator::push_local_args(
  self : Translator,
  args : Array[Value],
  local_params : Array[Int32],
) -> Unit {
  for idx in local_params {
    args.push(self.carried(idx))
  }
}

///|
/// Adopt a merge block's parameters as the current values of the locals it
/// carries. Locals it does not carry are left alone: they are unchanged or dead on entry.
fn Translator::adopt_local_params(
  self : Translator,
  block : Block,
  local_params : Array[Int32],
  start : Int32,
) -> Unit {
  for i, idx in local_params {
    if idx < 0 {
      self.value_stack[-1 - idx] = block.params[start + i].0
    } else {
      self.locals[idx] = block.params[start + i].0
    }
  }
}
