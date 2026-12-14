///|
/// Locals written in the region and live at its branch target, in index order.
fn Translator::region_local_params(self : Translator) -> Array[Int32] {
  let params = self.local_regions[self.region_cursor].params
  self.region_cursor += 1
  params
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
    self.builder.add_block_param(block, self.locals[idx].ty) |> ignore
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
    args.push(self.locals[idx])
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
    self.locals[idx] = block.params[start + i].0
  }
}
