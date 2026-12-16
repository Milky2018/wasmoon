///|
#valtype
priv struct DfsFrame {
  block : Int32
  next_successor : Int32
}

///|
/// Reverse postorder from the seeded roots, optionally followed by unvisited blocks in ID order.
///
/// The verifier seeds block 0 and every predecessor-free block separately,
/// so unreachable rooted components remain verifiable. The explicit stack
/// keeps input-controlled CFG depth off the native call stack.
pub fn verification_block_order(
  successors : Array[Array[Int32]],
  has_predecessor : Array[Bool],
  include_unreachable~ : Bool = true,
) -> Array[Int32] {
  let postorder : Array[Int32] = Array(capacity=successors.length())
  let stack : Array[DfsFrame] = []
  let visited = FixedArray::make(successors.length(), false)
  for root in 0..<successors.length() {
    if root != 0 && has_predecessor[root] {
      continue
    }
    if visited[root] {
      continue
    }
    stack.push({ block: root, next_successor: 0, })
    visited[root] = true
    while stack.length() > 0 {
      let top = stack.length() - 1
      let { block, next_successor, } = stack[top]
      let block_successors = successors[block]
      if next_successor < block_successors.length() {
        stack[top] = { block, next_successor: next_successor + 1, }
        let target = block_successors[next_successor]
        if target >= 0 && target < successors.length() && !visited[target] {
          visited[target] = true
          stack.push({ block: target, next_successor: 0, })
        }
      } else {
        postorder.push(block)
        stack.unsafe_pop() |> ignore
      }
    }
  }
  postorder.rev_in_place()
  if include_unreachable {
    for block in 0..<visited.length() {
      if !visited[block] {
        postorder.push(block)
      }
    }
  }
  postorder
}
