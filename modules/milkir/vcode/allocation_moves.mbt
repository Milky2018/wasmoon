///|
fn[Inst] parallel_moves_for_edits(
  function : Function[Inst],
  edits : ArrayView[Edit],
) -> Array[ParallelMove] {
  edits.map(edit => {
    match edit.kind {
      Spill(value~, reg~, slot~) =>
        ParallelMove(
          function.value_type(value).unwrap(),
          Register(reg),
          Stack(slot),
        )
      Reload(value~, slot~, reg~) =>
        ParallelMove(
          function.value_type(value).unwrap(),
          Stack(slot),
          Register(reg),
        )
      Move(value~, from~, to~) =>
        ParallelMove(
          function.value_type(value).unwrap(),
          Register(from),
          Register(to),
        )
      EdgeMove(value~, from~, to~, ..) =>
        ParallelMove(function.value_type(value).unwrap(), from, to)
    }
  })
}

///|
pub fn[Inst] allocation_edit_moves(
  function : Function[Inst],
  allocation : Allocation,
  instruction : Instruction,
  placement : PointPlacement,
) -> Array[ParallelMove] {
  parallel_moves_for_edits(
    function,
    allocation.edits_at(instruction, placement),
  )
}

///|
pub fn[Inst] allocation_edge_moves(
  function : Function[Inst],
  allocation : Allocation,
  block : Block,
  successor_index : Int32,
) -> Array[ParallelMove] {
  parallel_moves_for_edits(
    function,
    allocation.edge_edits_at(block, successor_index),
  )
}
