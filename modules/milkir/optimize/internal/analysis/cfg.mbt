///|
/// CFG facts shared by instruction-only optimization passes. The analysis is
/// valid until a pass changes block successors or block identity.
pub struct FunctionAnalysis {
  cfg : @milkir.CFG
  priv mut loops : Array[@milkir.Loop]?
  dominance : @milkir.Dominance
  domtree : Array[Array[Int32]]
  block_idx : Array[Int32]
}

///|
pub fn FunctionAnalysis::build(func : @milkir.Function) -> FunctionAnalysis {
  let cfg = @milkir.CFG::build(func)
  let (dominance, domtree) = cfg.compute_dominance_and_tree()
  let block_idx = Array::make(func.next_block_id, -1)
  for index, block in func.blocks {
    block_idx[block.id] = index
  }
  { cfg, dominance, domtree, block_idx, loops: None, }
}

///|
pub fn FunctionAnalysis::natural_loops(
  self : FunctionAnalysis,
) -> Array[@milkir.Loop] {
  if self.loops is Some(loops) {
    return loops
  }
  let loops = self.cfg.loops_with_dominance(self.dominance)
  self.loops = Some(loops)
  loops
}
